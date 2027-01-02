---
title: Intersections and Blocks (BETA)
queries:
   - last_record: last_record.sql
   - age_range: age_range.sql
   - has_fatal: has_fatal.sql
   - has_major: has_major.sql
sidebar_link: false
---

<script>
  // "see more" in the intro: open "How to use this page" and scroll to it.
  // The {#key} block re-creates the Details component open on every click.
  let howToKey = 0;
  function openHowTo() {
    howToKey += 1;
    setTimeout(() => document.getElementById('how-to-use')?.scrollIntoView({ behavior: 'smooth' }), 50);
  }
</script>

<!--
  Ranks intersections and blocks by Injury Score: 10 per fatality, 5 per major
  injury, 1 per minor injury (DDOT High Injury Network methodology). Same locations as pages/impaired-driving: the backend assigns each
  crash a LOCATION_ID (intersection within 100 ft, else block within 200 ft).

  Data prerequisites:
    crashes.crashes   LOCATION_ID, LOCATION_NAME, LOCATION_TYPE, LOCATION_FLAG, SMD
    dui.locations     map point for every location (LATITUDE, LONGITUDE)
    static/Intersection_Points_buffers.geojson, static/Roadway_Block_Segments.geojson

  Area: each location is listed under one SMD, the one where most of its injured
  people were hurt (all years, all road users; ties: most crashes, then SMD code).
  ANC and ward come from that SMD, so the three filters always nest.

  Location errors: crashes on MPD's pre-October-2026 default points (MAGNET_STATUS
  set by the backend) are left out unless the Location Errors filter includes them.

  Rank: by Injury Score, then fatalities, major injuries and crashes, over the road
  user, age, severity, date and location error filters. Ward, ANC, SMD and Locations narrow the list without
  re-ranking it.

  Selection wiring (same as pages/impaired-driving):
    map click (either map tab) -> inputs.loc_select.LOCATION_ID -> narrows loc_base and yoy_base
    table click (either tab's table) -> inputs.loc_pick (one input: only the open tab's table exists)
    selected_loc: the one location a click or a pick narrows to

  Comparison tabs: Injury Score this period vs the same dates one year earlier
  (whole years back for ranges over a year), see the periods query.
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
        WHEN start_date = DATE_TRUNC('year', (SELECT MAX(LAST_RECORD) FROM crashes.crashes)::DATE)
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
  AND ('${inputs.magnets.value}' = 'include' OR MAGNET_STATUS IS NULL)
  AND REPORTDATE BETWEEN ('${inputs.date_range.start}'::DATE)
                     AND (('${inputs.date_range.end}'::DATE) + INTERVAL '1 day')
```

```sql periods
-- Comparison period: the same dates one year earlier. Ranges longer than a year
-- step back by whole years (2 to 5) so the two periods never overlap.
-- Labels as on the old intersections page: "2026 YTD" / "2025 YTD", short '26 / '25.
WITH cur AS (
    SELECT
      '${inputs.date_range.start}'::DATE AS start_date,
      LEAST('${inputs.date_range.end}'::DATE,
            (SELECT MAX(LAST_RECORD) FROM crashes.crashes)::DATE) + INTERVAL '1 day' AS end_date
),
off AS (
    SELECT *,
      CASE
        WHEN end_date > start_date + INTERVAL '4 year' THEN INTERVAL '5 year'
        WHEN end_date > start_date + INTERVAL '3 year' THEN INTERVAL '4 year'
        WHEN end_date > start_date + INTERVAL '2 year' THEN INTERVAL '3 year'
        WHEN end_date > start_date + INTERVAL '1 year' THEN INTERVAL '2 year'
        ELSE INTERVAL '1 year'
      END AS step
    FROM cur
),
p AS (
    SELECT start_date, end_date,
        (start_date - step)::DATE AS prior_start,
        (end_date   - step)::DATE AS prior_end,
        start_date = DATE_TRUNC('year', (SELECT MAX(LAST_RECORD) FROM crashes.crashes)::DATE)
          AND '${inputs.date_range.end}'::DATE = end_date - INTERVAL '1 day' AS is_ytd
    FROM off
),
labels AS (
    SELECT *,
      CASE
        WHEN start_date = DATE_TRUNC('year', start_date)
         AND end_date = DATE_TRUNC('year', start_date) + INTERVAL '1 year'
          THEN EXTRACT(YEAR FROM start_date)::VARCHAR
        WHEN is_ytd THEN EXTRACT(YEAR FROM (end_date - INTERVAL '1 day'))::VARCHAR || ' YTD'
        ELSE strftime(start_date, '%m/%d/%y') || '-' || strftime(end_date - INTERVAL '1 day', '%m/%d/%y')
      END AS current_label,
      CASE
        WHEN prior_start = DATE_TRUNC('year', prior_start)
         AND prior_end = DATE_TRUNC('year', prior_start) + INTERVAL '1 year'
          THEN EXTRACT(YEAR FROM prior_start)::VARCHAR
        WHEN is_ytd THEN EXTRACT(YEAR FROM (prior_end - INTERVAL '1 day'))::VARCHAR || ' YTD'
        ELSE strftime(prior_start, '%m/%d/%y') || '-' || strftime(prior_end - INTERVAL '1 day', '%m/%d/%y')
      END AS prior_label
    FROM p
)
SELECT *,
    -- short forms for the tab: '26 vs '25 YTD (date-range labels stay as they are)
    CASE WHEN regexp_matches(current_label, '^[0-9]{4}')
         THEN '''' || regexp_replace(substr(current_label, 3), ' YTD$', '')
         ELSE current_label END AS current_short,
    CASE WHEN regexp_matches(prior_label, '^[0-9]{4}')
         THEN '''' || substr(prior_label, 3)
         ELSE prior_label END AS prior_short
