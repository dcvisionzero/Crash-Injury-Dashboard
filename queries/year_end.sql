-- The "2026 Year-End (Preliminary)" heading: shown Jan 1–9, once the records reach Dec 31.
SELECT
    EXTRACT(YEAR FROM CURRENT_DATE)::INT - 1 AS year,
    EXTRACT(MONTH FROM CURRENT_DATE) = 1
        AND EXTRACT(DAY FROM CURRENT_DATE) <= 9
        AND MAX(LAST_RECORD)::DATE >= DATE_TRUNC('year', CURRENT_DATE) - INTERVAL '1 day' AS show_heading
FROM crashes.crashes
