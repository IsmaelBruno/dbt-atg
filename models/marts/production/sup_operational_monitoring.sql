{{ config(materialized='table') }}

WITH depot_rows AS (
    SELECT
        CONCAT('DEPOT_STATUS|', d.depot_code) AS event_id,
        'État du dépôt' AS record_type,
        d.depot_code,
        NULL::text AS physical_tank_id,
        NULL::text AS tank_id_raw,
        NULL::text AS product,
        NULL::date AS night_date,
        COALESCE(
            d.latest_report_time AT TIME ZONE '{{ var("atg_timezone") }}',
            d.evaluated_at AT TIME ZONE '{{ var("atg_timezone") }}'
        ) AS event_start,
        NULL::timestamp AS event_end,
        NULL::numeric AS volume_initial_m3,
        NULL::numeric AS volume_final_m3,
        NULL::numeric AS variation_m3,
        NULL::numeric AS variation_percent,
        NULL::numeric AS source_nsv_diff,
        NULL::text AS reported_flow_status,
        CASE WHEN d.depot_status = 'Dépôt opérationnel' THEN 'Information' ELSE 'À examiner' END AS severity,
        CASE
            WHEN d.depot_status = 'Dépôt opérationnel' THEN NULL
            WHEN d.depot_status = 'Interruption de collecte au dépôt' THEN 'DEPOT_DATA_OUTAGE'
            ELSE 'DEPOT_DEGRADED'
        END AS anomaly_key,
        CASE WHEN d.depot_status = 'Dépôt opérationnel' THEN NULL ELSE d.depot_status END AS anomaly_code,
        CASE
            WHEN d.depot_status = 'Dépôt opérationnel' THEN 'Tous les canaux de mesure référencés ont transmis des données dans le délai de collecte prévu.'
            ELSE CONCAT(
                d.depot_status, ' : ',
                'canaux en retard : ', d.delayed_channels,
                '; canaux sans données : ', d.no_data_channels, '.'
            )
        END AS explanation,
        d.depot_status,
        NULL::text AS tank_status,
        d.latest_report_time AT TIME ZONE '{{ var("atg_timezone") }}' AS last_measurement_at,
        d.latest_measurement_age_minutes AS last_measurement_age_minutes,
        d.max_age_minutes AS max_channel_age_minutes,
        d.source_file_count AS report_file_count,
        d.measurement_count,
        d.channel_availability_pct,
        d.evaluated_at AT TIME ZONE '{{ var("atg_timezone") }}' AS evaluated_at
    FROM {{ ref('sup_depot_status') }} d
),

tank_rows AS (
    SELECT
        CONCAT('TANK_STATUS|', t.depot_code, '|', t.physical_tank_id) AS event_id,
        'État du bac' AS record_type,
        t.depot_code,
        t.physical_tank_id,
        NULL::text AS tank_id_raw,
        t.standard_product AS product,
        NULL::date AS night_date,
        COALESCE(
            GREATEST(t.primary_last_report, t.backup_last_report)
                AT TIME ZONE '{{ var("atg_timezone") }}',
            CURRENT_TIMESTAMP AT TIME ZONE '{{ var("atg_timezone") }}'
        ) AS event_start,
        NULL::timestamp AS event_end,
        NULL::numeric AS volume_initial_m3,
        NULL::numeric AS volume_final_m3,
        NULL::numeric AS variation_m3,
        NULL::numeric AS variation_percent,
        NULL::numeric AS source_nsv_diff,
        NULL::text AS reported_flow_status,
        CASE
            WHEN t.tank_status = 'Bac opérationnel' AND NOT t.product_mapping_mismatch
                THEN 'Information'
            ELSE 'À examiner'
        END AS severity,
        CASE
            WHEN t.product_mapping_mismatch OR t.tank_status <> 'Bac opérationnel'
                THEN CONCAT_WS(
                    ';',
                    CASE
                        WHEN t.product_mapping_mismatch THEN 'PRODUCT_MAPPING_MISMATCH'
                    END,
                    CASE
                        WHEN t.tank_status = 'Aucune donnée pour le bac' THEN 'TANK_NO_DATA'
                        WHEN t.tank_status = 'Bac indisponible' THEN 'TANK_UNAVAILABLE'
                        WHEN t.tank_status = 'Bac en fonctionnement dégradé' THEN 'TANK_DEGRADED'
                    END
                )
        END AS anomaly_key,
        CASE
            WHEN t.product_mapping_mismatch OR t.tank_status <> 'Bac opérationnel'
                THEN CONCAT_WS(
                    '; ',
                    CASE
                        WHEN t.product_mapping_mismatch
                            THEN 'Produit incohérent entre les canaux principal et de secours'
                    END,
                    CASE
                        WHEN t.tank_status <> 'Bac opérationnel'
                            THEN t.tank_status
                    END
                )
        END AS anomaly_code,
        CASE
            WHEN t.product_mapping_mismatch OR t.tank_status <> 'Bac opérationnel'
                THEN CONCAT_WS(
                    '; ',
                    CASE WHEN t.product_mapping_mismatch
                        THEN 'Le produit associé au canal principal diffère de celui du canal de secours.'
                    END,
                    CASE
                        WHEN t.tank_status <> 'Bac opérationnel'
                            THEN CONCAT('État de collecte du bac : ', t.tank_status, '.')
                    END
                )
            ELSE 'Les canaux du bac ont transmis des données dans le délai prévu et leurs produits concordent.'
        END AS explanation,
        NULL::text AS depot_status,
        t.tank_status,
        GREATEST(t.primary_last_report, t.backup_last_report)
            AT TIME ZONE '{{ var("atg_timezone") }}' AS last_measurement_at,
        NULL::numeric AS last_measurement_age_minutes,
        NULL::numeric AS max_channel_age_minutes,
        NULL::bigint AS report_file_count,
        NULL::bigint AS measurement_count,
        NULL::numeric AS channel_availability_pct,
        CURRENT_TIMESTAMP AT TIME ZONE '{{ var("atg_timezone") }}' AS evaluated_at
    FROM {{ ref('sup_tank_status') }} t
),

