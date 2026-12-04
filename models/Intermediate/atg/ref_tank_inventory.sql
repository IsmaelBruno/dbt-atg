
SELECT
    depot_code,
    physical_tank_id,

    MAX(standard_product)
        FILTER (WHERE measurement_role = 'PRIMARY')
        AS standard_product,

    COUNT(*) AS channel_count,

    BOOL_OR(measurement_role = 'PRIMARY')
        AS has_primary_channel,

    BOOL_OR(measurement_role = 'BACKUP')
        AS has_backup_channel,

    COUNT(DISTINCT COALESCE(
        UPPER(TRIM(standard_product)),
        '__NULL__'
    )) > 1 AS product_mapping_mismatch,

    STRING_AGG(
        tank_id_raw,
        ', ' ORDER BY tank_id_raw
    ) AS measurement_channels

FROM {{ ref('ref_tank_measurement_channels') }}

GROUP BY
    depot_code,
    physical_tank_id