FROM labels
```

```sql inj_prior
-- Same as inj, over the comparison period.
SELECT
    LOCATION_ID, CCN, REPORTDATE, MODE, SEVERITY, AGE, TYPE_OF_CRASH, "COUNT",
    CASE SEVERITY WHEN 'Fatal' THEN 10 WHEN 'Major' THEN 5 WHEN 'Minor' THEN 1 ELSE 0 END
        * "COUNT" AS pts
FROM crashes.crashes
WHERE LOCATION_ID IS NOT NULL
  AND MODE IN ${inputs.multi_mode_dd.value}
  AND SEVERITY IN ${inputs.multi_severity.value}
  AND AGE BETWEEN ${inputs.min_age.value} AND ${inputs.max_age.value}
  AND ('${inputs.magnets.value}' = 'include' OR MAGNET_STATUS IS NULL)
  AND REPORTDATE >= (SELECT prior_start FROM ${periods})
  AND REPORTDATE <  (SELECT prior_end   FROM ${periods})
```

```sql loc_info
-- Every location: name, type, flag, area and map point (fixed, full history).
-- The ranking, the comparison and the detail panel all draw on this.
WITH loc_raw AS (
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
)
SELECT
    a.LOCATION_ID, a.location_name, a.location_type, a.location_flag,
    ar.ward, ar.anc, ar.smd,
    COALESCE('Ward ' || ar.ward || ' · SMD ' || ar.smd, a.location_type)
        || CASE WHEN '${inputs.magnets.value}' = 'include'
                THEN COALESCE(' · ' || a.location_flag, '') ELSE '' END AS loc_sub,
    -- area filters; an ANC or SMD left over from another ward is ignored
    COALESCE(ar.ward, '') LIKE '${inputs.ward.value}'
      AND (COALESCE(ar.anc, '') LIKE '${inputs.anc.value}'
           OR '${inputs.anc.value}' NOT IN (SELECT anc FROM ${ancs}))
      AND (COALESCE(ar.smd, '') LIKE '${inputs.smd.value}'
           OR '${inputs.smd.value}' NOT IN (SELECT smd FROM ${smds})) AS in_area,
    s.LATITUDE, s.LONGITUDE
FROM loc_attr a
JOIN dui.locations s USING (LOCATION_ID)
LEFT JOIN ${loc_area} ar USING (LOCATION_ID)
```

```sql loc_stats
-- Current-period counts and citywide rank, for every location with an injury.
WITH agg AS (
    SELECT
        LOCATION_ID,
        SUM(pts)            AS inj_pts,
        SUM(CASE WHEN SEVERITY = 'Fatal' THEN "COUNT" ELSE 0 END) AS fatal,
        SUM(CASE WHEN SEVERITY = 'Major' THEN "COUNT" ELSE 0 END) AS major,
        SUM(CASE WHEN SEVERITY = 'Minor' THEN "COUNT" ELSE 0 END) AS minor,
        COUNT(DISTINCT CCN) AS crashes
    FROM ${inj}
    GROUP BY LOCATION_ID
)
SELECT *,
    RANK() OVER (ORDER BY inj_pts DESC, fatal DESC, major DESC, crashes DESC) AS city_rank
FROM agg
```

```sql loc_rank
-- The ranking: locations in the area filters, top N by citywide rank.
SELECT i.* EXCLUDE (in_area), t.* EXCLUDE (LOCATION_ID)
FROM ${loc_info} i
JOIN ${loc_stats} t USING (LOCATION_ID)
WHERE i.in_area
QUALIFY ROW_NUMBER() OVER (ORDER BY t.city_rank, i.location_name, i.LOCATION_ID)
        <= CASE WHEN '${inputs.top_n.value}' = 'all' THEN 1000000
                ELSE CAST('${inputs.top_n.value}' AS INTEGER) END
```

```sql loc_yoy
-- The comparison: Injury Score this period vs the comparison period, for every
-- location with an injury in either one (so drops to zero show too). Top N by
-- the size of the change.
WITH cur AS (SELECT LOCATION_ID, SUM(pts) AS cur_pts FROM ${inj} GROUP BY 1),
pri AS (SELECT LOCATION_ID, SUM(pts) AS pri_pts FROM ${inj_prior} GROUP BY 1),
both_periods AS (
    SELECT LOCATION_ID, COALESCE(cur_pts, 0) AS cur_pts, COALESCE(pri_pts, 0) AS pri_pts
    FROM cur FULL OUTER JOIN pri USING (LOCATION_ID)
)
SELECT
    i.* EXCLUDE (in_area),
    b.cur_pts, b.pri_pts,
    b.cur_pts - b.pri_pts AS difference,
    t.city_rank
