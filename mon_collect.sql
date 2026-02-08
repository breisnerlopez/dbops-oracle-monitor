INSERT INTO mon_sys_event_snap
SELECT SYSTIMESTAMP, inst_id, con_id, event, wait_class, total_waits, time_waited_micro
FROM gv$system_event
WHERE wait_class <> 'Idle';

INSERT INTO mon_sysstat_snap
SELECT SYSTIMESTAMP, inst_id, con_id, name, value
FROM gv$sysstat
WHERE name IN (
  'parse count (hard)',
  'parse count (total)',
  'execute count',
  'user commits',
  'user rollbacks',
  'session logical reads',
  'physical reads'
);

INSERT INTO mon_point_snap
SELECT SYSTIMESTAMP,
       m.inst_id,
       m.con_id,
       'AAS_per_CPU' AS metric,
       CAST(NULL AS VARCHAR2(64)) AS dim1,
       ROUND(m.value / NULLIF(p.value, 0), 2) AS value
FROM gv$sysmetric m
JOIN gv$parameter p
  ON p.inst_id = m.inst_id
 AND p.name = 'cpu_count'
WHERE m.metric_name = 'Average Active Sessions';

INSERT INTO mon_point_snap
SELECT SYSTIMESTAMP,
       inst_id,
       con_id,
       'TEMP_Usage_Pct' AS metric,
       tablespace_name AS dim1,
       ROUND(100 * bytes_used / NULLIF(bytes_used + bytes_free, 0), 2) AS value
FROM gv$temp_space_header;

INSERT INTO mon_point_snap
SELECT SYSTIMESTAMP,
       inst_id,
       CAST(NULL AS NUMBER) AS con_id,
       'Resource_Usage_Pct' AS metric,
       resource_name AS dim1,
       ROUND(100 * current_utilization / NULLIF(
         CASE
           WHEN REGEXP_LIKE(limit_value, '^[0-9]+$') THEN TO_NUMBER(limit_value)
         END, 0), 2) AS value
FROM gv$resource_limit
WHERE resource_name IN ('processes', 'sessions', 'transactions');

INSERT INTO mon_point_snap
SELECT SYSTIMESTAMP,
       inst_id,
       con_id,
       'Host_CPU_Pct' AS metric,
       CAST(NULL AS VARCHAR2(64)) AS dim1,
       value
FROM gv$sysmetric
WHERE metric_name = 'Host CPU Utilization (%)';

INSERT INTO mon_point_snap
SELECT SYSTIMESTAMP,
       inst_id,
       con_id,
       'Blocking_Sessions' AS metric,
       CAST(NULL AS VARCHAR2(64)) AS dim1,
       COUNT(*) AS value
FROM gv$session
WHERE blocking_session IS NOT NULL
GROUP BY inst_id, con_id;

COMMIT;
