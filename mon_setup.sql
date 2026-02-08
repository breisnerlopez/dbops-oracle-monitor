CREATE TABLE mon_sys_event_snap (
  snap_time timestamp not null,
  inst_id number not null,
  con_id number,
  event varchar2(64) not null,
  wait_class varchar2(64) not null,
  total_waits number,
  time_waited_micro number
);

CREATE INDEX mon_sys_event_snap_i1
  ON mon_sys_event_snap (inst_id, con_id, event, snap_time);

CREATE TABLE mon_sysstat_snap (
  snap_time timestamp not null,
  inst_id number not null,
  con_id number,
  stat_name varchar2(64) not null,
  value number
);

CREATE INDEX mon_sysstat_snap_i1
  ON mon_sysstat_snap (inst_id, con_id, stat_name, snap_time);

CREATE TABLE mon_point_snap (
  snap_time timestamp not null,
  inst_id number not null,
  con_id number,
  metric varchar2(64) not null,
  dim1 varchar2(64),
  value number
);

CREATE INDEX mon_point_snap_i1
  ON mon_point_snap (inst_id, con_id, metric, dim1, snap_time);

CREATE TABLE mon_daily_summary (
  summary_date date not null,
  inst_id number not null,
  section varchar2(32) not null,
  name varchar2(128) not null,
  dimension varchar2(64),
  avg_value number,
  p95_value number,
  max_value number,
  warn_count number,
  crit_count number,
  first_seen timestamp,
  last_seen timestamp,
  extra1 varchar2(128),
  extra2 varchar2(128)
);

CREATE INDEX mon_daily_summary_i1
  ON mon_daily_summary (summary_date, inst_id, section, name, dimension);
