{{ config(materialized='view') }}

WITH measurement_summary AS (
    SELECT
        depot_code,
        COUNT(*) AS measurement_count,
        COUNT(DISTINCT source_file) AS source_file_count,
        MAX(report_time) AS last_measurement_time
    FROM {{ ref('stg_tank_measurements') }}
    WHERE depot_code IS NOT NULL
      AND TRIM(depot_code) <> ''
      AND tank_id_raw IS NOT NULL
      AND TRIM(tank_id_raw) <> ''
      AND report_time IS NOT NULL
      AND has_mapping
    GROUP BY depot_code
),

channel_summary AS (
    SELECT
        depot_code,
        COUNT(*) AS total_channels,
        COUNT(*) FILTER (
            WHERE channel_status = 'Canal opérationnel'
        ) AS healthy_channels,
        COUNT(*) FILTER (
            WHERE channel_status = 'Canal en retard'
        ) AS delayed_channels,
        COUNT(*) FILTER (
            WHERE channel_status = 'Aucune donnée'
        ) AS no_data_channels,
        COUNT(*) FILTER (
            WHERE measurement_role = 'PRIMARY'
              AND channel_status <> 'Canal opérationnel'
        ) AS affected_primary_channels,
        COUNT(*) FILTER (
            WHERE measurement_role = 'BACKUP'
              AND channel_status <> 'Canal opérationnel'
        ) AS affected_backup_channels,
        COUNT(DISTINCT physical_tank_id) FILTER (
            WHERE channel_status <> 'Canal opérationnel'
        ) AS affected_tanks,
        MAX(last_report_time) AS latest_report_time,
        MIN(age_minutes) AS latest_measurement_age_minutes,
        MAX(age_minutes) AS max_age_minutes,
        MAX(evaluated_at) AS evaluated_at,
        MAX(max_delay_minutes) AS max_delay_minutes,
        STRING_AGG(
            tank_id_raw,
            ', ' ORDER BY tank_id_raw
        ) FILTER (
            WHERE channel_status <> 'Canal opérationnel'
        ) AS affected_channels

    FROM {{ ref('sup_channel_status') }}
    GROUP BY depot_code
)

SELECT
    c.*,
    m.last_measurement_time,
    COALESCE(m.measurement_count, 0) AS measurement_count,
    COALESCE(m.source_file_count, 0) AS source_file_count,
    'Nombre de fichiers source distincts observés' AS report_count_basis,

    COALESCE(cfg.is_active::boolean, TRUE) AS is_active,
    cfg.note AS depot_note,

    CASE
        -- 1. Dépôts inactifs dans la config (ex: SNR, MJG avec is_active = false)
        WHEN NOT COALESCE(cfg.is_active::boolean, TRUE) 
         AND c.latest_measurement_age_minutes <= 180
             THEN 'Reprise détectée, à réactiver'

        WHEN NOT COALESCE(cfg.is_active::boolean, TRUE)
             THEN 'Dépôt hors service'

        -- 2. Dépôt opérationnel dès lors que le dernier rapport global respecte le seuil du site 
        -- (Même s'il y a des retards mineurs isolés sur certains bacs, ex: TUL)
        WHEN c.latest_measurement_age_minutes <= c.max_delay_minutes
             THEN 'Dépôt opérationnel'

        -- 3. Interruption totale si TOUS les canaux du dépôt sont en panne
        WHEN c.delayed_channels + c.no_data_channels = c.total_channels
             THEN 'Interruption de collecte au dépôt'

        -- 4. Cas intermédiaire de dégradation globale
        ELSE 'Collecte du dépôt dégradée'
    END AS depot_status,

    ROUND(
        100.0 * c.healthy_channels
        / NULLIF(c.total_channels, 0),
        1
    ) AS channel_availability_pct

FROM channel_summary c
LEFT JOIN measurement_summary m
    ON m.depot_code = c.depot_code
LEFT JOIN {{ ref('ref_depot_config') }} cfg
    ON cfg.depot_code = c.depot_code