outage_rows AS (
    SELECT
        o.event_id,
        'Interruption de collecte' AS record_type,
        o.depot_code,
        NULL::text AS physical_tank_id,
        NULL::text AS tank_id_raw,
        NULL::text AS product,
        NULL::date AS night_date,
        o.event_start AT TIME ZONE '{{ var("atg_timezone") }}' AS event_start,
        o.event_end AT TIME ZONE '{{ var("atg_timezone") }}' AS event_end,
        NULL::numeric AS volume_initial_m3,
        NULL::numeric AS volume_final_m3,
        NULL::numeric AS variation_m3,
        NULL::numeric AS variation_percent,
        NULL::numeric AS source_nsv_diff,
        NULL::text AS reported_flow_status,
        'À examiner' AS severity,
        o.event_scope AS anomaly_key,
        CASE o.event_scope
            WHEN 'DEPOT_WIDE_GAP' THEN 'Interruption généralisée à l’échelle du dépôt'
            WHEN 'MULTI_CHANNEL_GAP' THEN 'Interruption touchant plusieurs canaux'
            ELSE 'Interruption touchant un canal'
        END AS anomaly_code,
        CONCAT(
            CASE o.event_scope
                WHEN 'DEPOT_WIDE_GAP' THEN 'Interruption généralisée à l’échelle du dépôt'
                WHEN 'MULTI_CHANNEL_GAP' THEN 'Interruption touchant plusieurs canaux'
                ELSE 'Interruption touchant un canal'
            END,
            ' : durée de ', o.duration_minutes, ' minutes; canaux concernés : ',
            COALESCE(o.affected_channel_list, 'non précisés'), '.'
        ) AS explanation,
        NULL::text AS depot_status,
        NULL::text AS tank_status,
        o.event_start AT TIME ZONE '{{ var("atg_timezone") }}' AS last_measurement_at,
        NULL::numeric AS last_measurement_age_minutes,
        NULL::numeric AS max_channel_age_minutes,
        NULL::bigint AS report_file_count,
        NULL::bigint AS measurement_count,
        NULL::numeric AS channel_availability_pct,
        o.evaluated_at AT TIME ZONE '{{ var("atg_timezone") }}' AS evaluated_at
    FROM {{ ref('int_depot_outage_events') }} o
),

night_drop_rows AS (
    SELECT
        CONCAT(
            'NIGHT_DROP|', n.depot_code, '|', n.physical_tank_id, '|',
            n.measurement_id
        ) AS event_id,
        'Baisse de stock nocturne' AS record_type,
        n.depot_code,
        n.physical_tank_id,
        n.tank_id_raw,
        n.product,
        n.night_date,
        n.local_start_time AS event_start,
        n.local_end_time AS event_end,
        n.volume_initial_m3,
        n.volume_final_m3,
        n.variation_m3,
        n.variation_percent,
        n.source_nsv_diff,
        n.reported_flow_status,
        n.severity,
        n.anomaly_code AS anomaly_key,
        n.anomaly_label AS anomaly_code,
        n.explanation,
        NULL::text AS depot_status,
        NULL::text AS tank_status,
        n.local_end_time AS last_measurement_at,
        NULL::numeric AS last_measurement_age_minutes,
        NULL::numeric AS max_channel_age_minutes,
        NULL::bigint AS report_file_count,
        NULL::bigint AS measurement_count,
        NULL::numeric AS channel_availability_pct,
        CURRENT_TIMESTAMP AT TIME ZONE '{{ var("atg_timezone") }}' AS evaluated_at
    FROM {{ ref('int_night_stock_drop_candidates') }} n
)

SELECT
    *,
    event_start::date AS event_date
FROM depot_rows

UNION ALL

SELECT
    *,
    event_start::date AS event_date
FROM tank_rows

UNION ALL

SELECT
    *,
    event_start::date AS event_date
FROM outage_rows

UNION ALL

SELECT
    *,
    event_start::date AS event_date
FROM night_drop_rows
