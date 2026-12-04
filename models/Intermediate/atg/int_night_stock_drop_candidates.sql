{% set threshold_rules = var('night_drop_thresholds', []) %}
{% if threshold_rules is not sequence or threshold_rules is string %}
    {{ exceptions.raise_compiler_error('night_drop_thresholds doit contenir une liste de règles avec dépôt et produit.') }}
{% endif %}
{% set configured_keys = [] %}
{% for rule in threshold_rules %}
    {% if rule is not mapping %}
        {{ exceptions.raise_compiler_error('Chaque entrée de night_drop_thresholds doit être une règle de seuil.') }}
    {% endif %}
    {% set depot_code = rule.get('depot_code') %}
    {% set product = rule.get('product') %}
    {% set minimum_volume = rule.get('minimum_drop_m3') %}
    {% set minimum_percent = rule.get('minimum_drop_percent') %}
    {% if not depot_code or not product %}
        {{ exceptions.raise_compiler_error('Chaque seuil de baisse nocturne doit préciser le dépôt et le produit.') }}
    {% endif %}
    {% if minimum_volume is none and minimum_percent is none %}
        {{ exceptions.raise_compiler_error('Chaque seuil de baisse nocturne doit définir un minimum en m³ ou en pourcentage.') }}
    {% endif %}
    {% if minimum_volume is not none and (minimum_volume | float) <= 0 %}
        {{ exceptions.raise_compiler_error('Le seuil minimum en m³ doit être supérieur à zéro.') }}
    {% endif %}
    {% if minimum_percent is not none and (minimum_percent | float) <= 0 %}
        {{ exceptions.raise_compiler_error('Le seuil minimum en pourcentage doit être supérieur à zéro.') }}
    {% endif %}
    {% set threshold_key = (depot_code | lower) ~ '|' ~ (product | lower) %}
    {% if threshold_key in configured_keys %}
        {{ exceptions.raise_compiler_error('Une règle de seuil est déjà définie pour ce dépôt et ce produit.') }}
    {% endif %}
    {% do configured_keys.append(threshold_key) %}
{% endfor %}

WITH thresholds AS (
    {% if threshold_rules %}
        {% for rule in threshold_rules %}
            SELECT
                '{{ rule.get("depot_code") | string | replace("'", "''") }}'::text AS depot_code,
                '{{ rule.get("product") | string | replace("'", "''") }}'::text AS product,
                {% if rule.get('minimum_drop_m3') is not none %}
                    {{ rule.get('minimum_drop_m3') }}::numeric
                {% else %}
                    NULL::numeric
                {% endif %} AS minimum_drop_m3,
                {% if rule.get('minimum_drop_percent') is not none %}
                    {{ rule.get('minimum_drop_percent') }}::numeric
                {% else %}
                    NULL::numeric
                {% endif %} AS minimum_drop_percent
            {% if not loop.last %} UNION ALL {% endif %}
        {% endfor %}
    {% else %}
        SELECT
            NULL::text AS depot_code,
            NULL::text AS product,
            NULL::numeric AS minimum_drop_m3,
            NULL::numeric AS minimum_drop_percent
        WHERE FALSE
    {% endif %}
),

night_drops AS (
    SELECT
        v.*,
        t.minimum_drop_m3,
        t.minimum_drop_percent
    FROM {{ ref('int_tank_stock_variations') }} v
    LEFT JOIN thresholds t
        ON LOWER(TRIM(t.depot_code)) = LOWER(TRIM(v.depot_code))
        AND LOWER(TRIM(t.product)) = LOWER(TRIM(v.product))
    WHERE v.variation_m3 < 0
      -- Exclure les deltas calculés sur des trous de transmission (ex: écart > 3 heures)
      AND (v.report_time - v.previous_report_time) <= INTERVAL '3 hours'
      AND (
          (t.depot_code IS NULL)
          OR (
              t.minimum_drop_m3 IS NOT NULL
              AND ABS(v.variation_m3) >= t.minimum_drop_m3
          )
          OR (
              t.minimum_drop_percent IS NOT NULL
              AND v.variation_percent IS NOT NULL
              AND ABS(v.variation_percent) >= t.minimum_drop_percent
          )
      )
)

SELECT
    measurement_id,
    previous_measurement_id,
    source_file,
    depot_code,
    physical_tank_id,
    tank_id_raw,
    product,
    night_date,
    previous_report_time AS start_time,
    report_time AS end_time,
    previous_local_report_time AS local_start_time,
    local_report_time AS local_end_time,
    volume_initial_m3,
    volume_final_m3,
    variation_m3,
    variation_percent,
    source_nsv_diff,
    CASE
        WHEN source_nsv_diff < 0 THEN 'Sortie signalée par la source'
        WHEN source_nsv_diff > 0 THEN 'Entrée signalée par la source'
        WHEN source_nsv_diff = 0 THEN 'Aucun mouvement signalé'
        ELSE 'Mouvement non renseigné par la source'
    END AS reported_flow_status,
    minimum_drop_m3,
    minimum_drop_percent,
    CASE
        WHEN minimum_drop_m3 IS NULL AND minimum_drop_percent IS NULL
            THEN 'NIGHT_DROP_THRESHOLD_UNCONFIGURED'
        ELSE 'SUSPICIOUS_NIGHT_DROP'
    END AS anomaly_code,
    CASE
        WHEN minimum_drop_m3 IS NULL AND minimum_drop_percent IS NULL
            THEN 'À examiner — seuil non défini'
        ELSE 'À investiguer — seuil dépassé'
    END AS severity,
    CASE
        WHEN minimum_drop_m3 IS NULL AND minimum_drop_percent IS NULL
            THEN 'Baisse nocturne à examiner'
        ELSE 'Baisse nocturne suspecte'
    END AS anomaly_label,
    CASE
        WHEN minimum_drop_m3 IS NULL AND minimum_drop_percent IS NULL
            THEN 'Une baisse de stock a été observée pendant la plage nocturne (22 h–5 h). Aucun seuil validé n’est défini pour ce dépôt et ce produit; une vérification est nécessaire.'
        ELSE CONCAT(
            'Le seuil défini pour une baisse nocturne est dépassé. Mouvement indiqué par la source : ',
            CASE
                WHEN source_nsv_diff < 0 THEN 'sortie signalée'
                WHEN source_nsv_diff > 0 THEN 'entrée signalée'
                WHEN source_nsv_diff = 0 THEN 'aucun mouvement signalé'
                ELSE 'mouvement non renseigné'
            END,
            '. Cette alerte nécessite une analyse et ne constitue pas une preuve de perte.'
        )
    END AS explanation
FROM night_drops
