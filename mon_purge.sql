DEFINE retention_days = 30

DELETE FROM mon_sys_event_snap
WHERE snap_time < SYSTIMESTAMP - NUMTODSINTERVAL(&retention_days, 'DAY');

DELETE FROM mon_sysstat_snap
WHERE snap_time < SYSTIMESTAMP - NUMTODSINTERVAL(&retention_days, 'DAY');

DELETE FROM mon_point_snap
WHERE snap_time < SYSTIMESTAMP - NUMTODSINTERVAL(&retention_days, 'DAY');

DELETE FROM mon_daily_summary
WHERE summary_date < TRUNC(SYSDATE) - &retention_days;

COMMIT;