FROM both_periods b
JOIN ${loc_info} i USING (LOCATION_ID)
LEFT JOIN ${loc_stats} t USING (LOCATION_ID)
WHERE i.in_area
QUALIFY ROW_NUMBER() OVER (ORDER BY ABS(b.cur_pts - b.pri_pts) DESC, b.cur_pts DESC, i.location_name, i.LOCATION_ID)
        <= CASE WHEN '${inputs.top_n.value}' = 'all' THEN 1000000
                ELSE CAST('${inputs.top_n.value}' AS INTEGER) END
```

```sql loc_map
-- Lowest first, so the highest-ranked points are drawn on top.
-- "Injury Score" is a copy of inj_pts: the map legend takes its title from the
-- value column's name.
SELECT *, inj_pts AS "Injury Score" FROM ${loc_rank}
ORDER BY city_rank DESC
```

```sql yoy_map
-- Smallest changes first, so the largest increases and decreases are drawn on
-- top. diff_abs makes the color scale symmetric around zero.
SELECT *,
    difference AS "Change in Injury Score",
    GREATEST(MAX(ABS(difference)) OVER (), 1) AS diff_abs
FROM ${loc_yoy}
WHERE difference <> 0
ORDER BY ABS(difference)
```

```sql loc_base
-- The ranking table's data, narrowed to one location by a map click.
SELECT *
FROM ${loc_rank}
WHERE (CASE
        WHEN length('${inputs.loc_select.LOCATION_ID}') >= 32
            THEN LOCATION_ID = '${inputs.loc_select.LOCATION_ID}'
        ELSE TRUE
       END)
ORDER BY city_rank, location_name
```

```sql yoy_base
-- The comparison table's data, narrowed the same way.
SELECT *
FROM ${loc_yoy}
WHERE (CASE
        WHEN length('${inputs.loc_select.LOCATION_ID}') >= 32
            THEN LOCATION_ID = '${inputs.loc_select.LOCATION_ID}'
        ELSE TRUE
       END)
ORDER BY ABS(difference) DESC, location_name
```

```sql sel_id
-- The one location a map click or a table pick narrows to (no row otherwise).
-- Both tabs' tables write the same input, loc_pick: only the open tab's table
-- exists, and an input whose table was never drawn has no value at all, which
-- broke this query until the Year Over Year tab had been opened once. Picks are WHERE fragments on LOCATION_ID, so they run against the
-- plain location list, which keeps the detail queries from re-running the
-- ranking and the comparison.
WITH ids AS (
    SELECT LOCATION_ID FROM dui.locations
    WHERE (CASE
            WHEN length('${inputs.loc_select.LOCATION_ID}') >= 32
                THEN LOCATION_ID = '${inputs.loc_select.LOCATION_ID}'
            ELSE TRUE
           END)
),
chosen AS (SELECT LOCATION_ID FROM ids WHERE ${inputs.loc_pick})
SELECT LOCATION_ID FROM chosen WHERE (SELECT COUNT(*) FROM chosen) = 1
```

```sql selected_loc
-- The selected location's details. Works for a location with no injuries this
-- period (picked from the comparison), whose counts are then zero.
SELECT
    i.* EXCLUDE (in_area),
    COALESCE(t.inj_pts, 0) AS inj_pts, COALESCE(t.fatal, 0) AS fatal,
    COALESCE(t.major, 0) AS major, COALESCE(t.minor, 0) AS minor,
    COALESCE(t.crashes, 0) AS crashes, t.city_rank,
    CASE WHEN i.location_type = 'Intersection' THEN i.LOCATION_ID END AS INTERSECTIONKEY,
    CASE WHEN i.location_type = 'Block'        THEN i.LOCATION_ID END AS SEGMENT_ID,
    -- color of the detail map's dot: the most severe injury here (gray: none this period)
    CASE WHEN t.fatal > 0 THEN '#ff5a53' WHEN t.major > 0 THEN '#ff9412'
         WHEN t.minor > 0 THEN '#ffdf00' ELSE '#9ca3af' END AS worst_color,
    '${inputs.magnets.value}' = 'include' AS errors_included
FROM ${loc_info} i
LEFT JOIN ${loc_stats} t USING (LOCATION_ID)
WHERE i.LOCATION_ID IN (SELECT LOCATION_ID FROM ${sel_id})
```

```sql sel_groups_open
-- Year groups start open when the date range sits inside one calendar year
-- (Year to Today, Last Year, Last 30 Days in mid-year), closed when it spans years.
SELECT YEAR('${inputs.date_range.start}'::DATE) = YEAR('${inputs.date_range.end}'::DATE) AS open
```

```sql sel_by_mode
-- Fatalities and injuries at the selected location, by road user.
SELECT
    MODE AS road_user,
    SUM(CASE WHEN SEVERITY = 'Fatal' THEN "COUNT" ELSE 0 END) AS killed,
    SUM(CASE WHEN SEVERITY = 'Major' THEN "COUNT" ELSE 0 END) AS major,
    SUM(CASE WHEN SEVERITY = 'Minor' THEN "COUNT" ELSE 0 END) AS minor,
    SUM(pts) AS score
