WITH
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
    5 AS block_crit_cnt,
    3 AS persist_intervals,
    5 AS interval_minutes
  FROM dual
),
point_ranked AS (
  SELECT p.*,
         ROW_NUMBER() OVER (
           PARTITION BY inst_id, con_id, metric, dim1
           ORDER BY snap_time DESC
         ) AS rn
  FROM mon_point_snap p
),
point_latest AS (
  SELECT *
  FROM point_ranked
  WHERE rn = 1
),
point_last_n AS (
  SELECT p.*
  FROM point_ranked p
  JOIN params x
    ON p.rn <= x.persist_intervals
),
event_delta AS (
  SELECT s.inst_id,
         s.con_id,
         s.event,
         s.wait_class,
         s.total_waits,
         s.time_waited_micro,
         s.snap_time,
         LAG(s.total_waits) OVER (
           PARTITION BY s.inst_id, s.con_id, s.event
           ORDER BY s.snap_time
         ) AS prev_waits,
         LAG(s.time_waited_micro) OVER (
           PARTITION BY s.inst_id, s.con_id, s.event
           ORDER BY s.snap_time
         ) AS prev_time
  FROM mon_sys_event_snap s
),
event_calc AS (
  SELECT inst_id,
         con_id,
         event,
         wait_class,
         snap_time,
         (total_waits - prev_waits) AS delta_waits,
         (time_waited_micro - prev_time) / 1000 AS delta_time_ms,
         CASE
           WHEN (total_waits - prev_waits) > 0 THEN
             ROUND((time_waited_micro - prev_time) / 1000 /
                   (total_waits - prev_waits), 2)
         END AS avg_wait_ms,
         ROW_NUMBER() OVER (
           PARTITION BY inst_id, con_id, event
           ORDER BY snap_time DESC
         ) AS rn
  FROM event_delta
  WHERE prev_waits IS NOT NULL
),
event_latest AS (
  SELECT *
  FROM event_calc
  WHERE rn = 1
),
event_last_n AS (
  SELECT e.*
  FROM event_calc e
  JOIN params x
    ON e.rn <= x.persist_intervals
),
sys_delta AS (
  SELECT s.inst_id,
         s.con_id,
         s.stat_name,
         s.value,
         s.snap_time,
         LAG(s.value) OVER (
           PARTITION BY s.inst_id, s.con_id, s.stat_name
           ORDER BY s.snap_time
         ) AS prev_value
  FROM mon_sysstat_snap s
),
sys_interval AS (
  SELECT inst_id,
         con_id,
         snap_time,
         SUM(CASE WHEN stat_name = 'parse count (hard)'
                  THEN value - prev_value END) AS hard_parses,
         SUM(CASE WHEN stat_name = 'parse count (total)'
                  THEN value - prev_value END) AS total_parses
  FROM sys_delta
  WHERE prev_value IS NOT NULL
  GROUP BY inst_id, con_id, snap_time
),
sys_ranked AS (
  SELECT s.*,
         ROW_NUMBER() OVER (
           PARTITION BY inst_id, con_id
           ORDER BY snap_time DESC
         ) AS rn
  FROM sys_interval s
),
sys_latest AS (
  SELECT *
  FROM sys_ranked
  WHERE rn = 1
),
sys_last_n AS (
  SELECT s.*
  FROM sys_ranked s
  JOIN params x
    ON s.rn <= x.persist_intervals
),
aas_latest AS (
  SELECT inst_id,
         con_id,
         value AS aas_per_cpu
  FROM point_latest
  WHERE metric = 'AAS_per_CPU'
),
aas_persist AS (
  SELECT inst_id,
         con_id,
         SUM(CASE WHEN value >= p.aas_warn THEN 1 ELSE 0 END) AS warn_intervals,
         SUM(CASE WHEN value >= p.aas_crit THEN 1 ELSE 0 END) AS crit_intervals,
         COUNT(*) AS observed_intervals
  FROM point_last_n
  CROSS JOIN params p
  WHERE metric = 'AAS_per_CPU'
  GROUP BY inst_id, con_id
),
aas_alert AS (
  SELECT a.inst_id,
         a.con_id,
         CASE
           WHEN a.aas_per_cpu >= p.aas_crit THEN 'CRITICAL'
           WHEN a.aas_per_cpu >= p.aas_warn THEN 'WARNING'
         END AS severity,
         'AAS_per_CPU' AS problem_type,
         CAST(NULL AS VARCHAR2(64)) AS dimension,
         a.aas_per_cpu AS value,
         CASE
           WHEN a.aas_per_cpu >= p.aas_crit THEN p.aas_crit
           ELSE p.aas_warn
         END AS threshold,
         ap.warn_intervals,
         ap.crit_intervals,
         ap.observed_intervals,
         p.interval_minutes AS interval_minutes,
         'aas_per_cpu ' || TO_CHAR(a.aas_per_cpu) AS detail
  FROM aas_latest a
  JOIN aas_persist ap
    ON ap.inst_id = a.inst_id
   AND NVL(ap.con_id, -1) = NVL(a.con_id, -1)
  CROSS JOIN params p
),
lfs_latest AS (
  SELECT inst_id,
         con_id,
         delta_waits,
         avg_wait_ms
  FROM event_latest
  WHERE LOWER(event) = 'log file sync'
),
lfs_persist AS (
  SELECT inst_id,
         con_id,
         SUM(CASE WHEN avg_wait_ms >= p.lfs_warn_ms AND delta_waits > 0 THEN 1 ELSE 0 END)
           AS warn_intervals,
         SUM(CASE WHEN avg_wait_ms >= p.lfs_crit_ms AND delta_waits > 0 THEN 1 ELSE 0 END)
           AS crit_intervals,
         COUNT(*) AS observed_intervals
  FROM event_last_n
  CROSS JOIN params p
  WHERE LOWER(event) = 'log file sync'
  GROUP BY inst_id, con_id
),
lfs_alert AS (
  SELECT l.inst_id,
         l.con_id,
         CASE
           WHEN l.avg_wait_ms >= p.lfs_crit_ms THEN 'CRITICAL'
           WHEN l.avg_wait_ms >= p.lfs_warn_ms THEN 'WARNING'
         END AS severity,
         'Log_File_Sync_ms' AS problem_type,
         CAST(NULL AS VARCHAR2(64)) AS dimension,
         l.avg_wait_ms AS value,
         CASE
           WHEN l.avg_wait_ms >= p.lfs_crit_ms THEN p.lfs_crit_ms
           ELSE p.lfs_warn_ms
         END AS threshold,
         lp.warn_intervals,
         lp.crit_intervals,
         lp.observed_intervals,
         p.interval_minutes AS interval_minutes,
         'waits ' || TO_CHAR(l.delta_waits) || ', avg_ms ' || TO_CHAR(l.avg_wait_ms) AS detail
  FROM lfs_latest l
  JOIN lfs_persist lp
    ON lp.inst_id = l.inst_id
   AND NVL(lp.con_id, -1) = NVL(l.con_id, -1)
  CROSS JOIN params p
  WHERE l.delta_waits > 0
),
tx_latest AS (
  SELECT inst_id,
         con_id,
         delta_waits,
         avg_wait_ms
  FROM event_latest
  WHERE LOWER(event) = 'enq: tx - row lock contention'
),
tx_persist AS (
  SELECT inst_id,
         con_id,
         SUM(CASE
               WHEN avg_wait_ms >= p.tx_warn_ms AND delta_waits >= p.tx_min_waits THEN 1
               ELSE 0
             END) AS warn_intervals,
         SUM(CASE
               WHEN avg_wait_ms >= p.tx_crit_ms AND delta_waits >= p.tx_min_waits THEN 1
               ELSE 0
             END) AS crit_intervals,
         COUNT(*) AS observed_intervals
  FROM event_last_n
  CROSS JOIN params p
  WHERE LOWER(event) = 'enq: tx - row lock contention'
  GROUP BY inst_id, con_id
),
tx_alert AS (
  SELECT t.inst_id,
         t.con_id,
         CASE
           WHEN t.avg_wait_ms >= p.tx_crit_ms AND t.delta_waits >= p.tx_min_waits THEN 'CRITICAL'
           WHEN t.avg_wait_ms >= p.tx_warn_ms AND t.delta_waits >= p.tx_min_waits THEN 'WARNING'
         END AS severity,
         'Row_Lock_Contention_ms' AS problem_type,
         CAST(NULL AS VARCHAR2(64)) AS dimension,
         t.avg_wait_ms AS value,
         CASE
           WHEN t.avg_wait_ms >= p.tx_crit_ms THEN p.tx_crit_ms
           ELSE p.tx_warn_ms
         END AS threshold,
         tp.warn_intervals,
         tp.crit_intervals,
         tp.observed_intervals,
         p.interval_minutes AS interval_minutes,
         'waits ' || TO_CHAR(t.delta_waits) || ', avg_ms ' || TO_CHAR(t.avg_wait_ms) AS detail
  FROM tx_latest t
  JOIN tx_persist tp
    ON tp.inst_id = t.inst_id
   AND NVL(tp.con_id, -1) = NVL(t.con_id, -1)
  CROSS JOIN params p
),
hard_latest AS (
  SELECT inst_id,
         con_id,
         hard_parses,
         total_parses,
         CASE
           WHEN total_parses > 0 THEN ROUND(100 * hard_parses / total_parses, 2)
         END AS hard_parse_pct
  FROM sys_latest
),
hard_persist AS (
  SELECT inst_id,
         con_id,
         SUM(CASE
               WHEN total_parses >= p.hp_min_parses AND
                    (100 * hard_parses / NULLIF(total_parses, 0)) >= p.hp_warn_pct THEN 1
               ELSE 0
             END) AS warn_intervals,
         SUM(CASE
               WHEN total_parses >= p.hp_min_parses AND
                    (100 * hard_parses / NULLIF(total_parses, 0)) >= p.hp_crit_pct THEN 1
               ELSE 0
             END) AS crit_intervals,
         COUNT(*) AS observed_intervals
  FROM sys_last_n
  CROSS JOIN params p
  GROUP BY inst_id, con_id
),
hard_alert AS (
  SELECT h.inst_id,
         h.con_id,
         CASE
           WHEN h.total_parses >= p.hp_min_parses AND h.hard_parse_pct >= p.hp_crit_pct THEN 'CRITICAL'
           WHEN h.total_parses >= p.hp_min_parses AND h.hard_parse_pct >= p.hp_warn_pct THEN 'WARNING'
         END AS severity,
         'Hard_Parse_Pct' AS problem_type,
         CAST(NULL AS VARCHAR2(64)) AS dimension,
         h.hard_parse_pct AS value,
         CASE
           WHEN h.hard_parse_pct >= p.hp_crit_pct THEN p.hp_crit_pct
           ELSE p.hp_warn_pct
         END AS threshold,
         hp.warn_intervals,
         hp.crit_intervals,
         hp.observed_intervals,
         p.interval_minutes AS interval_minutes,
         'hard ' || TO_CHAR(h.hard_parses) || ', total ' || TO_CHAR(h.total_parses) AS detail
  FROM hard_latest h
  JOIN hard_persist hp
    ON hp.inst_id = h.inst_id
   AND NVL(hp.con_id, -1) = NVL(h.con_id, -1)
  CROSS JOIN params p
  WHERE h.total_parses > 0
),
temp_latest AS (
  SELECT inst_id,
         con_id,
         dim1,
         value AS pct_used
  FROM point_latest
  WHERE metric = 'TEMP_Usage_Pct'
),
temp_persist AS (
  SELECT inst_id,
         con_id,
         dim1,
         SUM(CASE WHEN value >= p.temp_warn_pct THEN 1 ELSE 0 END) AS warn_intervals,
         SUM(CASE WHEN value >= p.temp_crit_pct THEN 1 ELSE 0 END) AS crit_intervals,
         COUNT(*) AS observed_intervals
  FROM point_last_n
  CROSS JOIN params p
  WHERE metric = 'TEMP_Usage_Pct'
  GROUP BY inst_id, con_id, dim1
),
temp_alert AS (
  SELECT t.inst_id,
         t.con_id,
         CASE
           WHEN t.pct_used >= p.temp_crit_pct THEN 'CRITICAL'
           WHEN t.pct_used >= p.temp_warn_pct THEN 'WARNING'
         END AS severity,
         'TEMP_Usage_Pct' AS problem_type,
         t.dim1 AS dimension,
         t.pct_used AS value,
         CASE
           WHEN t.pct_used >= p.temp_crit_pct THEN p.temp_crit_pct
           ELSE p.temp_warn_pct
         END AS threshold,
         tp.warn_intervals,
         tp.crit_intervals,
         tp.observed_intervals,
         p.interval_minutes AS interval_minutes,
         'tablespace ' || t.dim1 AS detail
  FROM temp_latest t
  JOIN temp_persist tp
    ON tp.inst_id = t.inst_id
   AND NVL(tp.con_id, -1) = NVL(t.con_id, -1)
   AND NVL(tp.dim1, '-') = NVL(t.dim1, '-')
  CROSS JOIN params p
),
res_latest AS (
  SELECT inst_id,
         con_id,
         dim1,
         value AS pct_used
  FROM point_latest
  WHERE metric = 'Resource_Usage_Pct'
),
res_persist AS (
  SELECT inst_id,
         con_id,
         dim1,
         SUM(CASE WHEN value >= p.res_warn_pct THEN 1 ELSE 0 END) AS warn_intervals,
         SUM(CASE WHEN value >= p.res_crit_pct THEN 1 ELSE 0 END) AS crit_intervals,
         COUNT(*) AS observed_intervals
  FROM point_last_n
  CROSS JOIN params p
  WHERE metric = 'Resource_Usage_Pct'
  GROUP BY inst_id, con_id, dim1
),
res_alert AS (
  SELECT r.inst_id,
         r.con_id,
         CASE
           WHEN r.pct_used >= p.res_crit_pct THEN 'CRITICAL'
           WHEN r.pct_used >= p.res_warn_pct THEN 'WARNING'
         END AS severity,
         'Resource_Usage_Pct' AS problem_type,
         r.dim1 AS dimension,
         r.pct_used AS value,
         CASE
           WHEN r.pct_used >= p.res_crit_pct THEN p.res_crit_pct
           ELSE p.res_warn_pct
         END AS threshold,
         rp.warn_intervals,
         rp.crit_intervals,
         rp.observed_intervals,
         p.interval_minutes AS interval_minutes,
         'resource ' || r.dim1 AS detail
  FROM res_latest r
  JOIN res_persist rp
    ON rp.inst_id = r.inst_id
   AND NVL(rp.con_id, -1) = NVL(r.con_id, -1)
   AND NVL(rp.dim1, '-') = NVL(r.dim1, '-')
  CROSS JOIN params p
),
block_latest AS (
  SELECT inst_id,
         con_id,
         value AS block_cnt
  FROM point_latest
  WHERE metric = 'Blocking_Sessions'
),
block_persist AS (
  SELECT inst_id,
         con_id,
         SUM(CASE WHEN value >= p.block_warn_cnt THEN 1 ELSE 0 END) AS warn_intervals,
         SUM(CASE WHEN value >= p.block_crit_cnt THEN 1 ELSE 0 END) AS crit_intervals,
         COUNT(*) AS observed_intervals
  FROM point_last_n
  CROSS JOIN params p
  WHERE metric = 'Blocking_Sessions'
  GROUP BY inst_id, con_id
),
block_alert AS (
  SELECT b.inst_id,
         b.con_id,
         CASE
           WHEN b.block_cnt >= p.block_crit_cnt THEN 'CRITICAL'
           WHEN b.block_cnt >= p.block_warn_cnt THEN 'WARNING'
         END AS severity,
         'Blocking_Sessions' AS problem_type,
         CAST(NULL AS VARCHAR2(64)) AS dimension,
         b.block_cnt AS value,
         CASE
           WHEN b.block_cnt >= p.block_crit_cnt THEN p.block_crit_cnt
           ELSE p.block_warn_cnt
         END AS threshold,
         bp.warn_intervals,
         bp.crit_intervals,
         bp.observed_intervals,
         p.interval_minutes AS interval_minutes,
         'count ' || TO_CHAR(b.block_cnt) AS detail
  FROM block_latest b
  JOIN block_persist bp
    ON bp.inst_id = b.inst_id
   AND NVL(bp.con_id, -1) = NVL(b.con_id, -1)
  CROSS JOIN params p
)
SELECT SYSTIMESTAMP AS alert_time,
       inst_id,
       con_id,
       problem_type,
       dimension,
       severity,
       value,
       threshold,
       warn_intervals,
       crit_intervals,
       observed_intervals,
       interval_minutes,
       detail,
       nodes_with_issue,
       CASE WHEN nodes_with_issue >= 2 THEN 1 ELSE 0 END AS multi_node
