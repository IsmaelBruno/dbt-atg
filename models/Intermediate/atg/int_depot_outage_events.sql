
{{ config(materialized='view') }}

WITH history AS (
    SELECT
        depot_code,
        tank_id_raw,
        report_time,
        LAG(report_time) OVER (
            PARTITION BY depot_code, tank_id_raw
            ORDER BY report_time, id
        ) AS previous_report_time
    FROM {{ ref('stg_tank_measurements') }}
    WHERE depot_code IS NOT NULL
      AND tank_id_raw IS NOT NULL
      AND report_time IS NOT NULL
      AND has_mapping = TRUE
),

gaps AS (
    SELECT
        depot_code,
        tank_id_raw,

        REGEXP_REPLACE(
            TRIM(tank_id_raw),
            '-?S$',
            '',
            'i'
        ) AS physical_tank_id,

        previous_report_time AS gap_start,
        report_time AS gap_end,

        EXTRACT(
            EPOCH FROM (report_time - previous_report_time)
        ) / 60.0 AS gap_minutes

    FROM history
    WHERE previous_report_time IS NOT NULL
),

filtered_gaps AS (
    SELECT *
    FROM gaps
    WHERE gap_minutes >
        CASE
            WHEN depot_code = 'NSB' THEN 65
            ELSE 75
        END
),

grouped_events AS (
    SELECT
        depot_code,

        DATE_TRUNC('minute', gap_start) AS start_bucket,
        DATE_TRUNC('minute', gap_end) AS end_bucket,

        MIN(gap_start) AS event_start,
        MAX(gap_end) AS event_end,

        ROUND(MAX(gap_minutes)::numeric, 1) AS duration_minutes,

        COUNT(DISTINCT tank_id_raw) AS affected_channels,

        COUNT(DISTINCT physical_tank_id) AS affected_tanks,

        STRING_AGG(
            DISTINCT tank_id_raw,
            ', ' ORDER BY tank_id_raw
        ) AS affected_channel_list,

        STRING_AGG(
            DISTINCT physical_tank_id,
            ', ' ORDER BY physical_tank_id
        ) AS affected_tank_list

    FROM filtered_gaps
    GROUP BY
        depot_code,
        DATE_TRUNC('minute', gap_start),
        DATE_TRUNC('minute', gap_end)
),

expected_channels AS (
    SELECT
        depot_code,
        COUNT(DISTINCT tank_id_raw) AS expected_channels
    FROM {{ ref('ref_tank_measurement_channels') }}
    GROUP BY depot_code
)

SELECT
    MD5(
        CONCAT_WS(
            '|',
            e.depot_code,
            e.start_bucket::text,
            e.end_bucket::text
        )
    ) AS event_id,

    e.depot_code,
    e.event_start,
    e.event_end,
    e.duration_minutes,

    e.affected_tanks,
    e.affected_channels,
    x.expected_channels,

    ROUND(
        100.0 * e.affected_channels
        / NULLIF(x.expected_channels, 0),
        1
    ) AS affected_channel_pct,

    CASE
        WHEN e.affected_channels >= x.expected_channels
            THEN 'DEPOT_WIDE_GAP'
        WHEN e.affected_channels > 1
            THEN 'MULTI_CHANNEL_GAP'
        ELSE 'CHANNEL_GAP'
    END AS event_scope,

    CASE
        WHEN e.duration_minutes <= 120 THEN 'Retard de courte durée'
        WHEN e.duration_minutes <= 360 THEN 'Interruption de plusieurs heures'
        WHEN e.duration_minutes <= 1440 THEN 'Interruption d’une demi-journée'
        WHEN e.duration_minutes <= 10080 THEN 'Interruption de plusieurs jours'
        WHEN e.duration_minutes <= 43200 THEN 'Interruption prolongée'
        ELSE 'Interruption historique'
    END AS duration_category,

    e.affected_channel_list,
    e.affected_tank_list,

    CURRENT_TIMESTAMP AS evaluated_at

FROM grouped_events e
LEFT JOIN expected_channels x
    ON e.depot_code = x.depot_code