FROM ${inj}
WHERE LOCATION_ID IN (SELECT LOCATION_ID FROM ${sel_id})
GROUP BY MODE
ORDER BY score DESC, road_user
```


```sql sel_crashes
-- One row per fatality or injury at the selected location, newest first,
-- grouped by year in the table ("2025 (12)": year and its count).
SELECT
    REPORTDATE,
    YEAR(REPORTDATE)::VARCHAR || ' (' || COUNT(*) OVER (PARTITION BY YEAR(REPORTDATE)) || ')' AS year_group,
    MODE          AS road_user,
    SEVERITY      AS severity,
    CASE WHEN AGE >= 120 THEN NULL ELSE AGE END AS age,
    TYPE_OF_CRASH AS crash_type,
    pts           AS score,
    CCN,
    LATITUDE, LONGITUDE
FROM ${inj}
WHERE LOCATION_ID IN (SELECT LOCATION_ID FROM ${sel_id})
ORDER BY REPORTDATE DESC
```

```sql sel_years
-- Year Over Year detail: the selected location's fatalities and injuries in
-- every year since 2017, over the same calendar window each year: the selected
-- dates' window when they sit inside one calendar year (Year to Today -> Jan 1
-- to the latest date, every year), otherwise full calendar years. One group per
-- year ("2025 YTD (7)"), closed by default, with its Injury Score subtotal.
WITH p AS (
    SELECT start_date, end_date, is_ytd,
        YEAR(start_date) = YEAR(end_date - INTERVAL '1 day') AS one_year,
        start_date = DATE_TRUNC('year', start_date)
          AND end_date = DATE_TRUNC('year', start_date) + INTERVAL '1 year' AS full_year
    FROM ${periods}
),
last_day AS (SELECT MAX(LAST_RECORD)::DATE + INTERVAL '1 day' AS d FROM crashes.crashes),
win AS (
    SELECT y::INTEGER AS y,
        CASE WHEN one_year THEN start_date - to_years(YEAR(start_date)::INTEGER - y::INTEGER)
             ELSE make_date(y::INTEGER, 1, 1) END AS w_start,
        CASE WHEN one_year THEN end_date - to_years(YEAR(start_date)::INTEGER - y::INTEGER)
             ELSE make_date(y::INTEGER + 1, 1, 1) END AS w_end,
        one_year, is_ytd, full_year
    FROM range(2017, (SELECT YEAR(MAX(LAST_RECORD)) FROM crashes.crashes) + 1) t(y), p
),
rows AS (
    SELECT w.*, c.REPORTDATE, c.MODE, c.SEVERITY, c.AGE, c.TYPE_OF_CRASH, c.CCN,
        CASE c.SEVERITY WHEN 'Fatal' THEN 10 WHEN 'Major' THEN 5 WHEN 'Minor' THEN 1 ELSE 0 END
            * c."COUNT" AS pts
    FROM win w
    JOIN crashes.crashes c
      ON c.REPORTDATE >= w.w_start AND c.REPORTDATE < w.w_end
    WHERE c.LOCATION_ID IN (SELECT LOCATION_ID FROM ${sel_id})
      AND c.MODE IN ${inputs.multi_mode_dd.value}
      AND c.SEVERITY IN ${inputs.multi_severity.value}
      AND c.AGE BETWEEN ${inputs.min_age.value} AND ${inputs.max_age.value}
      AND ('${inputs.magnets.value}' = 'include' OR c.MAGNET_STATUS IS NULL)
)
SELECT
    y::VARCHAR
      -- YTD windows, and a year the data does not cover yet, read "YTD"
      || CASE WHEN is_ytd OR w_end > (SELECT d FROM last_day) THEN ' YTD' ELSE '' END
      || ' (' || COUNT(*) OVER (PARTITION BY y) || ')' AS year_group,
    REPORTDATE,
    MODE          AS road_user,
    SEVERITY      AS severity,
    CASE WHEN AGE >= 120 THEN NULL ELSE AGE END AS age,
    TYPE_OF_CRASH AS crash_type,
    pts           AS score,
    CCN,
    CASE
      WHEN is_ytd THEN 'Year to Date (Jan 1 to ' || strftime(w_end - INTERVAL '1 day', '%b %-d') || ')'
      WHEN full_year OR NOT one_year THEN 'Full Calendar Years'
      ELSE strftime(w_start, '%b %-d') || ' to ' || strftime(w_end - INTERVAL '1 day', '%b %-d') || ' of Each Year'
    END AS window_label
FROM rows
ORDER BY y DESC, REPORTDATE DESC
```

```sql sel_years_summary
-- One row per year for the Year Over Year detail: counts and Injury Score,
-- from the same windows as sel_years (years with none are left out there too).
SELECT
    regexp_replace(year_group, ' \(\d+\)$', '') AS year,
    SUM(CASE WHEN severity = 'Fatal' THEN 1 ELSE 0 END) AS fatal,
    SUM(CASE WHEN severity = 'Major' THEN 1 ELSE 0 END) AS major,
    SUM(CASE WHEN severity = 'Minor' THEN 1 ELSE 0 END) AS minor,
    COUNT(DISTINCT CCN) AS crashes,
    SUM(score) AS score
