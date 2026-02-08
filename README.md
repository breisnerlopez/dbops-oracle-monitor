# Oracle 19c RAC Monitoring Toolkit

Minimal, low-impact monitoring for high-transaction Oracle 19c RAC.
SQL scripts capture snapshots and compute alert criteria; escalation, schedules,
contacts, and notifications live in JSON and are handled by an external app.

## What this provides
- Snapshot-based metrics and alert criteria (no escalation logic in SQL)
- Multi-DB profiles (low/medium/high) with shared schedules and contacts
- Daily health report + rollup table
- Purge scripts to prevent growth
- Diagrams for flow and dependencies

## Requirements
- Oracle 19c RAC
- Monitoring user with SELECT on GV$ views used
- Scheduler/app to execute scripts every 5 minutes and daily

## Quick start
1) One-time setup:
```sql
@mon_setup.sql
```

2) Every 5 minutes:
```sql
@mon_collect.sql
@mon_alerts.sql
```

3) Daily summary (recommended 23:55 America/Lima):
```sql
@mon_daily_rollup.sql
@mon_daily_report.sql
```

4) Purge (daily or weekly):
```sql
@mon_purge.sql
```

## Multi-DB profiles
- Map each database to a profile in `db_registry.json`.
- Profiles live in `profiles/<profile>/escalation_matrix.json`.
- Shared schedules in `schedules.json` and contacts in `contactos_roles.json`.

Available profiles:
- low: conservative escalation
- medium: balanced (recommended)
- high: strict, fast escalation

## Daily summary
- `mon_daily_report.sql` outputs instance status, KPIs, incidents, and top waits.
- `mon_daily_rollup.sql` stores the report into `mon_daily_summary`.
- `daily_summary_config.json` defines schedule and delivery defaults.

## Files
- SQL: `mon_setup.sql`, `mon_collect.sql`, `mon_alerts.sql`, `mon_purge.sql`,
  `mon_daily_report.sql`, `mon_daily_rollup.sql`
- JSON: `db_registry.json`, `schedules.json`, `contactos_roles.json`,
  `notification_templates.json`, `daily_summary_config.json`,
  `profiles/*/escalation_matrix.json`
- Diagrams: `monitoring_flow.mmd`, `dependencies.mmd`
- Documentation: `DOCUMENTACION_MONITOREO.md`

## Notes
- Timezone is `America/Lima` (Peru), no holiday handling.
- Alerts include severity, persistence, and multi-node flags.
- Escalation logic is external and based on JSON only.
