
SELECT
    depot_code,
    tank_id_raw,
    REGEXP_REPLACE(
        TRIM(tank_id_raw),
        '-?S$',
        '',
        'i'
    ) AS physical_tank_id,
    CASE
        WHEN TRIM(tank_id_raw) ~* '-?S$' THEN 'BACKUP'
        ELSE 'PRIMARY'
    END AS measurement_role,
    raw_product,
    standard_product
FROM {{ ref('ref_tank_products_simple') }}
