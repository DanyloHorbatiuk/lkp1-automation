-- 1. Коефіцієнт технічної готовності парку
CREATE OR REPLACE VIEW v_m3_fleet_readiness AS
SELECT
  COUNT(*) AS total_vehicles,
  COUNT(*) FILTER (WHERE status IN ('НА_БАЗІ', 'ДОПУЩЕНО', 'НА_ЛІНІЇ', 'ГОТОВИЙ')) AS ready_vehicles,
  COUNT(*) FILTER (WHERE status IN ('ЗНЯТО_З_ЛІНІЇ', 'У_РЕМОНТІ')) AS in_repair_vehicles,
  COUNT(*) FILTER (WHERE status = 'НЕ_ДОПУЩЕНО') AS not_admitted_vehicles,
  ROUND(
    100.0 * COUNT(*) FILTER (WHERE status IN ('НА_БАЗІ', 'ДОПУЩЕНО', 'НА_ЛІНІЇ', 'ГОТОВИЙ'))
    / NULLIF(COUNT(*), 0),
    1
  ) AS readiness_pct
FROM vehicles;

-- 2. Автобуси в ремонті або зняті з лінії зараз
CREATE OR REPLACE VIEW v_m3_vehicles_in_repair AS
SELECT
  v.id AS vehicle_id,
  v.board_no,
  vm.name AS model_name,
  v.status AS vehicle_status,
  t.id AS ticket_id,
  t.node,
  t.severity,
  t.status AS ticket_status,
  t.created_at,
  ROUND((EXTRACT(EPOCH FROM (NOW() - t.created_at)) / 3600.0)::numeric, 2) AS open_hours
FROM vehicles v
JOIN vehicle_models vm ON vm.id = v.model_id
LEFT JOIN LATERAL (
  SELECT id, node, severity, status, created_at
  FROM tickets
  WHERE vehicle_id = v.id AND status NOT IN ('done', 'cancelled')
  ORDER BY created_at DESC
  LIMIT 1
) t ON true
WHERE v.status IN ('ЗНЯТО_З_ЛІНІЇ', 'У_РЕМОНТІ')
ORDER BY t.created_at ASC NULLS LAST;

-- 3. Середній простій у ремонті (загальний рядок 'ВСЬОГО' + розбивка по критичності)
CREATE OR REPLACE VIEW v_m3_avg_downtime AS
SELECT
  COALESCE(severity, 'ВСЬОГО') AS severity,
  COUNT(*) AS closed_tickets,
  ROUND(AVG(EXTRACT(EPOCH FROM (closed_at - created_at)) / 3600.0)::numeric, 2) AS avg_downtime_hours,
  ROUND(MIN(EXTRACT(EPOCH FROM (closed_at - created_at)) / 3600.0)::numeric, 2) AS min_downtime_hours,
  ROUND(MAX(EXTRACT(EPOCH FROM (closed_at - created_at)) / 3600.0)::numeric, 2) AS max_downtime_hours
FROM tickets
WHERE status = 'done' AND closed_at IS NOT NULL
GROUP BY ROLLUP (severity)
ORDER BY (severity IS NULL) DESC, avg_downtime_hours DESC;

-- 4. Найчастіші несправні вузли
CREATE OR REPLACE VIEW v_m3_top_fault_nodes AS
SELECT
  COALESCE(node, 'невизначено') AS node,
  COUNT(*) AS total_tickets,
  COUNT(*) FILTER (WHERE severity = 'CRITICAL') AS critical_count,
  COUNT(*) FILTER (WHERE severity = 'PLAN_TONIGHT') AS night_count,
  COUNT(*) FILTER (WHERE severity = 'PLAN_TO') AS to_count,
  ROUND(AVG(est_hours)::numeric, 1) AS avg_est_hours
FROM tickets
WHERE status <> 'cancelled'
GROUP BY COALESCE(node, 'невизначено')
ORDER BY total_tickets DESC;

-- 5. Витрати на запчастини
CREATE OR REPLACE VIEW v_m3_parts_costs AS
SELECT
  t.id AS ticket_id,
  COALESCE(t.closed_at, t.created_at) AS event_time,
  v.board_no,
  vm.name AS model_name,
  t.node,
  t.status AS ticket_status,
  p.name AS part_name,
  tp.qty,
  p.price_uah,
  (tp.qty * COALESCE(p.price_uah, 0))::numeric(10,2) AS total_cost_uah
FROM ticket_parts tp
JOIN parts p ON p.id = tp.part_id
JOIN tickets t ON t.id = tp.ticket_id
JOIN vehicles v ON v.id = t.vehicle_id
JOIN vehicle_models vm ON vm.id = v.model_id
WHERE t.status <> 'cancelled'
ORDER BY event_time DESC;
