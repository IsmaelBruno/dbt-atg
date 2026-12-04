
WITH latest_measurement AS (
    SELECT
        depot_code,
        tank_id_raw,
        MAX(report_time) AS last_report_time
    FROM {{ ref('stg_tank_measurements') }}
    WHERE depot_code IS NOT NULL
      AND TRIM(depot_code) <> ''
      AND tank_id_raw IS NOT NULL
      AND TRIM(tank_id_raw) <> ''
      AND report_time IS NOT NULL
      AND has_mapping
    GROUP BY
        depot_code,
        tank_id_raw
),

channel_status AS (
    SELECT
        c.depot_code,
        c.physical_tank_id,
        c.tank_id_raw,
        c.measurement_role,
        c.standard_product,

        lm.last_report_time,
        CURRENT_TIMESTAMP AS evaluated_at,

        CASE
            WHEN c.depot_code = 'NSB' THEN 65
            ELSE 75
        END AS max_delay_minutes

    FROM {{ ref('ref_tank_measurement_channels') }} c

    LEFT JOIN latest_measurement lm
        ON lm.depot_code = c.depot_code
        AND lm.tank_id_raw = c.tank_id_raw
)

SELECT
    *,

    ROUND(
        (
            EXTRACT(
                EPOCH FROM (evaluated_at - last_report_time)
            ) / 60
        )::numeric,
        1
    ) AS age_minutes,

    CASE
        WHEN last_report_time IS NULL THEN 'Aucune donnée'

        WHEN evaluated_at - last_report_time
            > max_delay_minutes * INTERVAL '1 minute'
            THEN 'Canal en retard'

        ELSE 'Canal opérationnel'
    END AS channel_status,

    CASE
        WHEN last_report_time IS NULL
            OR evaluated_at - last_report_time
                > max_delay_minutes * INTERVAL '1 minute'
        THEN
            CASE
                WHEN measurement_role = 'PRIMARY'
                    THEN 'PRIMARY_MISSING'
                ELSE 'BACKUP_MISSING'
            END
        ELSE NULL
    END AS anomaly_code

FROM channel_status
