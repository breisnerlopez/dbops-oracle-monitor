DEFINE report_days = 1

DELETE FROM mon_daily_summary
WHERE summary_date = TRUNC(SYSDATE) - &report_days;

INSERT INTO mon_daily_summary (
  summary_date,
  inst_id,
  section,
  name,
  dimension,
  avg_value,
  p95_value,
  max_value,
  warn_count,
  crit_count,
  first_seen,
  last_seen,
  extra1,
  extra2
)
SELECT TRUNC(SYSDATE) - &report_days AS summary_date,
       inst_id,
       section,
       name,
       dimension,
       avg_value,
       p95_value,
       max_value,
       warn_count,
       crit_count,
       first_seen,
       last_seen,
       extra1,
       extra2
FROM (
  SELECT inst_id,
         'instance_status' AS section,
         instance_name AS name,
         host_name AS dimension,
         CAST(NULL AS NUMBER) AS avg_value,
         CAST(NULL AS NUMBER) AS p95_value,
         ROUND((SYSDATE - startup_time) * 24, 2) AS max_value,
         CAST(NULL AS NUMBER) AS warn_count,
         CAST(NULL AS NUMBER) AS crit_count,
         CAST(NULL AS TIMESTAMP) AS first_seen,
         CAST(NULL AS TIMESTAMP) AS last_seen,
         status AS extra1,
         TO_CHAR(startup_time, 'YYYY-MM-DD HH24:MI:SS') AS extra2
  FROM gv$instance

  UNION ALL
  SELECT inst_id,
         'kpi' AS section,
         metric AS name,
         dimension,
         avg_value,
         p95_value,
         max_value,
         CAST(NULL AS NUMBER) AS warn_count,
         CAST(NULL AS NUMBER) AS crit_count,
         CAST(NULL AS TIMESTAMP) AS first_seen,
         CAST(NULL AS TIMESTAMP) AS last_seen,
         CAST(NULL AS VARCHAR2(128)) AS extra1,
         CAST(NULL AS VARCHAR2(128)) AS extra2
  FROM (
    WITH window AS (
      SELECT SYSTIMESTAMP AS end_time,
             SYSTIMESTAMP - NUMTODSINTERVAL(&report_days, 'DAY') AS start_time
      FROM dual
    ),
    kpi_aas AS (
      SELECT inst_id,
             'AAS_per_CPU' AS metric,
             CAST(NULL AS VARCHAR2(64)) AS dimension,
             ROUND(AVG(value), 2) AS avg_value,
             ROUND(PERCENTILE_CONT(0.95) WITHIN GROUP (ORDER BY value), 2) AS p95_value,
             ROUND(MAX(value), 2) AS max_value
      FROM mon_point_snap p
      JOIN window w
        ON p.snap_time BETWEEN w.start_time AND w.end_time
      WHERE p.metric = 'AAS_per_CPU'
      GROUP BY inst_id
    ),
    kpi_cpu AS (
      SELECT inst_id,
             'Host_CPU_Pct' AS metric,
             CAST(NULL AS VARCHAR2(64)) AS dimension,
             ROUND(AVG(value), 2) AS avg_value,
             ROUND(PERCENTILE_CONT(0.95) WITHIN GROUP (ORDER BY value), 2) AS p95_value,
             ROUND(MAX(value), 2) AS max_value
      FROM mon_point_snap p
      JOIN window w
        ON p.snap_time BETWEEN w.start_time AND w.end_time
      WHERE p.metric = 'Host_CPU_Pct'
      GROUP BY inst_id
    ),
    event_delta AS (
      SELECT s.inst_id,
             s.event,
             s.snap_time,
             s.total_waits,
             s.time_waited_micro,
             LAG(s.total_waits) OVER (
               PARTITION BY s.inst_id, s.event
               ORDER BY s.snap_time
             ) AS prev_waits,
             LAG(s.time_waited_micro) OVER (
               PARTITION BY s.inst_id, s.event
               ORDER BY s.snap_time
             ) AS prev_time
      FROM mon_sys_event_snap s
      WHERE s.wait_class <> 'Idle'
    ),
    event_calc AS (
      SELECT inst_id,
             event,
             snap_time,
             (total_waits - prev_waits) AS delta_waits,
             (time_waited_micro - prev_time) / 1000 AS delta_time_ms,
             CASE
               WHEN (total_waits - prev_waits) > 0 THEN
                 (time_waited_micro - prev_time) / 1000 /
                 (total_waits - prev_waits)
             END AS avg_wait_ms
      FROM event_delta
      WHERE prev_waits IS NOT NULL
    ),
    kpi_lfs AS (
      SELECT inst_id,
             'Log_File_Sync_ms' AS metric,
             CAST(NULL AS VARCHAR2(64)) AS dimension,
             ROUND(AVG(avg_wait_ms), 2) AS avg_value,
             ROUND(PERCENTILE_CONT(0.95) WITHIN GROUP (ORDER BY avg_wait_ms), 2) AS p95_value,
             ROUND(MAX(avg_wait_ms), 2) AS max_value
      FROM event_calc e
      JOIN window w
        ON e.snap_time BETWEEN w.start_time AND w.end_time
      WHERE LOWER(e.event) = 'log file sync'
        AND e.delta_waits > 0
      GROUP BY inst_id
    ),
    kpi_tx AS (
      SELECT inst_id,
             'Row_Lock_Contention_ms' AS metric,
             CAST(NULL AS VARCHAR2(64)) AS dimension,
             ROUND(AVG(avg_wait_ms), 2) AS avg_value,
             ROUND(PERCENTILE_CONT(0.95) WITHIN GROUP (ORDER BY avg_wait_ms), 2) AS p95_value,
             ROUND(MAX(avg_wait_ms), 2) AS max_value
      FROM event_calc e
      JOIN window w
        ON e.snap_time BETWEEN w.start_time AND w.end_time
      WHERE LOWER(e.event) = 'enq: tx - row lock contention'
        AND e.delta_waits > 0
      GROUP BY inst_id
    ),
    sys_delta AS (
      SELECT s.inst_id,
             s.stat_name,
             s.snap_time,
             s.value,
             LAG(s.value) OVER (
               PARTITION BY s.inst_id, s.stat_name
               ORDER BY s.snap_time
             ) AS prev_value
      FROM mon_sysstat_snap s
    ),
    sys_interval AS (
      SELECT inst_id,
             snap_time,
             SUM(CASE WHEN stat_name = 'parse count (hard)'
                      THEN value - prev_value END) AS hard_parses,
             SUM(CASE WHEN stat_name = 'parse count (total)'
                      THEN value - prev_value END) AS total_parses
      FROM sys_delta
      WHERE prev_value IS NOT NULL
      GROUP BY inst_id, snap_time
    ),
    kpi_hp AS (
      SELECT inst_id,
             'Hard_Parse_Pct' AS metric,
             CAST(NULL AS VARCHAR2(64)) AS dimension,
             ROUND(AVG(100 * hard_parses / NULLIF(total_parses, 0)), 2) AS avg_value,
             ROUND(PERCENTILE_CONT(0.95) WITHIN GROUP (ORDER BY 100 * hard_parses / NULLIF(total_parses, 0)), 2)
               AS p95_value,
             ROUND(MAX(100 * hard_parses / NULLIF(total_parses, 0)), 2) AS max_value
      FROM sys_interval i
      JOIN window w
        ON i.snap_time BETWEEN w.start_time AND w.end_time
      WHERE i.total_parses >= 100
      GROUP BY inst_id
    ),
    kpi_block AS (
      SELECT inst_id,
             'Blocking_Sessions' AS metric,
             CAST(NULL AS VARCHAR2(64)) AS dimension,
             CAST(NULL AS NUMBER) AS avg_value,
             CAST(NULL AS NUMBER) AS p95_value,
             ROUND(MAX(value), 2) AS max_value
      FROM mon_point_snap p
      JOIN window w
        ON p.snap_time BETWEEN w.start_time AND w.end_time
      WHERE p.metric = 'Blocking_Sessions'
      GROUP BY inst_id
    ),
    kpi_temp AS (
      SELECT inst_id,
             'TEMP_Usage_Pct' AS metric,
             dim1 AS dimension,
             CAST(NULL AS NUMBER) AS avg_value,
             CAST(NULL AS NUMBER) AS p95_value,
             ROUND(MAX(value), 2) AS max_value
      FROM mon_point_snap p
      JOIN window w
        ON p.snap_time BETWEEN w.start_time AND w.end_time
      WHERE p.metric = 'TEMP_Usage_Pct'
      GROUP BY inst_id, dim1
    ),
    kpi_res AS (
      SELECT inst_id,
             'Resource_Usage_Pct' AS metric,
             dim1 AS dimension,
             CAST(NULL AS NUMBER) AS avg_value,
             CAST(NULL AS NUMBER) AS p95_value,
             ROUND(MAX(value), 2) AS max_value
      FROM mon_point_snap p
      JOIN window w
        ON p.snap_time BETWEEN w.start_time AND w.end_time
      WHERE p.metric = 'Resource_Usage_Pct'
      GROUP BY inst_id, dim1
    )
    SELECT * FROM kpi_aas
    UNION ALL SELECT * FROM kpi_cpu
    UNION ALL SELECT * FROM kpi_lfs
    UNION ALL SELECT * FROM kpi_tx
    UNION ALL SELECT * FROM kpi_hp
    UNION ALL SELECT * FROM kpi_block
    UNION ALL SELECT * FROM kpi_temp
    UNION ALL SELECT * FROM kpi_res
  )

  UNION ALL
  SELECT inst_id,
         'incidents' AS section,
         problem_type AS name,
         dimension,
         CAST(NULL AS NUMBER) AS avg_value,
         CAST(NULL AS NUMBER) AS p95_value,
         CAST(NULL AS NUMBER) AS max_value,
         warn_count,
         crit_count,
         first_seen,
         last_seen,
         CAST(NULL AS VARCHAR2(128)) AS extra1,
         CAST(NULL AS VARCHAR2(128)) AS extra2
  FROM (
    WITH window AS (
      SELECT SYSTIMESTAMP AS end_time,
             SYSTIMESTAMP - NUMTODSINTERVAL(&report_days, 'DAY') AS start_time
      FROM dual
    ),
    params AS (
      SELECT
        1.1 AS aas_warn,
        1.5 AS aas_crit,
        10 AS lfs_warn_ms,
        20 AS lfs_crit_ms,
        50 AS tx_warn_ms,
        200 AS tx_crit_ms,
        50 AS tx_min_waits,
        10 AS hp_warn_pct,
        20 AS hp_crit_pct,
        100 AS hp_min_parses,
        80 AS temp_warn_pct,
        90 AS temp_crit_pct,
        80 AS res_warn_pct,
        90 AS res_crit_pct,
        1 AS block_warn_cnt,
        5 AS block_crit_cnt
      FROM dual
    ),
    point_in_window AS (
      SELECT p.*
      FROM mon_point_snap p
      JOIN window w
        ON p.snap_time BETWEEN w.start_time AND w.end_time
    ),
    event_delta AS (
      SELECT s.inst_id,
             s.event,
             s.snap_time,
             s.total_waits,
             s.time_waited_micro,
             LAG(s.total_waits) OVER (
               PARTITION BY s.inst_id, s.event
               ORDER BY s.snap_time
             ) AS prev_waits,
             LAG(s.time_waited_micro) OVER (
               PARTITION BY s.inst_id, s.event
               ORDER BY s.snap_time
             ) AS prev_time
      FROM mon_sys_event_snap s
      WHERE s.wait_class <> 'Idle'
    ),
    event_calc AS (
      SELECT inst_id,
             event,
             snap_time,
             (total_waits - prev_waits) AS delta_waits,
             CASE
               WHEN (total_waits - prev_waits) > 0 THEN
                 (time_waited_micro - prev_time) / 1000 /
                 (total_waits - prev_waits)
             END AS avg_wait_ms
      FROM event_delta
      WHERE prev_waits IS NOT NULL
    ),
    sys_delta AS (
      SELECT s.inst_id,
             s.stat_name,
             s.snap_time,
             s.value,
             LAG(s.value) OVER (
               PARTITION BY s.inst_id, s.stat_name
               ORDER BY s.snap_time
             ) AS prev_value
      FROM mon_sysstat_snap s
    ),
    sys_interval AS (
      SELECT inst_id,
             snap_time,
             SUM(CASE WHEN stat_name = 'parse count (hard)'
                      THEN value - prev_value END) AS hard_parses,
             SUM(CASE WHEN stat_name = 'parse count (total)'
                      THEN value - prev_value END) AS total_parses
      FROM sys_delta
      WHERE prev_value IS NOT NULL
      GROUP BY inst_id, snap_time
    ),
    samples AS (
      SELECT inst_id,
             CAST(NULL AS VARCHAR2(64)) AS dimension,
             'AAS_per_CPU' AS problem_type,
             snap_time,
             CASE
               WHEN value >= p.aas_crit THEN 'CRITICAL'
               WHEN value >= p.aas_warn THEN 'WARNING'
             END AS severity
      FROM point_in_window i
      CROSS JOIN params p
      WHERE i.metric = 'AAS_per_CPU'

      UNION ALL
      SELECT inst_id,
             CAST(NULL AS VARCHAR2(64)) AS dimension,
             'Log_File_Sync_ms' AS problem_type,
             e.snap_time,
             CASE
               WHEN e.avg_wait_ms >= p.lfs_crit_ms THEN 'CRITICAL'
               WHEN e.avg_wait_ms >= p.lfs_warn_ms THEN 'WARNING'
             END AS severity
      FROM event_calc e
      JOIN window w
        ON e.snap_time BETWEEN w.start_time AND w.end_time
      CROSS JOIN params p
      WHERE LOWER(e.event) = 'log file sync'
        AND e.delta_waits > 0

      UNION ALL
      SELECT inst_id,
             CAST(NULL AS VARCHAR2(64)) AS dimension,
             'Row_Lock_Contention_ms' AS problem_type,
             e.snap_time,
             CASE
               WHEN e.avg_wait_ms >= p.tx_crit_ms AND e.delta_waits >= p.tx_min_waits THEN 'CRITICAL'
               WHEN e.avg_wait_ms >= p.tx_warn_ms AND e.delta_waits >= p.tx_min_waits THEN 'WARNING'
             END AS severity
      FROM event_calc e
      JOIN window w
        ON e.snap_time BETWEEN w.start_time AND w.end_time
      CROSS JOIN params p
      WHERE LOWER(e.event) = 'enq: tx - row lock contention'

      UNION ALL
      SELECT inst_id,
             CAST(NULL AS VARCHAR2(64)) AS dimension,
             'Hard_Parse_Pct' AS problem_type,
             i.snap_time,
             CASE
               WHEN i.total_parses >= p.hp_min_parses AND
                    (100 * i.hard_parses / NULLIF(i.total_parses, 0)) >= p.hp_crit_pct THEN 'CRITICAL'
               WHEN i.total_parses >= p.hp_min_parses AND
                    (100 * i.hard_parses / NULLIF(i.total_parses, 0)) >= p.hp_warn_pct THEN 'WARNING'
             END AS severity
      FROM sys_interval i
      JOIN window w
        ON i.snap_time BETWEEN w.start_time AND w.end_time
      CROSS JOIN params p

      UNION ALL
      SELECT inst_id,
             dim1 AS dimension,
             'TEMP_Usage_Pct' AS problem_type,
             snap_time,
             CASE
               WHEN value >= p.temp_crit_pct THEN 'CRITICAL'
               WHEN value >= p.temp_warn_pct THEN 'WARNING'
             END AS severity
      FROM point_in_window i
      CROSS JOIN params p
      WHERE i.metric = 'TEMP_Usage_Pct'

      UNION ALL
      SELECT inst_id,
             dim1 AS dimension,
             'Resource_Usage_Pct' AS problem_type,
             snap_time,
             CASE
               WHEN value >= p.res_crit_pct THEN 'CRITICAL'
               WHEN value >= p.res_warn_pct THEN 'WARNING'
             END AS severity
      FROM point_in_window i
      CROSS JOIN params p
      WHERE i.metric = 'Resource_Usage_Pct'

      UNION ALL
      SELECT inst_id,
             CAST(NULL AS VARCHAR2(64)) AS dimension,
             'Blocking_Sessions' AS problem_type,
             snap_time,
             CASE
               WHEN value >= p.block_crit_cnt THEN 'CRITICAL'
               WHEN value >= p.block_warn_cnt THEN 'WARNING'
             END AS severity
      FROM point_in_window i
      CROSS JOIN params p
      WHERE i.metric = 'Blocking_Sessions'
    )
    SELECT inst_id,
           problem_type,
           dimension,
           SUM(CASE WHEN severity = 'WARNING' THEN 1 ELSE 0 END) AS warn_count,
           SUM(CASE WHEN severity = 'CRITICAL' THEN 1 ELSE 0 END) AS crit_count,
           MIN(CASE WHEN severity IS NOT NULL THEN snap_time END) AS first_seen,
           MAX(CASE WHEN severity IS NOT NULL THEN snap_time END) AS last_seen
    FROM samples
    WHERE severity IS NOT NULL
    GROUP BY inst_id, problem_type, dimension
  )

  UNION ALL
  SELECT inst_id,
         'top_waits' AS section,
         event AS name,
         CAST(NULL AS VARCHAR2(64)) AS dimension,
         CAST(NULL AS NUMBER) AS avg_value,
         CAST(NULL AS NUMBER) AS p95_value,
         total_time_ms AS max_value,
         CAST(NULL AS NUMBER) AS warn_count,
         CAST(NULL AS NUMBER) AS crit_count,
         CAST(NULL AS TIMESTAMP) AS first_seen,
         CAST(NULL AS TIMESTAMP) AS last_seen,
         CAST(NULL AS VARCHAR2(128)) AS extra1,
         CAST(NULL AS VARCHAR2(128)) AS extra2
  FROM (
    WITH window AS (
      SELECT SYSTIMESTAMP AS end_time,
             SYSTIMESTAMP - NUMTODSINTERVAL(&report_days, 'DAY') AS start_time
      FROM dual
    ),
    event_delta AS (
      SELECT s.inst_id,
             s.event,
             s.snap_time,
             s.total_waits,
             s.time_waited_micro,
             LAG(s.total_waits) OVER (
               PARTITION BY s.inst_id, s.event
               ORDER BY s.snap_time
             ) AS prev_waits,
             LAG(s.time_waited_micro) OVER (
               PARTITION BY s.inst_id, s.event
               ORDER BY s.snap_time
             ) AS prev_time
      FROM mon_sys_event_snap s
      WHERE s.wait_class <> 'Idle'
    ),
    event_calc AS (
      SELECT inst_id,
             event,
             snap_time,
             (total_waits - prev_waits) AS delta_waits,
             (time_waited_micro - prev_time) / 1000 AS delta_time_ms
      FROM event_delta
      WHERE prev_waits IS NOT NULL
    ),
    event_window AS (
      SELECT e.*
      FROM event_calc e
      JOIN window w
        ON e.snap_time BETWEEN w.start_time AND w.end_time
      WHERE e.delta_waits > 0
    ),
    event_agg AS (
      SELECT inst_id,
             event,
             SUM(delta_time_ms) AS total_time_ms
      FROM event_window
      GROUP BY inst_id, event
    ),
    ranked AS (
      SELECT inst_id,
             event,
             total_time_ms,
             ROW_NUMBER() OVER (PARTITION BY inst_id ORDER BY total_time_ms DESC) AS rn
      FROM event_agg
    )
    SELECT inst_id, event, total_time_ms
    FROM ranked
    WHERE rn <= 5
  )
);

COMMIT;
