WITH duplicate_events AS (
    SELECT event_id
    FROM {{ ref('sup_operational_monitoring') }}
    GROUP BY event_id
    HAVING event_id IS NULL OR COUNT(*) > 1
),

invalid_records AS (
    SELECT event_id
    FROM {{ ref('sup_operational_monitoring') }}
    WHERE depot_code IS NULL
       OR record_type NOT IN (
            'État du dépôt',
            'État du bac',
            'Interruption de collecte',
            'Baisse de stock nocturne'
       )
       OR severity NOT IN (
            'Information',
            'À examiner',
            'À examiner — seuil non défini',
            'À investiguer — seuil dépassé'
       )
       OR anomaly_code = 'TANK_UNAVAILABLE'
),

invalid_night_events AS (
    SELECT event_id
    FROM {{ ref('sup_operational_monitoring') }}
    WHERE record_type = 'Baisse de stock nocturne'
      AND (
          variation_m3 >= 0
          OR volume_initial_m3 IS NULL
          OR volume_final_m3 IS NULL
          OR event_start IS NULL
          OR event_end IS NULL
          OR NOT (
              event_start::time >= TIME '22:00'
              OR event_start::time <= TIME '05:10'
          )
          OR NOT (
              event_end::time >= TIME '22:00'
              OR event_end::time <= TIME '05:10'
          )
          OR night_date <> CASE
              WHEN event_start::time <= TIME '05:10'
                  THEN event_start::date - 1
              ELSE event_start::date
          END
          OR (
              anomaly_key = 'SUSPICIOUS_NIGHT_DROP'
              AND severity <> 'À investiguer — seuil dépassé'
          )
          OR (
              anomaly_key = 'NIGHT_DROP_THRESHOLD_UNCONFIGURED'
              AND severity <> 'À examiner — seuil non défini'
          )
      )
)

SELECT 'duplicate_or_null_event_id' AS test_failure, event_id
FROM duplicate_events

UNION ALL

SELECT 'invalid_monitoring_record' AS test_failure, event_id
FROM invalid_records

UNION ALL

SELECT 'invalid_night_drop_record' AS test_failure, event_id
FROM invalid_night_events
