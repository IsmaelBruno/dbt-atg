WITH primary_measurements AS (
    SELECT
        m.id,
        m.source_file,
        m.report_time,
        m.report_time AT TIME ZONE '{{ var("atg_timezone") }}'
            AS local_report_time,
        m.depot_code,
        c.physical_tank_id,
        c.tank_id_raw,
        c.standard_product,
        m.net_standard_volume_m3,
        m.nsv_diff
    FROM {{ ref('stg_tank_measurements') }} m
    INNER JOIN {{ ref('ref_tank_measurement_channels') }} c
        ON c.depot_code = m.depot_code
        AND c.tank_id_raw = m.tank_id_raw
        AND c.measurement_role = 'PRIMARY'
    WHERE m.depot_code IS NOT NULL
      AND TRIM(m.depot_code) <> ''
      AND m.report_time IS NOT NULL
      AND m.has_mapping
      AND c.standard_product IS NOT NULL
),

sequenced_measurements AS (
    SELECT
        *,
        LAG(id) OVER tank_history AS previous_measurement_id,
        LAG(report_time) OVER tank_history AS previous_report_time,
        LAG(local_report_time) OVER tank_history AS previous_local_report_time,
        LAG(net_standard_volume_m3) OVER tank_history AS previous_volume_m3
    FROM primary_measurements
    WINDOW tank_history AS (
        PARTITION BY depot_code, physical_tank_id, standard_product
        ORDER BY report_time, id
    )
),

variations AS (
    SELECT
        *,
        net_standard_volume_m3 - previous_volume_m3 AS variation_m3,
        100.0 * (net_standard_volume_m3 - previous_volume_m3)
            / NULLIF(previous_volume_m3, 0) AS variation_percent,
        CASE
            WHEN previous_local_report_time::time >= TIME '22:00:00'
                THEN previous_local_report_time::date
            ELSE previous_local_report_time::date - 1
        END AS previous_night_date,
        CASE
            WHEN local_report_time::time <= TIME '05:15:00'
                THEN local_report_time::date - 1
            ELSE local_report_time::date
        END AS current_night_date,
        (
            previous_local_report_time::time >= TIME '22:00:00'
            OR previous_local_report_time::time <= TIME '05:15:00'
        ) AS previous_measurement_is_night,
        (
            local_report_time::time >= TIME '22:00:00'
            OR local_report_time::time <= TIME '05:15:00'
        ) AS current_measurement_is_night
    FROM sequenced_measurements
    WHERE previous_report_time IS NOT NULL
)

SELECT
    id AS measurement_id,
    previous_measurement_id,
    source_file,
    depot_code,
    physical_tank_id,
    tank_id_raw,
    standard_product AS product,
    previous_report_time,
    report_time,
    previous_local_report_time,
    local_report_time,
    previous_volume_m3 AS volume_initial_m3,
    net_standard_volume_m3 AS volume_final_m3,
    variation_m3,
    variation_percent,
    nsv_diff AS source_nsv_diff,
    current_night_date AS night_date
FROM variations
WHERE report_time > previous_report_time
  AND previous_measurement_is_night
  AND current_measurement_is_night
  AND previous_night_date = current_night_date
  AND report_time - previous_report_time <= INTERVAL '7 hours'
  AND previous_volume_m3 IS NOT NULL
  AND net_standard_volume_m3 IS NOT NULL
