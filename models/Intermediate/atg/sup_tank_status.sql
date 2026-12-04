
{{ config(materialized='view') }}

WITH channel_aggregation AS (
    SELECT
        depot_code,
        physical_tank_id,

        BOOL_OR(channel_status = 'Canal opérationnel')
            FILTER (WHERE measurement_role = 'PRIMARY')
            AS primary_ok,

        BOOL_OR(channel_status = 'Canal opérationnel')
            FILTER (WHERE measurement_role = 'BACKUP')
            AS backup_ok,

        MAX(last_report_time)
            FILTER (WHERE measurement_role = 'PRIMARY')
            AS primary_last_report,

        MAX(last_report_time)
            FILTER (WHERE measurement_role = 'BACKUP')
            AS backup_last_report,

        COUNT(*) FILTER (
            WHERE channel_status <> 'Canal opérationnel'
        ) AS anomaly_count,

        STRING_AGG(
            anomaly_code,
            ', ' ORDER BY measurement_role
        ) FILTER (WHERE anomaly_code IS NOT NULL)
            AS anomaly_codes

    FROM {{ ref('sup_channel_status') }}
    GROUP BY depot_code, physical_tank_id
)

SELECT
    i.depot_code,
    i.physical_tank_id,
    i.standard_product,
    i.channel_count,
    i.has_primary_channel,
    i.has_backup_channel,
    i.product_mapping_mismatch,
    i.measurement_channels,

    COALESCE(c.primary_ok, FALSE) AS primary_ok,
    COALESCE(c.backup_ok, FALSE) AS backup_ok,

    c.primary_last_report,
    c.backup_last_report,

    COALESCE(c.anomaly_count, 0) AS anomaly_count,
    c.anomaly_codes,

    CASE
        WHEN c.depot_code IS NULL
            THEN 'Aucune donnée pour le bac'

        WHEN NOT COALESCE(c.primary_ok, FALSE)
             AND NOT COALESCE(c.backup_ok, FALSE)
            THEN 'Bac indisponible'

        WHEN COALESCE(c.primary_ok, FALSE)
             AND (
                 NOT i.has_backup_channel
                 OR COALESCE(c.backup_ok, FALSE)
             )
            THEN 'Bac opérationnel'

        ELSE 'Bac en fonctionnement dégradé'
    END AS tank_status

FROM {{ ref('ref_tank_inventory') }} i

LEFT JOIN channel_aggregation c
    ON c.depot_code = i.depot_code
    AND c.physical_tank_id = i.physical_tank_id