FROM (
  SELECT a.*,
         COUNT(DISTINCT inst_id) OVER (
           PARTITION BY problem_type, NVL(dimension, '-'), severity
         ) AS nodes_with_issue
  FROM (
  SELECT inst_id, con_id, problem_type, dimension, severity, value, threshold,
         warn_intervals, crit_intervals, observed_intervals, interval_minutes, detail
  FROM aas_alert
  UNION ALL
  SELECT inst_id, con_id, problem_type, dimension, severity, value, threshold,
         warn_intervals, crit_intervals, observed_intervals, interval_minutes, detail
  FROM lfs_alert
  UNION ALL
  SELECT inst_id, con_id, problem_type, dimension, severity, value, threshold,
         warn_intervals, crit_intervals, observed_intervals, interval_minutes, detail
  FROM tx_alert
  UNION ALL
  SELECT inst_id, con_id, problem_type, dimension, severity, value, threshold,
         warn_intervals, crit_intervals, observed_intervals, interval_minutes, detail
  FROM hard_alert
  UNION ALL
  SELECT inst_id, con_id, problem_type, dimension, severity, value, threshold,
         warn_intervals, crit_intervals, observed_intervals, interval_minutes, detail
  FROM temp_alert
  UNION ALL
  SELECT inst_id, con_id, problem_type, dimension, severity, value, threshold,
         warn_intervals, crit_intervals, observed_intervals, interval_minutes, detail
  FROM res_alert
  UNION ALL
  SELECT inst_id, con_id, problem_type, dimension, severity, value, threshold,
         warn_intervals, crit_intervals, observed_intervals, interval_minutes, detail
  FROM block_alert
  ) a
) b
WHERE severity IS NOT NULL
ORDER BY
  CASE severity WHEN 'CRITICAL' THEN 2 WHEN 'WARNING' THEN 1 ELSE 0 END DESC,
  problem_type,
  inst_id,
  con_id;
