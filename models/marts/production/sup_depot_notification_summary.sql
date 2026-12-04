{{ config(materialized='view') }}

{#
  Une ligne par dépôt : alimente directement les 6 cartes de la page
  « Centre de supervision ATG – 24h/24 ». Aucun DAX lourd nécessaire.
  Un dépôt inactif (ex. SNR) reste affiché en gris avec 0 notification.
#}

{% set tz = var('atg_timezone', 'Indian/Antananarivo') %}

SELECT
    d.depot_code,
    d.is_active,
    d.depot_status,
    (d.latest_report_time AT TIME ZONE '{{ tz }}')::timestamp AS last_report_time,

    -- nombre d'événements actifs
    COUNT(e.notification_id) FILTER (WHERE e.is_active) AS notification_count,
    -- nombre de types de problème distincts (0 à 5)
    COUNT(DISTINCT e.event_type) FILTER (WHERE e.is_active) AS issue_type_count,

    COALESCE(MAX(e.severity_rank) FILTER (WHERE e.is_active), 0) AS max_severity_rank,
    CASE
        WHEN NOT d.is_active THEN 'Gris'
        WHEN COALESCE(MAX(e.severity_rank) FILTER (WHERE e.is_active), 0) = 2 THEN 'Rouge'
        WHEN COALESCE(MAX(e.severity_rank) FILTER (WHERE e.is_active), 0) = 1 THEN 'Orange'
        ELSE 'Vert'
    END AS card_color,

    CURRENT_TIMESTAMP AT TIME ZONE '{{ tz }}' AS evaluated_at
FROM {{ ref('sup_depot_status') }} d
LEFT JOIN {{ ref('sup_notification_events') }} e
    ON e.depot_code = d.depot_code
GROUP BY
    d.depot_code,
    d.is_active,
    d.depot_status,
    d.latest_report_time