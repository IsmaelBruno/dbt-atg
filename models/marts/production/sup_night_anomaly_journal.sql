{{ config(materialized='view') }}

{% set tz = var('atg_timezone', 'Indian/Antananarivo') %}
{% set night_start_hour = var('night_start_hour', 22) %}
{% set night_end_hour = var('night_end_hour', 6) %}

WITH nights AS (
    SELECT
        (now() AT TIME ZONE '{{ tz }}')::date - 1 AS night_date
),

night_window AS (
    SELECT
        night_date,
        (night_date + make_interval(hours => {{ night_start_hour }}))::timestamp AS night_start_ts,
        (night_date + 1 + make_interval(hours => {{ night_end_hour }}))::timestamp AS night_end_ts
    FROM nights
),

outages AS (
    SELECT
        e.depot_code,
        (e.event_start AT TIME ZONE '{{ tz }}')::timestamp AS local_start_time,
        (COALESCE(e.event_end, now()) AT TIME ZONE '{{ tz }}')::timestamp AS local_end_time,
        e.duration_minutes,
        e.affected_tank_list,
        e.affected_channel_pct,
        e.event_scope,
        e.duration_category
    FROM {{ ref('int_depot_outage_events') }} e
    WHERE e.duration_category <> 'Retard de courte durée'
),

outage_missing_slots AS (
    SELECT
        n.night_date,
        o.depot_code,
        GREATEST(o.local_start_time, n.night_start_ts) AS display_start_time,
        LEAST(o.local_end_time, n.night_end_ts) AS display_end_time,
        o.local_start_time AS outage_start_time,
        o.local_end_time AS outage_end_time,
        o.duration_minutes,
        o.affected_tank_list,
        o.affected_channel_pct,
        o.event_scope,
        o.duration_category,
        COUNT(missing_hour)::int AS missing_hourly_reports
    FROM outages o
    JOIN night_window n
        ON o.local_start_time < n.night_end_ts
       AND o.local_end_time > n.night_start_ts
    LEFT JOIN LATERAL generate_series(
        date_trunc('hour', o.local_start_time) + interval '1 hour',
        date_trunc('hour', o.local_end_time) - interval '1 hour',
        interval '1 hour'
    ) AS missing_hour
        ON date_trunc('hour', o.local_end_time) - interval '1 hour'
           >= date_trunc('hour', o.local_start_time) + interval '1 hour'
    GROUP BY
        n.night_date,
        o.depot_code,
        GREATEST(o.local_start_time, n.night_start_ts),
        LEAST(o.local_end_time, n.night_end_ts),
        o.local_start_time,
        o.local_end_time,
        o.duration_minutes,
        o.affected_tank_list,
        o.affected_channel_pct,
        o.event_scope,
        o.duration_category
),

outage_journal AS (
    SELECT
        m.night_date,
        m.depot_code,
        'Coupure des rapports'::text AS anomaly_type,
        m.display_start_time AS local_start_time,
        m.outage_end_time AS local_end_time,
        (EXTRACT(EPOCH FROM (m.outage_end_time - m.display_start_time)) / 60)::numeric AS duration_minutes,
        m.affected_tank_list AS tanks,
        NULL::text AS product,
        NULL::double precision AS variation_m3,
        CASE
            WHEN m.event_scope = 'DEPOT_WIDE_GAP' THEN
                'Aucun rapport reçu venant du dépôt ('
                || m.missing_hourly_reports::text
                || ' rapport(s) horaire(s) manquant(s))'
            ELSE
                'Rapports manquants sur '
                || ROUND(m.affected_channel_pct)::text
                || ' % des canaux'
        END AS detail,
        m.duration_category AS severity
    FROM outage_missing_slots m
),

-- Coupures EN COURS : aucun nouveau rapport n'est encore arrivé, donc
-- int_depot_outage_events (qui ne voit que les trous refermés par un rapport) ne les contient pas.
ongoing_outages AS (
    SELECT
        n.night_date,
        n.night_start_ts,
        d.depot_code,
        (d.latest_report_time AT TIME ZONE '{{ tz }}')::timestamp AS last_report_local,
        (now() AT TIME ZONE '{{ tz }}')::timestamp AS now_local,
        d.latest_measurement_age_minutes AS age_minutes,
        d.affected_channels
    FROM {{ ref('sup_depot_status') }} d
    CROSS JOIN night_window n
    WHERE d.is_active
      AND d.depot_status IN ('Interruption de collecte au dépôt', 'Collecte du dépôt dégradée')
      AND d.latest_measurement_age_minutes > 120
      AND (d.latest_report_time AT TIME ZONE '{{ tz }}')::timestamp < n.night_end_ts
),

ongoing_journal AS (
    SELECT
        o.night_date,
        o.depot_code,
        'Coupure des rapports'::text AS anomaly_type,
        GREATEST(o.last_report_local, o.night_start_ts) AS local_start_time,
        o.now_local AS local_end_time,
        (EXTRACT(EPOCH FROM (o.now_local - GREATEST(o.last_report_local, o.night_start_ts))) / 60)::numeric AS duration_minutes,
        o.affected_channels AS tanks,
        NULL::text AS product,
        NULL::double precision AS variation_m3,
        'Coupure en cours : aucun rapport reçu depuis '
            || to_char(o.last_report_local, 'DD/MM HH24:MI')
            || ' ('
            || FLOOR(o.age_minutes / 60)::int::text
            || ' h)' AS detail,
        CASE
            WHEN o.age_minutes <= 360 THEN 'Interruption de plusieurs heures'
            WHEN o.age_minutes <= 1440 THEN 'Interruption d’une demi-journée'
            WHEN o.age_minutes <= 10080 THEN 'Interruption de plusieurs jours'
            WHEN o.age_minutes <= 43200 THEN 'Interruption prolongée'
            ELSE 'Interruption historique'
        END AS severity
    FROM ongoing_outages o
),

drop_journal AS (
    SELECT
        n.night_date,
        d.depot_code,
        'Baisse de stock suspecte'::text AS anomaly_type,
        GREATEST(d.local_start_time::timestamp, n.night_start_ts) AS local_start_time,
        LEAST(d.local_end_time::timestamp, n.night_end_ts) AS local_end_time,
        (
            EXTRACT(
                EPOCH FROM (
                    LEAST(d.local_end_time::timestamp, n.night_end_ts)
                    - GREATEST(d.local_start_time::timestamp, n.night_start_ts)
                )
            ) / 60
        )::numeric AS duration_minutes,
        d.physical_tank_id AS tanks,
        d.product,
        d.variation_m3,
        'Volume '
            || ROUND(d.volume_initial_m3::numeric, 1)::text
            || ' → '
            || ROUND(d.volume_final_m3::numeric, 1)::text
            || ' m³ ('
            || ROUND(d.variation_m3::numeric, 1)::text
            || ') ; '
            || d.reported_flow_status AS detail,
        d.severity
    FROM {{ ref('int_night_stock_drop_candidates') }} d
    JOIN night_window n
        ON d.local_start_time::timestamp < n.night_end_ts
       AND d.local_end_time::timestamp > n.night_start_ts
    WHERE d.anomaly_code = 'SUSPICIOUS_NIGHT_DROP'
)

SELECT * FROM outage_journal
UNION ALL
SELECT * FROM ongoing_journal
UNION ALL
SELECT * FROM drop_journal