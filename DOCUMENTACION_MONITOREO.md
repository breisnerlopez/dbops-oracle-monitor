# Documentacion de monitoreo Oracle 19c RAC

Contexto
- Base de datos Oracle 19c RAC (2 nodos)
- Monitoreo cada 5 minutos con bajo impacto
- Objetivo: detectar degradacion temprana en ambientes de alta transaccionalidad
- Las consultas son agnosticas al escalamiento
- La logica de escalamiento vive solo en JSON

Archivos del proyecto
- mon_setup.sql: crea tablas de snapshot
- mon_collect.sql: toma snapshots cada 5 minutos
- mon_alerts.sql: calcula criterios de alerta, severidad y persistencia
- mon_purge.sql: depura snapshots antiguos
- profiles/medium/escalation_matrix.json: escalamiento recomendado (medium)
- profiles/low/escalation_matrix.json: escalamiento conservador (low)
- profiles/high/escalation_matrix.json: escalamiento estricto (high)
- schedules.json: definicion de horarios
- contactos_roles.json: contactos y horarios por rol
- notification_templates.json: plantillas por canal
- db_registry.json: mapeo de bases de datos a perfiles
- monitoring_flow.mmd: diagrama de flujo
- dependencies.mmd: diagrama de dependencias
- mon_daily_report.sql: reporte diario de salud e incidentes
- daily_summary_config.json: configuracion del resumen diario
- mon_daily_rollup.sql: carga el resumen diario en tabla

Ejecucion recomendada
1) Ejecutar una vez:
   @mon_setup.sql
2) Cada 5 minutos:
   @mon_collect.sql
   @mon_alerts.sql
3) Diario o semanal:
   @mon_purge.sql (ajustar retention_days)

Tablas de snapshot
- mon_sys_event_snap: eventos de espera (delta por intervalo)
- mon_sysstat_snap: estadisticas de sistema (delta por intervalo)
- mon_point_snap: metricas puntuales (AAS/CPU, TEMP, recursos, bloqueos)
- mon_daily_summary: tabla de resumen diario

Metricas monitoreadas
- AAS_per_CPU (carga por CPU)
- Host_CPU_Pct (uso de CPU del host)
- Log_File_Sync_ms (latencia de commit)
- Row_Lock_Contention_ms (bloqueos por filas)
- Hard_Parse_Pct (parseos duros)
- TEMP_Usage_Pct (uso de TEMP)
- Resource_Usage_Pct (processes/sessions/transactions)
- Blocking_Sessions (cantidad de sesiones bloqueadas)

Umbrales (configurables en mon_alerts.sql / CTE params)
- AAS_per_CPU warn 1.1, crit 1.5
- Log_File_Sync_ms warn 10 ms, crit 20 ms
- Row_Lock_Contention_ms warn 50 ms, crit 200 ms (min waits 50)
- Hard_Parse_Pct warn 10%, crit 20% (min parses 100)
- TEMP_Usage_Pct warn 80%, crit 90%
- Resource_Usage_Pct warn 80%, crit 90%
- Blocking_Sessions warn 1, crit 5
- persist_intervals 3, interval_minutes 5

Salida de mon_alerts.sql (criterios, no acciones)
- problem_type: tipo de problema
- severity: WARNING o CRITICAL
- value, threshold: valor actual y umbral
- warn_intervals, crit_intervals: cuantos intervalos superan umbrales
- observed_intervals: intervalos disponibles para persistencia
- interval_minutes: tamano del intervalo
- dimension: tablespace o recurso cuando aplica
- nodes_with_issue: nodos con la misma alerta
- multi_node: 1 si hay alertas en 2+ nodos
- detail: contexto corto

Notas de diseno
- mon_alerts.sql solo entrega criterios de severidad y persistencia
- El escalamiento y los canales se resuelven fuera de la BD
- Las consultas usan GV$ para RAC

Escalamiento
- Reglas y canales estan en profiles/<perfil>/escalation_matrix.json
- La aplicacion debe evaluar severidad, persistencia y multi_node
- No hay tablas en la BD para escalamiento

Perfiles de escalamiento
- low: mas conservador, menos interrupciones, tickets con WARNING persistente
- medium: balanceado, recomendado para la mayoria de BDs
- high: estricto, notificacion inmediata y tickets tempranos

Horarios
- schedules.json define 24x7 y horario laboral 8x5
- contactos_roles.json define el horario por rol
- profiles/<perfil>/escalation_matrix.json selecciona el horario por severidad y tipo de problema
- No se consideran feriados (holiday_policy: ignore), zona horaria America/Lima

Politica de canales
- Email: WARNING o informacion operativa
- SMS: CRITICAL o WARNING persistente
- Call: CRITICAL persistente, multi-nodo o impacto negocio

Multi-DB
- Desplegar los scripts SQL en cada BD a monitorear
- La app identifica la BD y busca su perfil en db_registry.json
- Si no hay perfil definido, usa default_profile

Resumen diario
- mon_daily_report.sql genera estado por instancia, KPIs, incidentes y top waits
- daily_summary_config.json define horario, ventana y canal de entrega
- Recomendado ejecutar a las 23:55 America/Lima
- mon_daily_rollup.sql guarda el resumen en mon_daily_summary

Flujo operacional (resumen)
1) Scheduler dispara mon_collect.sql cada 5 minutos
2) mon_collect.sql inserta snapshots en las tablas
3) mon_alerts.sql calcula severidad, persistencia y multi_node
4) La app lee db_registry.json para elegir perfil
5) La app aplica rules/tickets/horarios del perfil
6) La app resuelve contactos (contactos_roles.json + schedules.json)
7) La app envia notificaciones usando notification_templates.json

Generacion de tickets (ITSM)
- CRITICAL: generar ticket inmediato en el primer intervalo
- WARNING persistente: generar ticket cuando se repita en >=2 intervalos (10 min)
- Multi-nodo: generar ticket aunque sea WARNING

Generacion de tickets por perfil
- high: WARNING inmediato P2, CRITICAL inmediato P1
- medium: WARNING persistente P2, CRITICAL inmediato P1, WARNING multi-nodo P1
- low: WARNING persistente (>=3) P3, CRITICAL inmediato P1, WARNING multi-nodo P2

Sugerencia operativa
- Ajustar umbrales con base en carga real, CPU e IOPS
- Revisar persistencia con datos historicos para afinar tiempos
