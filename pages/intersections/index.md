---
title: Intersections and Blocks (BETA)
queries:
   - last_record: last_record.sql
   - age_range: age_range.sql
   - has_fatal: has_fatal.sql
   - has_major: has_major.sql
sidebar_link: false
---

<!--
  Ranks intersections and blocks by people injured, in HIN points: 10 per person
  killed, 5 per serious injury, 1 per minor injury (DDOT High Injury Network
  methodology). Same locations as pages/impaired-driving: the backend assigns each
  crash a LOCATION_ID (intersection within 100 ft, else block within 200 ft).

  Data prerequisites:
    crashes.crashes   LOCATION_ID, LOCATION_NAME, LOCATION_TYPE, LOCATION_FLAG, SMD
    dui.locations     map point for every location (LATITUDE, LONGITUDE)
    static/Intersection_Points_buffers.geojson, static/Roadway_Block_Segments.geojson

  Area: each location is listed under one SMD, the one where most of its injured
  people were hurt (all years, all road users; ties: most crashes, then SMD code).
  ANC and ward come from that SMD, so the three filters always nest.

  Rank: by points, then people, then crashes, over the road user, age, severity
  and date filters. Ward, ANC, SMD and Locations narrow the list without
  re-ranking it.

  Selection wiring (same as pages/impaired-driving):
    map click   -> inputs.loc_select.LOCATION_ID -> narrows loc_base (the table's data)
    table click -> inputs.loc_pick (WHERE fragment) -> loc_filtered -> selected_loc
-->

```sql unique_mode
SELECT MODE FROM crashes.crashes GROUP BY 1
```

```sql unique_severity
SELECT SEVERITY FROM crashes.crashes GROUP BY 1
```

```sql unique_hin
SELECT GIS_ID, ROUTENAME FROM hin.hin GROUP BY ALL
```

```sql loc_area
-- One SMD per location: where most of its injured people were hurt (all years).
SELECT
    LOCATION_ID,
    SMD                                   AS smd,
    regexp_extract(SMD, '^([0-9][A-Z])')  AS anc,
    left(SMD, 1)                          AS ward
FROM (
    SELECT LOCATION_ID, SMD, SUM("COUNT") AS people, COUNT(DISTINCT CCN) AS crashes
    FROM crashes.crashes
    WHERE LOCATION_ID IS NOT NULL AND SMD IS NOT NULL
    GROUP BY LOCATION_ID, SMD
)
QUALIFY ROW_NUMBER() OVER (PARTITION BY LOCATION_ID ORDER BY people DESC, crashes DESC, SMD) = 1
```

```sql wards
SELECT ward, 'Ward ' || ward AS ward_label
FROM ${loc_area}
GROUP BY 1, 2
ORDER BY 1
```

```sql ancs
-- ANCs in the selected ward (all ANCs when no ward is selected)
SELECT anc, 'ANC ' || anc AS anc_label
FROM ${loc_area}
WHERE ward LIKE '${inputs.ward.value}'
GROUP BY 1, 2
ORDER BY 1
```

```sql smds
-- SMDs in the selected ANC (or ward)
SELECT smd, 'SMD ' || smd AS smd_label
FROM ${loc_area}
WHERE ward LIKE '${inputs.ward.value}'
  AND (anc LIKE '${inputs.anc.value}' OR '${inputs.anc.value}' NOT IN (SELECT anc FROM ${ancs}))
GROUP BY 1, 2
ORDER BY 1
```

```sql top_label
SELECT CASE '${inputs.top_n.value}'
    WHEN 'all' THEN 'All'
    ELSE 'Top ' || '${inputs.top_n.value}'
END AS label
```

```sql selected_date_range
WITH report_date_range AS (
    SELECT
      CASE
        WHEN '${inputs.date_range.end}'::DATE >= (SELECT MAX(LAST_RECORD) FROM crashes.crashes)::DATE
        THEN (SELECT MAX(LAST_RECORD) FROM crashes.crashes)::DATE + INTERVAL '1 day'
        ELSE '${inputs.date_range.end}'::DATE + INTERVAL '1 day'
      END AS end_date,
      '${inputs.date_range.start}'::DATE AS start_date
),
date_info AS (
    SELECT
      CASE
        WHEN start_date = DATE_TRUNC('year', start_date)
         AND end_date   = DATE_TRUNC('year', start_date) + INTERVAL '1 year'
        THEN EXTRACT(YEAR FROM start_date)::VARCHAR
        WHEN start_date = DATE_TRUNC('year', CURRENT_DATE)
         AND '${inputs.date_range.end}'::DATE = end_date - INTERVAL '1 day'
        THEN EXTRACT(YEAR FROM (end_date - INTERVAL '1 day'))::VARCHAR || ' YTD'
        ELSE strftime(start_date, '%m/%d/%y') || '-' || strftime(end_date - INTERVAL '1 day', '%m/%d/%y')
      END AS current_period_range
    FROM report_date_range
)
SELECT current_period_range FROM date_info
```

```sql inj
-- People injured at a location, in the road user, age, severity and date filters.
SELECT
    LOCATION_ID, CCN, REPORTDATE, MODE, SEVERITY, AGE, TYPE_OF_CRASH, "COUNT",
    CASE SEVERITY WHEN 'Fatal' THEN 10 WHEN 'Major' THEN 5 WHEN 'Minor' THEN 1 ELSE 0 END
        * "COUNT" AS pts,
    LATITUDE, LONGITUDE
FROM crashes.crashes
WHERE LOCATION_ID IS NOT NULL
  AND MODE IN ${inputs.multi_mode_dd.value}
  AND SEVERITY IN ${inputs.multi_severity.value}
  AND AGE BETWEEN ${inputs.min_age.value} AND ${inputs.max_age.value}
  AND REPORTDATE BETWEEN ('${inputs.date_range.start}'::DATE)
                     AND (('${inputs.date_range.end}'::DATE) + INTERVAL '1 day')
```

```sql loc_rank
WITH loc_raw AS (
    -- Name, type and flag: fixed per location (full history)
    SELECT
        LOCATION_ID,
        -- Street types abbreviated, whole words only (same list as pages/impaired-driving)
        TRIM(
          REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(
          REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(
            ' ' || ANY_VALUE(LOCATION_NAME) || ' ',
            ' STREET ', ' ST '), ' AVENUE ', ' AVE '), ' ROAD ', ' RD '),
            ' PLACE ', ' PL '), ' COURT ', ' CT '), ' CIRCLE ', ' CIR '),
            ' BOULEVARD ', ' BLVD '), ' DRIVE ', ' DR '), ' TERRACE ', ' TER '),
            ' PARKWAY ', ' PKWY '), ' EXPRESSWAY ', ' EXPY '), ' LANE ', ' LN ')
        )                         AS full_name,
        ANY_VALUE(LOCATION_TYPE)  AS location_type,
        ANY_VALUE(LOCATION_FLAG)  AS location_flag
    FROM crashes.crashes
    WHERE LOCATION_ID IS NOT NULL
    GROUP BY LOCATION_ID
),
loc_short AS (
    -- MPD style keeps only the start of the block range ("1 - 99 BLOCK OF" -> "1 BLOCK OF")
    SELECT *, REGEXP_REPLACE(full_name, ' - [0-9]+ BLOCK OF ?', ' BLOCK OF ') AS short_name
    FROM loc_raw
),
loc_attr AS (
    -- Two blocks that start at the same number keep the full range
    SELECT * EXCLUDE (full_name, short_name),
        CASE WHEN location_type = 'Block'
                  AND COUNT(*) OVER (PARTITION BY short_name) > 1
             THEN REGEXP_REPLACE(full_name, ' BLOCK OF ?', ' BLOCK OF ')
             ELSE short_name END AS location_name
    FROM loc_short
),
agg AS (
    SELECT
        LOCATION_ID,
        SUM(pts)            AS inj_pts,
        SUM("COUNT")        AS people,
        SUM(CASE WHEN SEVERITY IN ('Fatal', 'Major') THEN "COUNT" ELSE 0 END) AS ksi,
        COUNT(DISTINCT CCN) AS crashes
    FROM ${inj}
    GROUP BY LOCATION_ID
),
ranked AS (
    SELECT a.*, g.inj_pts, g.people, g.ksi, g.crashes,
        RANK() OVER (ORDER BY g.inj_pts DESC, g.people DESC, g.crashes DESC) AS city_rank
    FROM loc_attr a
    JOIN agg g USING (LOCATION_ID)
)
SELECT
    r.LOCATION_ID,
    r.location_name,
    r.location_type,
    r.location_flag,
    ar.ward, ar.anc, ar.smd,
    COALESCE('Ward ' || ar.ward || ' · SMD ' || ar.smd, r.location_type)
        || COALESCE(' · ' || r.location_flag, '') AS loc_sub,
    r.city_rank,
    r.inj_pts, r.people, r.ksi, r.crashes,
    s.LATITUDE, s.LONGITUDE
FROM ranked r
JOIN dui.locations s USING (LOCATION_ID)
LEFT JOIN ${loc_area} ar USING (LOCATION_ID)
WHERE COALESCE(ar.ward, '') LIKE '${inputs.ward.value}'
  -- an ANC or SMD left over from another ward is ignored rather than emptying the page
  AND (COALESCE(ar.anc, '') LIKE '${inputs.anc.value}'
       OR '${inputs.anc.value}' NOT IN (SELECT anc FROM ${ancs}))
  AND (COALESCE(ar.smd, '') LIKE '${inputs.smd.value}'
       OR '${inputs.smd.value}' NOT IN (SELECT smd FROM ${smds}))
QUALIFY ROW_NUMBER() OVER (ORDER BY r.city_rank, r.location_name, r.LOCATION_ID)
        <= CASE WHEN '${inputs.top_n.value}' = 'all' THEN 1000000
                ELSE CAST('${inputs.top_n.value}' AS INTEGER) END
```

```sql loc_map
-- Lowest first, so the highest-ranked points are drawn on top.
SELECT * FROM ${loc_rank}
ORDER BY city_rank DESC
```

```sql loc_base
-- The table's data, narrowed to one location by a map click.
SELECT *
FROM ${loc_rank}
WHERE (CASE
        WHEN length('${inputs.loc_select.LOCATION_ID}') >= 32
            THEN LOCATION_ID = '${inputs.loc_select.LOCATION_ID}'
        ELSE TRUE
       END)
ORDER BY city_rank, location_name
```

```sql loc_filtered
SELECT * FROM ${loc_base}
WHERE ${inputs.loc_pick}
```

```sql selected_loc
-- Exactly one row iff the scope has narrowed to a single location.
SELECT *,
    CASE WHEN location_type = 'Intersection' THEN LOCATION_ID END AS INTERSECTIONKEY,
    CASE WHEN location_type = 'Block'        THEN LOCATION_ID END AS SEGMENT_ID
FROM (SELECT *, COUNT(*) OVER () AS n FROM ${loc_filtered})
WHERE n = 1
```

```sql sel_by_mode
-- People hurt at the selected location, by road user.
SELECT
    MODE AS road_user,
    SUM(CASE WHEN SEVERITY = 'Fatal' THEN "COUNT" ELSE 0 END) AS killed,
    SUM(CASE WHEN SEVERITY = 'Major' THEN "COUNT" ELSE 0 END) AS major,
    SUM(CASE WHEN SEVERITY = 'Minor' THEN "COUNT" ELSE 0 END) AS minor,
    SUM(pts) AS points
FROM ${inj}
WHERE LOCATION_ID IN (SELECT LOCATION_ID FROM ${selected_loc})
GROUP BY MODE
ORDER BY points DESC, road_user
```

```sql sel_crashes
-- One row per injured person at the selected location, newest first.
SELECT
    REPORTDATE,
    MODE          AS road_user,
    CASE SEVERITY WHEN 'Major' THEN 'Serious' ELSE SEVERITY END AS severity,
    CASE WHEN AGE >= 120 THEN NULL ELSE AGE END AS age,
    TYPE_OF_CRASH AS crash_type,
    CCN,
    LATITUDE, LONGITUDE
FROM ${inj}
WHERE LOCATION_ID IN (SELECT LOCATION_ID FROM ${selected_loc})
ORDER BY REPORTDATE DESC
```

```sql sel_crash_points
-- One point per crash for the detail map.
SELECT CCN,
    strftime(MIN(REPORTDATE), '%m/%d/%Y %H:%M') AS crash_time,
    string_agg(DISTINCT MODE, ', ') AS road_users,
    SUM("COUNT") AS people,
    ANY_VALUE(LATITUDE) AS LATITUDE, ANY_VALUE(LONGITUDE) AS LONGITUDE
FROM ${inj}
WHERE LOCATION_ID IN (SELECT LOCATION_ID FROM ${selected_loc})
GROUP BY CCN
```

Ranks intersections and blocks in DC by the people hurt in crashes there, scored with DDOT's High Injury Network points. Use the **Road User** filter to focus on one group, for example bicyclists, scooterists and motorcyclists.

<Alert status="info">
Select a location on the map or a row in the table to see it up close. Select it again to clear. Use the map or the table, not both: clear one selection before starting a new one in the other.
</Alert>

<DateRange
start="2017-01-01"
end={
    (last_record && last_record[0] && last_record[0].end_date)
    ? `${last_record[0].end_date}`
    : (() => {
        const twoDaysAgo = new Date(new Date().setDate(new Date().getDate() - 2));
        return new Intl.DateTimeFormat('en-CA', {
            timeZone: 'America/New_York'
        }).format(twoDaysAgo);
        })()
}
disableAutoDefault={true}
name="date_range"
presetRanges={['Last 7 Days', 'Last 30 Days', 'Last 90 Days', 'Last 6 Months', 'Last 12 Months', 'Month to Today', 'Last Month', 'Year to Today', 'Last Year', 'All Time']}
defaultValue={
  (() => {
    const fmt = new Intl.DateTimeFormat('en-CA', {
      timeZone: 'America/New_York'
    });
    // Get today's date in ET as YYYY-MM-DD
    const todayStr = fmt.format(new Date());
    const [year, month, day] = todayStr.split('-').map(Number);
    // First week of the year = Jan 1–9 (ET)
    const inFirstWeek = (month === 1 && day <= 9);
    return inFirstWeek ? 'Last Year' : 'Year to Today';
  })()
}
description="By default, there is a two-day lag after the latest update. Crashes at any one location are rare, so longer ranges give more stable rankings."
/>

<Dropdown
data={unique_severity}
name="multi_severity"
value="SEVERITY"
title="Severity"
multiple={true}
defaultValue={
    (() => {
    const today = new Date();
    const day = today.getDate();
    const notInFirstWeek = (day > 9);
    const noMajorFatal = (has_fatal[0].f_count === 0 || has_major[0].m_count === 0);
    const shouldIncludeMinor = notInFirstWeek && noMajorFatal;
    return shouldIncludeMinor
      ? ['Fatal', 'Major', 'Minor']
      : ['Fatal', 'Major'];
    })()
}
/>

<Dropdown
    data={unique_mode}
    name=multi_mode_dd
    value=MODE
    title="Road User"
    multiple=true
    selectAllByDefault=true
    description="*Only fatal"
/>

<Dropdown
    data={age_range}
    name=min_age
    value=age_int
    title="Min Age"
    defaultValue={0}
/>

<Dropdown
    data={age_range}
    name="max_age"
    value=age_int
    title="Max Age"
    order="age_int desc"
    defaultValue={120}
    description='Age 120 serves as a placeholder for missing age values in the records. However, missing values will be automatically excluded from the query if the default 0-120 range is changed by the user. To get a count of missing age values, go to the "Age Distribution" page.'
/>

<Dropdown data={wards} name="ward" value="ward" label="ward_label" title="Ward" defaultValue="%">
    <DropdownOption value="%" valueLabel="All Wards"/>
</Dropdown>

<Dropdown data={ancs} name="anc" value="anc" label="anc_label" title="ANC" defaultValue="%">
    <DropdownOption value="%" valueLabel="All ANCs"/>
</Dropdown>

<Dropdown data={smds} name="smd" value="smd" label="smd_label" title="SMD" defaultValue="%">
    <DropdownOption value="%" valueLabel="All SMDs"/>
</Dropdown>

<Dropdown name="top_n" title="Locations" defaultValue="500">
    <DropdownOption value="100" valueLabel="Top 100"/>
    <DropdownOption value="500" valueLabel="Top 500"/>
    <DropdownOption value="all" valueLabel="All"/>
</Dropdown>

<div class="invert-on-mobile">
<Grid cols=2>
    <Group>
        <div style="font-size: 14px;">
            <b>{`${top_label[0].label}`} Locations by Injury Score ({`${selected_date_range[0].current_period_range}`})</b>
            <span style="display:block; font-size: 12px; color: #6c757d;">
                Select a location on the map for details. Select it again to clear. Refresh the page to reset.
            </span>
        </div>
        <BaseMap
            height=560
            startingZoom=12
            basemap={`https://basemaps.cartocdn.com/light_all/{z}/{x}/{y}.png?key=${import.meta.env.VITE_CARTO_KEY}`}
            attribution='© <a href="https://carto.com/attributions">CARTO</a>, © <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a>'
        >
            <Areas data={unique_hin} geoJsonUrl='https://raw.githubusercontent.com/rafaelmorenoco/Crash-Injury-Dashboard-Frontend/main/static/High_Injury_Network.geojson' geoId=GIS_ID areaCol=GIS_ID borderColor=#9d00ff color=#1C00ff00 ignoreZoom=true
                tooltip={[{id: 'ROUTENAME'}]} />
            <Points data={loc_map} name=loc_select lat=LATITUDE long=LONGITUDE value=inj_pts min=0 opacity=0.8 ignoreZoom=false
                tooltip={[
                    {id: 'location_name', valueClass: 'text-l font-semibold', showColumnName: false},
                    {id: 'loc_sub', showColumnName: false},
                    {id: 'city_rank', title: 'Rank'},
                    {id: 'inj_pts', title: 'Injury Score (points)'},
                    {id: 'people', title: 'People Injured (count)'},
                    {id: 'ksi', title: 'Killed or Seriously Injured (count)'},
                    {id: 'crashes', title: 'Crashes (count)'}
                ]} />
        </BaseMap>
        <Note>Each dot is an intersection or a block. The purple lines represent DC's High Injury Network.</Note>
        <Note>
            The latest crash record in the dataset is from <Value data={last_record} column="latest_record"/> and the data was last updated on <Value data={last_record} column="latest_update"/> hrs.
        </Note>
    </Group>
    <Group>
        <div style="font-size: 14px; margin-bottom: 4px;">
            <b>{`${top_label[0].label}`} Locations Ranked by Injury Score ({`${selected_date_range[0].current_period_range}`})</b>
            <span style="display:block; font-size: 12px; color: #6c757d;">
                Select a row to see the location up close. Select it again to clear. Select a header to sort.
            </span>
        </div>
        {#if loc_base.length > 0}
        <SelectableTable
            data={loc_base}
            name=loc_pick
            valueCol=LOCATION_ID
            itemLabel=locations
            rows=12
            rowShading=true
            collapseOnSelect=true
            wrapTitles=true
            columns={[
                // Headers use non-breaking spaces so units never wrap alone.
                { id: 'city_rank',     title: 'Rank', fmt: 'num' },
                { id: 'location_name', title: 'Location', sub: 'loc_sub' },
                { id: 'inj_pts',       title: 'Injury Score (points)', fmt: 'num', colorscale: true, colorMin: 0 },
                { id: 'people',        title: 'People Injured (count)', fmt: 'num' },
                { id: 'ksi',           title: 'Killed or Seriously Injured (count)', fmt: 'num' },
                { id: 'crashes',       title: 'Crashes (count)', fmt: 'num' }
            ]}
            initialSort={{ col: 'city_rank', dir: 'asc' }}
        />
        <Note>
            Points are not crash counts: 10 per person killed, 5 per serious injury, 1 per minor injury. Ties rank by people injured, then crashes.<br/>
            Rank is citywide for the selected road users, ages, severities and dates; the Ward, ANC, SMD and Locations filters narrow the list without re-ranking it.
        </Note>
        {:else}
        <Note>
            No locations have injuries for the selected filters. Try a longer date range, more road users or severities, or another ward, ANC or SMD.
        </Note>
        {/if}

        {#if selected_loc.length === 1}
        <div style="font-size: 14px; margin-top: 12px;">
            <b>{selected_loc[0].location_name}</b>
            <span style="display:block; font-size: 12px; color: #6c757d;">
                {selected_loc[0].location_type}{selected_loc[0].ward ? ` · Ward ${selected_loc[0].ward} · ANC ${selected_loc[0].anc} · SMD ${selected_loc[0].smd}` : ''} · rank {selected_loc[0].city_rank} · {selected_loc[0].inj_pts} points
            </span>
        </div>
        {#if selected_loc[0].location_flag}
        <Alert status="warning">
            <b>{selected_loc[0].location_flag}.</b> Many crashes counted here sit on a single point that MPD's geocoding used as a default location before its October 2026 fix. Those crashes may have happened elsewhere, so this location's count may be too high.
        </Alert>
        {/if}
        <BaseMap
            height=320
            startingZoom=17
            basemap={`https://basemaps.cartocdn.com/light_all/{z}/{x}/{y}.png?key=${import.meta.env.VITE_CARTO_KEY}`}
            attribution='© <a href="https://carto.com/attributions">CARTO</a>, © <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a>'
        >
            <Areas data={unique_hin} geoJsonUrl='https://raw.githubusercontent.com/rafaelmorenoco/Crash-Injury-Dashboard-Frontend/main/static/High_Injury_Network.geojson' geoId=GIS_ID areaCol=GIS_ID borderColor=#9d00ff color=#1C00ff00 ignoreZoom=true
                tooltip={[{id: 'ROUTENAME', showColumnName: false}]} />
            {#if selected_loc[0].location_type === 'Intersection'}
            <Areas data={selected_loc} geoJsonUrl='https://raw.githubusercontent.com/rafaelmorenoco/Crash-Injury-Dashboard-Frontend/main/static/Intersection_Points_buffers.geojson' geoId=INTERSECTIONKEY areaCol=INTERSECTIONKEY color=#1C00ff00 borderColor='#dc2626' borderWidth=3 ignoreZoom=false
                tooltip={[{id: 'location_name', showColumnName: false}]} />
            {:else}
            <Areas data={selected_loc} geoJsonUrl='https://raw.githubusercontent.com/rafaelmorenoco/Crash-Injury-Dashboard-Frontend/main/static/Roadway_Block_Segments.geojson' geoId=SEGMENT_ID areaCol=SEGMENT_ID color=#1C00ff00 borderColor='#dc2626' borderWidth=5 ignoreZoom=false
                tooltip={[{id: 'location_name', showColumnName: false}]} />
            {/if}
            {#if sel_crash_points.length > 0}
            <Points data={sel_crash_points} lat=LATITUDE long=LONGITUDE color='#f59e0b' opacity=0.9 ignoreZoom=true legend=false
                tooltip={[
                    {id: 'crash_time', valueClass: 'text-l font-semibold', showColumnName: false},
                    {id: 'road_users', title: 'Injured'},
                    {id: 'people', title: 'People'}
                ]} />
            {/if}
        </BaseMap>
        <Note>
            Red outline: {selected_loc[0].location_type === 'Intersection' ? 'the 100 ft radius around the intersection' : 'the block'}. Orange dots: crashes in the selected filters.
        </Note>

        <DataTable data={sel_by_mode} rows=all rowShading=true wrapTitles=true totalRow=true title="People Hurt Here, by Road User">
            <Column id=road_user title="Road User" totalAgg="Total"/>
            <Column id=killed    title="Killed"/>
            <Column id=major     title="Seriously injured"/>
            <Column id=minor     title="Minor injury"/>
            <Column id=points    title="Points"/>
        </DataTable>

        <DataTable data={sel_crashes} rows=8 search=true rowShading=true wrapTitles=true title="People Injured ({sel_crashes.length})">
            <Column id=REPORTDATE title="Date" fmt='mm/dd/yy hh:mm'/>
            <Column id=road_user  title="Road User"/>
            <Column id=severity   title="Severity"/>
            <Column id=age        title="Age"/>
            <Column id=crash_type title="Crash Type" wrap=true/>
        </DataTable>
        {/if}
    </Group>
</Grid>
</div>

<Details title="How to use this page">

Each location is an **intersection** or a **block**, named the way MPD reports crashes. A crash within 100 feet of an intersection counts at that intersection; otherwise it counts on the nearest block within 200 feet. Blocks longer than 1,000 feet are split into parts of about 500 feet, each named after its nearest intersection.

Locations rank by **Injury Score**: people hurt in crashes there, in points by severity, following the DDOT High Injury Network methodology: **10 per person killed, 5 per serious injury, 1 per minor injury**. Ties rank by people injured, then by crashes. The score counts the people who match the **Road User**, **Age**, **Severity** and date filters, so selecting only Bicyclist, Scooterist and Motorcyclist ranks locations by injuries to those road users alone.

Each location is listed under one **SMD**, the one where most of its injured people were hurt across all years, and under that SMD's **ANC** and **ward**. The Ward, ANC, SMD and Locations filters narrow the list without changing the rank, so a rank always means the same thing: the location's place citywide.

**Reading the ranking.** One death is worth 10 points, so a single fatal crash can put a location near the top. Read the counts next to the score: several people injured across several crashes shows a pattern; a single crash may be one event. Use the **Severity** filter to rank without deaths, or on deaths and serious injuries alone.

**Location errors.** Before October 2026, MPD's geocoding placed some crashes it could not locate on a few default points, such as Eastern Ave NE & Southern Ave NE, Constitution Ave NE, and points along I-395, I-295 and I-695. Locations where those points hold a quarter or more of the injured people are labeled **Known location error** or **Possible location error**. They stay on the list, but their counts may be too high.

About 3% of injured people are in crashes more than 200 feet from any intersection or block (ramps, parking lots, off-network spots); they are not assigned to a location and do not appear here.

</Details>

<style>
  /* On mobile, put the ranking table above the map (same as the impaired driving page). */
  @media (max-width: 639px) {
    .invert-on-mobile > :global(.grid) > :global(div:nth-child(1)) { order: 2; }
    .invert-on-mobile > :global(.grid) > :global(div:nth-child(2)) { order: 1; }
  }
</style>
