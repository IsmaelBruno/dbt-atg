{{ config(materialized='view') }}

{#
  Table unique des notifications du « Centre de supervision ATG 24h/24 ».
  5 types : Mouvement suspect, Coupure de report, Écart T° ATG/JDE,
  Écart volume ATG/JDE, Écart JIPS vs ATG.
  Les 3 écarts JDE/JIPS restent vides tant que l'API n'existe pas.
  Doit rester une vue (dépend de l'heure courante).
#}

{% set tz = var('atg_timezone', 'Indian/Antananarivo') %}
{% set window_hours = var('notification_window_hours', 24) %}
{% set red_minutes = var('report_outage_red_minutes', 120) %}

WITH ongoing_report_outage AS (
    -- Coupure en cours : aucun nouveau rapport n'est encore arrivé, donc
    -- int_depot_outage_events (qui ne voit que les trous refermés) ne la voit pas.
    SELECT
        CONCAT('REPORT_OUTAGE_ONGOING|', d.depot_code) AS notification_id,
        d.depot_code,
        'Coupure de report'::text AS event_type,
        CASE WHEN COALESCE(d.latest_measurement_age_minutes > {{ red_minutes }}, TRUE)
             THEN 'Rouge' ELSE 'Orange' END AS severity,
        CASE WHEN COALESCE(d.latest_measurement_age_minutes > {{ red_minutes }}, TRUE)
             THEN 2 ELSE 1 END AS severity_rank,
        'Actif'::text AS status,
        TRUE AS is_active,
        (d.latest_report_time AT TIME ZONE '{{ tz }}')::timestamp AS start_time,
        NULL::timestamp AS end_time,
        d.latest_measurement_age_minutes::numeric AS duration_minutes,
        d.affected_channels AS tanks,
        NULL::text AS product,
        d.latest_measurement_age_minutes::numeric AS measured_value,
        d.max_delay_minutes::numeric AS threshold_value,
        CONCAT(
            'Aucun rapport depuis ',
            COALESCE(ROUND(d.latest_measurement_age_minutes)::text, 'une durée inconnue'),
            ' min ; canaux touchés : ',
            COALESCE(d.affected_channels, 'non précisés')
        ) AS detail
    FROM {{ ref('sup_depot_status') }} d
    WHERE d.is_active
      AND d.depot_status IN (
          'Interruption de collecte au dépôt',
          'Collecte du dépôt dégradée'
      )
),

closed_report_outage AS (
    -- Trous déjà refermés par un nouveau rapport : historique, non compté dans la carte.
    SELECT
        CONCAT('REPORT_OUTAGE|', o.event_id) AS notification_id,
        o.depot_code,
        'Coupure de report'::text AS event_type,
        CASE WHEN o.duration_minutes > {{ red_minutes }} THEN 'Rouge' ELSE 'Orange' END AS severity,
        CASE WHEN o.duration_minutes > {{ red_minutes }} THEN 2 ELSE 1 END AS severity_rank,
        'Résolu'::text AS status,
        FALSE AS is_active,
        (o.event_start AT TIME ZONE '{{ tz }}')::timestamp AS start_time,
        (o.event_end AT TIME ZONE '{{ tz }}')::timestamp AS end_time,
        o.duration_minutes::numeric AS duration_minutes,
        o.affected_tank_list AS tanks,
        NULL::text AS product,
        o.duration_minutes::numeric AS measured_value,
        NULL::numeric AS threshold_value,
        CONCAT(
            'Coupure de ', ROUND(o.duration_minutes), ' min (', o.event_scope,
            ') ; canaux : ', COALESCE(o.affected_channel_list, 'non précisés')
        ) AS detail
    FROM {{ ref('int_depot_outage_events') }} o
    INNER JOIN {{ ref('sup_depot_status') }} d
        ON d.depot_code = o.depot_code
       AND d.is_active
    WHERE o.event_end >= CURRENT_TIMESTAMP - {{ window_hours }} * INTERVAL '1 hour'
),

night_drop AS (
    -- Seuls les dépassements de seuil comptent (SUSPICIOUS_NIGHT_DROP).
    SELECT
        CONCAT('NIGHT_DROP|', n.depot_code, '|', n.physical_tank_id, '|', n.measurement_id) AS notification_id,
        n.depot_code,
        'Mouvement suspect'::text AS event_type,
        'Orange'::text AS severity,
        1 AS severity_rank,
        'À investiguer'::text AS status,
        TRUE AS is_active,
        n.local_start_time::timestamp AS start_time,
        n.local_end_time::timestamp AS end_time,
        (EXTRACT(EPOCH FROM (n.end_time - n.start_time)) / 60)::numeric AS duration_minutes,
        n.physical_tank_id AS tanks,
        n.product,
        n.variation_m3::numeric AS measured_value,
        n.minimum_drop_m3::numeric AS threshold_value,
        CONCAT(
            'Volume ', ROUND(n.volume_initial_m3::numeric, 1),
            ' → ', ROUND(n.volume_final_m3::numeric, 1),
            ' m³ ; ', n.reported_flow_status
        ) AS detail
    FROM {{ ref('int_night_stock_drop_candidates') }} n
    INNER JOIN {{ ref('sup_depot_status') }} d
        ON d.depot_code = n.depot_code
       AND d.is_active
    WHERE n.anomaly_code = 'SUSPICIOUS_NIGHT_DROP'
      AND n.end_time >= CURRENT_TIMESTAMP - {{ window_hours }} * INTERVAL '1 hour'
),

pending_api_events AS (
    -- Vide tant que l'API JDE/JIPS n'existe pas. Futurs event_type :
    --   'Écart T° ATG/JDE'     (seuil 1 °C)
    --   'Écart volume ATG/JDE' (seuil à définir)
    --   'Écart JIPS vs ATG'
    -- Remplacer par 3 SELECT ... UNION ALL avec exactement ces colonnes.
    SELECT
        NULL::text AS notification_id,
        NULL::text AS depot_code,
        NULL::text AS event_type,
        NULL::text AS severity,
        NULL::int AS severity_rank,
        NULL::text AS status,
        NULL::boolean AS is_active,
        NULL::timestamp AS start_time,
        NULL::timestamp AS end_time,
        NULL::numeric AS duration_minutes,
        NULL::text AS tanks,
        NULL::text AS product,
        NULL::numeric AS measured_value,
        NULL::numeric AS threshold_value,
        NULL::text AS detail
    WHERE FALSE
),

all_events AS (
    SELECT * FROM ongoing_report_outage
    UNION ALL
    SELECT * FROM closed_report_outage
    UNION ALL
    SELECT * FROM night_drop
    UNION ALL
    SELECT * FROM pending_api_events
)

SELECT
    *,
    CURRENT_TIMESTAMP AT TIME ZONE '{{ tz }}' AS evaluated_at
FROM all_events