FROM ${sel_years}
GROUP BY year_group
ORDER BY MIN(REPORTDATE) DESC
```


Ranks intersections and blocks in DC by the road users injured in crashes there. It uses DDOT's High Injury Network severity score (<a href="#how-to-use" on:click|preventDefault={openHowTo}>see more</a>). Use the **Road User** filter to focus on one group, for example pedestrians.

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
    // "Last Year" counts back from the last record. Around New Year the last record
    // can still be in the prior year (reporting lag); then "Year to Today" covers that year.
    const lastRecordYear = Number(String(last_record?.[0]?.end_date ?? '').slice(0, 4));
    const dataStillInPriorYear = lastRecordYear > 0 && lastRecordYear < year;
    if (!inFirstWeek) return 'Year to Today';
    return dataStillInPriorYear ? 'Year to Today' : 'Last Year';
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
defaultValue={['Fatal', 'Major', 'Minor']}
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

<Dropdown name="magnets" title="Location Errors" defaultValue="exclude"
    description="Before October 2026, MPD's geocoding placed crashes it could not locate on a few default points. Excluded by default, so they do not inflate the locations they sit on.">
    <DropdownOption value="exclude" valueLabel="Exclude"/>
    <DropdownOption value="include" valueLabel="Include"/>
</Dropdown>

<Dropdown name="top_n" title="Locations" defaultValue="500">
    <DropdownOption value="100" valueLabel="Top 100"/>
    <DropdownOption value="500" valueLabel="Top 500"/>
    <DropdownOption value="all" valueLabel="All"/>
</Dropdown>

<!-- One set of tabs for the map and the table together. Labels are fixed: a tab whose
     label changes after the queries load re-registers at the end of the tab list, which
     made the comparison tab open first. Only the active tab is drawn, so each tab has its
     own map, table and detail panel. -->
<Tabs>
<Tab id="current" label="Ranking" selected>

<div class="invert-on-mobile">
<Grid cols=2>
    <Group>
        <div style="font-size: 14px;">
            <b>{`${top_label[0].label}`} Locations by Injury Score ({periods[0].current_label})</b>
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
            <Points data={loc_map} name=loc_select lat=LATITUDE long=LONGITUDE value="Injury Score" min=0 opacity=0.8 ignoreZoom=false
                tooltipClass="vz-wrap-tooltip"
                tooltip={[
                    {id: 'location_name', valueClass: 'text-l font-semibold', showColumnName: false},
                    {id: 'loc_sub', showColumnName: false},
                    {id: 'city_rank', title: 'Rank'},
                    {id: 'inj_pts', title: 'Injury Score'},
                    {id: 'fatal', title: 'Fatalities'},
                    {id: 'major', title: 'Major Injuries'},
                    {id: 'minor', title: 'Minor Injuries'},
                    {id: 'crashes', title: 'Crashes'}
                ]} />
        </BaseMap>
        <Note>Each dot is an intersection or a block. The purple lines represent DC's High Injury Network.</Note>
        <Note>
            The latest crash record in the dataset is from <Value data={last_record} column="latest_record"/> and the data was last updated on <Value data={last_record} column="latest_update"/> hrs.
        </Note>
    </Group>
    <Group>
        <div style="font-size: 14px; margin-bottom: 4px;">
            <b>{`${top_label[0].label}`} Locations Ranked by Injury Score ({periods[0].current_label})</b>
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
                { id: 'city_rank',     title: 'Rank', fmt: 'num' },
                { id: 'location_name', title: 'Location', sub: 'loc_sub' },
                { id: 'inj_pts',       title: 'Injury Score', fmt: 'num', colorscale: true, colorMin: 0 },
                { id: 'fatal',         title: 'Fatalities', fmt: 'num' },
                { id: 'major',         title: 'Major Injuries', fmt: 'num' },
                { id: 'minor',         title: 'Minor Injuries', fmt: 'num' },
                { id: 'crashes',       title: 'Crashes', fmt: 'num' }
            ]}
            initialSort={{ col: 'city_rank', dir: 'asc' }}
        />
        <Note>
            Injury Score: 10 per fatality, 5 per major injury, 1 per minor injury. Ties rank by fatalities, then major injuries, then crashes.<br/>
            Rank is citywide for the selected dates, road users, ages and severities; the Ward, ANC, SMD and Locations filters narrow the list without re-ranking it.
        </Note>
        {:else}
        <Note>
            No locations have fatalities or injuries for the selected filters. Try a longer date range, more road users or severities, or another ward, ANC or SMD.
        </Note>
        {/if}

        {#if selected_loc.length === 1}
        <div style="font-size: 14px; margin-top: 12px;">
            <b>{selected_loc[0].location_name}</b>
            <span style="display:block; font-size: 12px; color: #6c757d;">
                {selected_loc[0].location_type}{selected_loc[0].ward ? ` · Ward ${selected_loc[0].ward} · ANC ${selected_loc[0].anc} · SMD ${selected_loc[0].smd}` : ''} · {selected_loc[0].city_rank ? `rank ${selected_loc[0].city_rank} · ` : ''}Injury Score {selected_loc[0].inj_pts} ({periods[0].current_label})
            </span>
        </div>
        {#if selected_loc[0].location_flag && selected_loc[0].errors_included}
        <Alert status="warning">
            <b>{selected_loc[0].location_flag}.</b> Many crashes counted here sit on a single point that MPD's geocoding used as a default location before its October 2026 fix. Those crashes may have happened elsewhere, so this location's counts may be too high. Set Location Errors to Exclude to leave them out.
        </Alert>
        {:else if selected_loc[0].location_flag}
        <Note>
            Crashes MPD's geocoding placed on a default point here are left out (Location Errors: Exclude).
        </Note>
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
            <Areas data={selected_loc} geoJsonUrl='https://raw.githubusercontent.com/rafaelmorenoco/Crash-Injury-Dashboard-Frontend/main/static/Intersection_Points_buffers.geojson' geoId=INTERSECTIONKEY areaCol=INTERSECTIONKEY color=#1C00ff00 borderColor='#334155' borderWidth=3 ignoreZoom=false
                tooltip={[{id: 'location_name', showColumnName: false}]} />
            {:else}
            <Areas data={selected_loc} geoJsonUrl='https://raw.githubusercontent.com/rafaelmorenoco/Crash-Injury-Dashboard-Frontend/main/static/Roadway_Block_Segments.geojson' geoId=SEGMENT_ID areaCol=SEGMENT_ID color=#1C00ff00 borderColor='#334155' borderWidth=5 ignoreZoom=false
                tooltip={[{id: 'location_name', showColumnName: false}]} />
            {/if}
            <Points data={selected_loc} lat=LATITUDE long=LONGITUDE color={selected_loc[0].worst_color} opacity=0.95 ignoreZoom=true legend=false
                tooltipClass="vz-wrap-tooltip"
                tooltip={[
                    {id: 'location_name', valueClass: 'text-l font-semibold', showColumnName: false},
                    {id: 'loc_sub', showColumnName: false},
                    {id: 'city_rank', title: 'Rank'},
                    {id: 'inj_pts', title: 'Injury Score'},
                    {id: 'fatal', title: 'Fatalities'},
                    {id: 'major', title: 'Major Injuries'},
                    {id: 'minor', title: 'Minor Injuries'},
                    {id: 'crashes', title: 'Crashes'}
                ]} />
        </BaseMap>
        <Note>
            Gray outline: {selected_loc[0].location_type === 'Intersection' ? 'the 100 ft radius around the intersection' : 'the block'}. Crashes at one location often share the same few points and would hide each other, so the dot sums all of them at the location's center. Its color shows the most severe: <span style="color:#ff5a53">●</span> fatality, <span style="color:#ff9412">●</span> major injury, <span style="color:#d4b800">●</span> minor injury only.
        </Note>

        <DataTable data={sel_by_mode} rows=all rowShading=true wrapTitles=true totalRow=true title="Fatalities and Injuries by Road User ({periods[0].current_label})">
            <Column id=road_user title="Road User" totalAgg="Total"/>
            <Column id=killed    title="Fatalities"/>
            <Column id=major     title="Major Injuries"/>
            <Column id=minor     title="Minor Injuries"/>
            <Column id=score     title="Injury Score"/>
        </DataTable>

        <DataTable data={sel_crashes} rows=all search=true rowShading=true wrapTitles=true
            groupBy=year_group sort="year_group desc" groupType=accordion subtotals=true groupsOpen={sel_groups_open[0].open}
            title="Fatalities and Injuries ({sel_crashes.length})">
            <!-- The year row shows "2025 (10)" in the first column; the rows show their own dates. -->
            <Column id=REPORTDATE title="Date" fmt='mm/dd/yy hh:mm'/>
            <Column id=road_user  title="Road User" totalAgg=" "/>
            <Column id=severity   title="Severity" totalAgg=" "/>
            <Column id=age        title="Age" totalAgg=" "/>
            <Column id=crash_type title="Crash Type" wrap=true totalAgg=" "/>
            <Column id=score      title="Injury Score" totalAgg="sum"/>
        </DataTable>
        {/if}
    </Group>
</Grid>
</div>

</Tab>
<Tab id="yoy" label="Year Over Year">

<div class="invert-on-mobile">
<Grid cols=2>
    <Group>
        <div style="font-size: 14px;">
            <b>Change in Injury Score, {periods[0].current_label} vs {periods[0].prior_label}</b>
            <span style="display:block; font-size: 12px; color: #6c757d;">
                Magenta: higher than in {periods[0].prior_label}. Cyan: lower. Select a location on the map for details.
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
            {#if yoy_map.length > 0}
            <Points data={yoy_map} name=loc_select lat=LATITUDE long=LONGITUDE value="Change in Injury Score"
                min={-yoy_map[0].diff_abs} max={yoy_map[0].diff_abs}
                colorPalette={['#00a3c4', '#f7f7f7', '#c2187a']} opacity=0.8 ignoreZoom=false
                tooltipClass="vz-wrap-tooltip"
                tooltip={[
                    {id: 'location_name', valueClass: 'text-l font-semibold', showColumnName: false},
                    {id: 'loc_sub', showColumnName: false},
                    {id: 'cur_pts', title: `Injury Score ${periods[0].current_label}`},
                    {id: 'pri_pts', title: `Injury Score ${periods[0].prior_label}`},
                    {id: 'difference', title: 'Change', fmt: '+#,##0;-#,##0;0'}
                ]} />
            {/if}
        </BaseMap>
        <Note>Each dot is an intersection or a block whose Injury Score changed. The purple lines represent DC's High Injury Network.</Note>
        <Note>
            The latest crash record in the dataset is from <Value data={last_record} column="latest_record"/> and the data was last updated on <Value data={last_record} column="latest_update"/> hrs.
        </Note>
    </Group>
    <Group>
        <div style="font-size: 14px; margin-bottom: 4px;">
            <b>{`${top_label[0].label}`} Changes in Injury Score, {periods[0].current_label} vs {periods[0].prior_label}</b>
            <span style="display:block; font-size: 12px; color: #6c757d;">
                Largest changes first, up or down. Select a row to see the location up close. Select a header to sort.
            </span>
        </div>
        {#if yoy_base.length > 0}
        <SelectableTable
            data={yoy_base}
            name=loc_pick
            valueCol=LOCATION_ID
            itemLabel=locations
            rows=12
            rowShading=true
            collapseOnSelect=true
            wrapTitles=true
            columns={[
                { id: 'location_name', title: 'Location', sub: 'loc_sub' },
                { id: 'cur_pts',       title: periods[0].current_label, fmt: 'num' },
                { id: 'pri_pts',       title: periods[0].prior_label, fmt: 'num' },
                // shaded with the change map's scale and range, so a cell matches its dot
                { id: 'difference',    title: 'Diff', fmt: 'delta',
                  colorscale: ['#00a3c4', '#f7f7f7', '#c2187a'],
                  colorMin: -(yoy_map[0]?.diff_abs ?? 1), colorMax: (yoy_map[0]?.diff_abs ?? 1),
                  colorText: '#000000' }
            ]}
        />
        <Note>
            Injury Score in each period (10 per fatality, 5 per major injury, 1 per minor injury) and the change between them.<br/>
            The comparison period is {periods[0].prior_label}: the same dates one year earlier, or whole years earlier for ranges longer than a year, so the two periods never overlap.
        </Note>
        {:else}
        <Note>
            No changes for the selected filters.
        </Note>
        {/if}

        {#if selected_loc.length === 1}
        <div style="font-size: 14px; margin-top: 12px;">
            <b>{selected_loc[0].location_name}</b>
            <span style="display:block; font-size: 12px; color: #6c757d;">
                {selected_loc[0].location_type}{selected_loc[0].ward ? ` · Ward ${selected_loc[0].ward} · ANC ${selected_loc[0].anc} · SMD ${selected_loc[0].smd}` : ''} · {selected_loc[0].city_rank ? `rank ${selected_loc[0].city_rank} · ` : ''}Injury Score {selected_loc[0].inj_pts} ({periods[0].current_label})
            </span>
        </div>
        {#if selected_loc[0].location_flag && selected_loc[0].errors_included}
        <Alert status="warning">
            <b>{selected_loc[0].location_flag}.</b> Many crashes counted here sit on a single point that MPD's geocoding used as a default location before its October 2026 fix. Those crashes may have happened elsewhere, so this location's counts may be too high. Set Location Errors to Exclude to leave them out.
        </Alert>
        {:else if selected_loc[0].location_flag}
        <Note>
            Crashes MPD's geocoding placed on a default point here are left out (Location Errors: Exclude).
        </Note>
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
            <Areas data={selected_loc} geoJsonUrl='https://raw.githubusercontent.com/rafaelmorenoco/Crash-Injury-Dashboard-Frontend/main/static/Intersection_Points_buffers.geojson' geoId=INTERSECTIONKEY areaCol=INTERSECTIONKEY color=#1C00ff00 borderColor='#334155' borderWidth=3 ignoreZoom=false
                tooltip={[{id: 'location_name', showColumnName: false}]} />
            {:else}
            <Areas data={selected_loc} geoJsonUrl='https://raw.githubusercontent.com/rafaelmorenoco/Crash-Injury-Dashboard-Frontend/main/static/Roadway_Block_Segments.geojson' geoId=SEGMENT_ID areaCol=SEGMENT_ID color=#1C00ff00 borderColor='#334155' borderWidth=5 ignoreZoom=false
                tooltip={[{id: 'location_name', showColumnName: false}]} />
            {/if}
            <Points data={selected_loc} lat=LATITUDE long=LONGITUDE color={selected_loc[0].worst_color} opacity=0.95 ignoreZoom=true legend=false
                tooltipClass="vz-wrap-tooltip"
                tooltip={[
                    {id: 'location_name', valueClass: 'text-l font-semibold', showColumnName: false},
                    {id: 'loc_sub', showColumnName: false},
                    {id: 'city_rank', title: 'Rank'},
                    {id: 'inj_pts', title: 'Injury Score'},
                    {id: 'fatal', title: 'Fatalities'},
                    {id: 'major', title: 'Major Injuries'},
                    {id: 'minor', title: 'Minor Injuries'},
                    {id: 'crashes', title: 'Crashes'}
                ]} />
        </BaseMap>
        <Note>
            Gray outline: {selected_loc[0].location_type === 'Intersection' ? 'the 100 ft radius around the intersection' : 'the block'}. Crashes at one location often share the same few points and would hide each other, so the dot sums all of them at the location's center. Its color shows the most severe: <span style="color:#ff5a53">●</span> fatality, <span style="color:#ff9412">●</span> major injury, <span style="color:#d4b800">●</span> minor injury only.
        </Note>

        {#if sel_years.length > 0}
        <DataTable data={sel_years_summary} rows=all rowShading=true wrapTitles=true
            title="Injury Score by Year, {sel_years[0].window_label}">
            <Column id=year    title="Year"/>
            <Column id=fatal   title="Fatalities"/>
            <Column id=major   title="Major Injuries"/>
            <Column id=minor   title="Minor Injuries"/>
            <Column id=crashes title="Crashes"/>
            <Column id=score   title="Injury Score" contentType=bar/>
        </DataTable>

        <DataTable data={sel_years} rows=all search=true rowShading=true wrapTitles=true
            groupBy=year_group sort="year_group desc" groupType=accordion subtotals=true groupsOpen=false
            title="Fatalities and Injuries by Year, {sel_years[0].window_label}">
            <!-- Each year row shows "2025 YTD (7)" and its Injury Score; expand it to see the rows. -->
            <Column id=REPORTDATE title="Date" fmt='mm/dd/yy hh:mm'/>
            <Column id=road_user  title="Road User" totalAgg=" "/>
            <Column id=severity   title="Severity" totalAgg=" "/>
            <Column id=age        title="Age" totalAgg=" "/>
            <Column id=crash_type title="Crash Type" wrap=true totalAgg=" "/>
            <Column id=score      title="Injury Score" totalAgg="sum"/>
        </DataTable>
        {:else}
        <Note>No fatalities or injuries here in this window in any year since 2017.</Note>
        {/if}
        {/if}
    </Group>
</Grid>
</div>

</Tab>
</Tabs>


<div id="how-to-use">
{#key howToKey}
<Details title="How to use this page" open={howToKey > 0}>

Each location is an **intersection** or a **block**, named the way MPD reports crashes. A crash within 100 feet of an intersection counts at that intersection; otherwise it counts on the nearest block within 200 feet. Blocks longer than 1,000 feet are split into parts of about 500 feet, each named after its nearest intersection.

Locations rank by **Injury Score**, which weighs each road user injured by severity, following the DDOT High Injury Network methodology: **10 per fatality, 5 per major injury, 1 per minor injury**. Ties rank by fatalities, then major injuries, then crashes. The score counts only the fatalities and injuries that match the **Road User**, **Age**, **Severity** and date filters, so selecting only Pedestrian ranks locations by pedestrian fatalities and injuries alone.

Each location is listed under one **SMD**, the one with most of its fatalities and injuries across all years, and under that SMD's **ANC** and **ward**. The Ward, ANC, SMD and Locations filters narrow the list without changing the rank, so a rank always means the same thing: the location's place citywide.

**Comparing periods.** The **Year Over Year** tab compares each location's Injury Score with the same dates one year earlier, for example 2026 YTD with 2025 YTD. Date ranges longer than a year compare with the same dates whole years earlier, so the two periods never overlap. The map colors each location by the change, magenta for higher and cyan for lower. The table lists the largest changes first, up or down, including locations with no fatalities or injuries in the current period. Select a location there to list its fatalities and injuries in every year since 2017, over the same dates each year (for example, January 1 to the latest date for Year to Today), one closed group per year with its Injury Score. Small numbers swing easily: a single fatality changes the score by 10.

**Reading the ranking.** One fatality adds 10 to the score, so a single fatal crash can put a location near the top. Read the counts next to the score: injuries across several crashes show a pattern; a single crash may be one event. Use the **Severity** filter to rank without fatalities, or on fatalities and major injuries alone.

**Location errors.** Before October 2026, MPD's geocoding placed some crashes it could not locate on a few default points, such as Eastern Ave NE & Southern Ave NE, Constitution Ave NE, and points along I-395, I-295 and I-695. The **Location Errors** filter leaves those crashes out by default, so they do not inflate the locations they sit on; the rest of each location's crashes still count. Set it to **Include** to count them; locations where those points hold a quarter or more of the fatalities and injuries are then labeled **Known location error** or **Possible location error**.

About 3% of fatalities and injuries are in crashes more than 200 feet from any intersection or block (ramps, parking lots, off-network spots); they are not assigned to a location and do not appear here.

</Details>
{/key}
</div>

<style>
  /* Map tooltips: Leaflet keeps tooltips on one line, so long location names ran
     off the screen. Let them wrap within a fixed width. */
  :global(.leaflet-tooltip.vz-wrap-tooltip) {
    white-space: normal;
    width: max-content;
    max-width: 280px;
  }
  :global(.leaflet-tooltip.vz-wrap-tooltip span) { overflow-wrap: anywhere; }

  /* On mobile, put the ranking table above the map (same as the impaired driving page). */
  @media (max-width: 639px) {
    .invert-on-mobile > :global(.grid) > :global(div:nth-child(1)) { order: 2; }
    .invert-on-mobile > :global(.grid) > :global(div:nth-child(2)) { order: 1; }
  }
</style>
