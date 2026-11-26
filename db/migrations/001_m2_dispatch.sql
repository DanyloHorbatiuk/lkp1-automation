-- =====================================================================
--  001 · М2 «Диспетчеризація лінії»
--  Лише ДОПОВНЮЄ спільну схему (нові колонки, таблиця налаштувань, функції, представлення).
--  Наявні таблиці, колонки, статуси і представлення v_current_assignment / v_open_critical не змінюються.
--  Ідемпотентна: можна застосовувати повторно (scripts/db_migrate.sh).
--
--  Принцип: workflow n8n = оркестрація, правила підбору/зарахування — у SQL-функціях
--  (одна транзакція, перевіряються тестами db/tests/m2_test.sql).
--  Кожна функція: jsonb → jsonb (у n8n — один вузол Postgres: SELECT m2_xxx($1::jsonb) AS r).
--
--  Статуси наряду (схема команди): planned → confirmed → active → done | replaced | missed.
--  Журнал: vehicle_events(module 'm2', type ON_LINE / AT_BASE / READY / REPLACED / ...).
-- =====================================================================

-- ---------- Налаштування модулів (замість змінних середовища; ключі/токени — у credentials n8n) ----------
CREATE TABLE IF NOT EXISTS app_config (
  key          TEXT PRIMARY KEY,
  value        TEXT NOT NULL,
  module       TEXT NOT NULL,
  description  TEXT
);
INSERT INTO app_config (key, value, module, description) VALUES
  ('m2.terminal_radius_m',  '150',     'm2', 'Радіус зони кінцевої для зарахування рейсу, м'),
  ('m2.precheck_minutes',   '30',      'm2', 'Перша перевірка виходу: за скільки хв до старту'),
  ('m2.late_check_minutes', '10',      'm2', 'Друга перевірка (чи пройдено огляд), хв до старту'),
  ('m2.max_shift_hours',    '10',      'm2', 'Ліміт годин водія на день'),
  ('m2.min_rest_hours',     '12',      'm2', 'Мінімальний відпочинок між змінами, год'),
  ('m2.max_week_hours',     '40',      'm2', 'Ліміт годин водія за 7 днів'),
  ('m2.depot_lat',          '49.8165', 'm2', 'Депо ЛК АТП-1, вул. Авіаційна (наближено)'),
  ('m2.depot_lon',          '23.9620', 'm2', 'Депо ЛК АТП-1, вул. Авіаційна (наближено)'),
  ('m2.inspection_penalty_min', '15',  'm2', 'Штраф до часу доїзду, якщо резерв ще не оглянутий'),
  ('m2.ors_base_url', 'https://api.openrouteservice.org', 'm2', 'OpenRouteService (ключ — credential «LBP OpenRouteService»)'),
  ('m2.test_mode',          'true',    'm2', 'Дозволяє /role driver|dispatcher у боті персоналу'),
  ('router.dev_module',     'm2',      'router', '00 · Test Router: у який модуль слати все (m1..m4)')
ON CONFLICT (key) DO NOTHING;

CREATE OR REPLACE FUNCTION cfg(p_key text, p_default text DEFAULT NULL) RETURNS text
LANGUAGE sql STABLE AS $$ SELECT coalesce((SELECT value FROM app_config WHERE key = p_key), p_default) $$;

-- ---------- Нові колонки (лише додаємо) ----------
ALTER TABLE routes ADD COLUMN IF NOT EXISTS length_km              NUMERIC(5,2) NOT NULL DEFAULT 8;
ALTER TABLE routes ADD COLUMN IF NOT EXISTS trip_duration_min      INT  NOT NULL DEFAULT 40;
ALTER TABLE routes ADD COLUMN IF NOT EXISTS first_departure        TIME NOT NULL DEFAULT '06:00';
ALTER TABLE routes ADD COLUMN IF NOT EXISTS departure_interval_min INT  NOT NULL DEFAULT 10;

ALTER TABLE vehicles ADD COLUMN IF NOT EXISTS base_lat DOUBLE PRECISION;   -- резервна стоянка (NULL = депо)
ALTER TABLE vehicles ADD COLUMN IF NOT EXISTS base_lon DOUBLE PRECISION;

ALTER TABLE assignments ADD COLUMN IF NOT EXISTS confirmed_at           TIMESTAMPTZ;
ALTER TABLE assignments ADD COLUMN IF NOT EXISTS actual_start           TIMESTAMPTZ;
ALTER TABLE assignments ADD COLUMN IF NOT EXISTS ended_at               TIMESTAMPTZ;
ALTER TABLE assignments ADD COLUMN IF NOT EXISTS precheck_at            TIMESTAMPTZ;
ALTER TABLE assignments ADD COLUMN IF NOT EXISTS precheck_late_at       TIMESTAMPTZ;
ALTER TABLE assignments ADD COLUMN IF NOT EXISTS precheck_issues        TEXT[];
ALTER TABLE assignments ADD COLUMN IF NOT EXISTS last_terminal_stop_id  INT REFERENCES stops(id);
ALTER TABLE assignments ADD COLUMN IF NOT EXISTS last_terminal_at       TIMESTAMPTZ;
ALTER TABLE assignments ADD COLUMN IF NOT EXISTS replacement_ticket_id  INT;
ALTER TABLE assignments ADD COLUMN IF NOT EXISTS replacement_signal_at  TIMESTAMPTZ;
ALTER TABLE assignments ADD COLUMN IF NOT EXISTS replacement_eta_sec    INT;
ALTER TABLE assignments ADD COLUMN IF NOT EXISTS replacement_lat        DOUBLE PRECISION;
ALTER TABLE assignments ADD COLUMN IF NOT EXISTS replacement_lon        DOUBLE PRECISION;
ALTER TABLE assignments ADD COLUMN IF NOT EXISTS replacement_arrived_at TIMESTAMPTZ;
ALTER TABLE assignments ADD COLUMN IF NOT EXISTS created_at             TIMESTAMPTZ NOT NULL DEFAULT now();
-- на виході в день — не більше одного «живого» наряду
CREATE UNIQUE INDEX IF NOT EXISTS ux_assign_live_departure
  ON assignments (work_date, route_id, departure_no) WHERE status IN ('planned','confirmed','active');

ALTER TABLE trips ADD COLUMN IF NOT EXISTS trip_no      INT;
ALTER TABLE trips ADD COLUMN IF NOT EXISTS planned_end  TIMESTAMPTZ;
ALTER TABLE trips ADD COLUMN IF NOT EXISTS started_at   TIMESTAMPTZ;
ALTER TABLE trips ADD COLUMN IF NOT EXISTS vehicle_id   INT REFERENCES vehicles(id);
ALTER TABLE trips ADD COLUMN IF NOT EXISTS from_stop_id INT REFERENCES stops(id);
ALTER TABLE trips ADD COLUMN IF NOT EXISTS to_stop_id   INT REFERENCES stops(id);
CREATE INDEX IF NOT EXISTS ix_trips_assignment ON trips (assignment_id, trip_no);

ALTER TABLE positions ADD COLUMN IF NOT EXISTS assignment_id INT REFERENCES assignments(id);
ALTER TABLE positions ADD COLUMN IF NOT EXISTS source        TEXT NOT NULL DEFAULT 'telegram';

-- ---------- Допоміжні ----------
CREATE OR REPLACE FUNCTION m2_dist_m(lat1 float8, lon1 float8, lat2 float8, lon2 float8)
RETURNS float8 LANGUAGE sql IMMUTABLE AS $$
  SELECT 2 * 6371000 * asin(sqrt(
           power(sin(radians(lat2 - lat1) / 2), 2) +
           cos(radians(lat1)) * cos(radians(lat2)) * power(sin(radians(lon2 - lon1) / 2), 2)))
$$;

-- параметр: із запиту → з app_config → значення за замовчуванням
CREATE OR REPLACE FUNCTION m2_num(p jsonb, k text, d numeric) RETURNS numeric
LANGUAGE sql STABLE AS $$ SELECT coalesce(nullif(p->>k, '')::numeric, nullif(cfg('m2.' || k), '')::numeric, d) $$;

CREATE OR REPLACE FUNCTION m2_hhmm(t timestamptz) RETURNS text
LANGUAGE sql STABLE AS $$ SELECT to_char(t, 'HH24:MI') $$;

CREATE OR REPLACE FUNCTION m2_live(s text) RETURNS boolean
LANGUAGE sql IMMUTABLE AS $$ SELECT s IN ('planned','confirmed','active') $$;

CREATE OR REPLACE FUNCTION m2_km_to_service(v vehicles) RETURNS int
LANGUAGE sql IMMUTABLE AS $$ SELECT v.next_service_km - v.odometer_km $$;

CREATE OR REPLACE FUNCTION m2_dispatcher_chats() RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT coalesce(jsonb_agg(tg_chat_id), '[]'::jsonb)
  FROM staff WHERE role = 'dispatcher' AND active AND tg_chat_id IS NOT NULL
$$;

-- Подія в журнал від М2
CREATE OR REPLACE FUNCTION m2_event(p_vehicle int, p_type text, p_payload jsonb DEFAULT '{}'::jsonb)
RETURNS void LANGUAGE sql AS $$
  INSERT INTO vehicle_events (vehicle_id, module, type, payload) VALUES (p_vehicle, 'm2', p_type, coalesce(p_payload, '{}'::jsonb))
$$;

-- Зміна статусу автобуса М2 + запис у журнал (лише якщо статус справді змінився)
CREATE OR REPLACE FUNCTION m2_set_status(p_vehicle int, p_status text, p_type text, p_payload jsonb DEFAULT '{}'::jsonb)
RETURNS boolean LANGUAGE plpgsql AS $$
DECLARE v_old text;
BEGIN
  SELECT status INTO v_old FROM vehicles WHERE id = p_vehicle FOR UPDATE;
  IF v_old IS NOT DISTINCT FROM p_status THEN RETURN false; END IF;
  UPDATE vehicles SET status = p_status WHERE id = p_vehicle;
  PERFORM m2_event(p_vehicle, p_type, coalesce(p_payload, '{}'::jsonb) || jsonb_build_object('from', v_old, 'to', p_status));
  RETURN true;
END $$;

-- =====================================================================
--  Підбір автобуса
--  mode 'roster'  — наряд: один автобус = один вихід на день, перевага закріпленому за виходом;
--  mode 'reserve' — заміна: вільний у вікні, не на лінії, перевага вже оглянутим (ДОПУЩЕНО).
-- =====================================================================
CREATE OR REPLACE FUNCTION m2_pick_vehicles(
  p_date date, p_start timestamptz, p_end timestamptz, p_km numeric,
  p_route_id int, p_departure int, p_mode text, p_limit int DEFAULT 1)
RETURNS TABLE (vehicle_id int, board_no text, needs_inspection boolean,
               km_to_service int, base_lat float8, base_lon float8)
LANGUAGE sql STABLE AS $$
  SELECT v.id, v.board_no, (v.status <> 'ДОПУЩЕНО'), m2_km_to_service(v), v.base_lat, v.base_lon
  FROM vehicles v
  WHERE v.status NOT IN ('У_РЕМОНТІ','ЗНЯТО_З_ЛІНІЇ','НЕ_ДОПУЩЕНО')
    AND (p_mode = 'roster' OR v.status <> 'НА_ЛІНІЇ')
    AND NOT EXISTS (SELECT 1 FROM v_open_critical oc WHERE oc.vehicle_id = v.id)
    AND (v.insurance_until  IS NULL OR v.insurance_until  >= p_date)
    AND (v.inspection_until IS NULL OR v.inspection_until >= p_date)
    AND m2_km_to_service(v) >= p_km
    AND NOT EXISTS (
      SELECT 1 FROM assignments a
      WHERE a.vehicle_id = v.id AND a.work_date = p_date AND m2_live(a.status)
        AND (p_mode = 'roster' OR tstzrange(a.planned_start, a.planned_end) && tstzrange(p_start, p_end)))
  ORDER BY
    CASE WHEN p_mode = 'reserve' THEN (v.status <> 'ДОПУЩЕНО')::int ELSE 0 END,
    CASE WHEN p_mode = 'roster' THEN (
      SELECT CASE WHEN a.vehicle_id = v.id THEN 0 ELSE 1 END FROM assignments a
      WHERE a.route_id = p_route_id AND a.departure_no = p_departure AND a.work_date < p_date AND a.status <> 'missed'
      ORDER BY a.work_date DESC, a.id DESC LIMIT 1) ELSE 1 END NULLS LAST,
    m2_km_to_service(v) DESC, v.id
  LIMIT p_limit
$$;

-- =====================================================================
--  Підбір водія: вільний у вікні, у межах денної/тижневої норми, з відпочинком.
--  mode 'roster'  — лише НЕрезервні водії (резерв тримаємо для замін);
--  mode 'reserve' — спершу резервні (staff.is_reserve), потім будь-який вільний.
--  Перевага: на зв'язку (є Telegram), рівномірне навантаження, закріплений за виходом.
-- =====================================================================
CREATE OR REPLACE FUNCTION m2_pick_drivers(
  p_date date, p_start timestamptz, p_end timestamptz,
  p_route_id int, p_departure int, p jsonb, p_mode text,
  p_exclude int[] DEFAULT '{}', p_limit int DEFAULT 1)
RETURNS TABLE (driver_id int, full_name text, tg_chat_id bigint, is_reserve boolean, week_hours numeric)
LANGUAGE sql STABLE AS $$
  WITH cfg AS (
    SELECT m2_num(p,'max_shift_hours',10) AS max_shift, m2_num(p,'min_rest_hours',12) AS min_rest,
           m2_num(p,'max_week_hours',40) AS max_week,
           extract(epoch FROM (p_end - p_start)) / 3600.0 AS new_h
  ), load AS (
    SELECT s.id, s.full_name, s.tg_chat_id, s.is_reserve,
      coalesce((SELECT sum(extract(epoch FROM (a.planned_end - a.planned_start))) / 3600.0
                FROM assignments a WHERE a.driver_id = s.id AND a.work_date = p_date AND m2_live(a.status)), 0) AS day_h,
      coalesce((SELECT sum(extract(epoch FROM (coalesce(a.ended_at, a.planned_end) - coalesce(a.actual_start, a.planned_start)))) / 3600.0
                FROM assignments a WHERE a.driver_id = s.id
                  AND a.work_date BETWEEN p_date - 6 AND p_date AND a.status <> 'missed'), 0) AS week_h
    FROM staff s
    WHERE s.role = 'driver' AND s.active AND NOT (s.id = ANY (p_exclude))
      AND (p_mode = 'reserve' OR NOT s.is_reserve)
  )
  SELECT l.id, l.full_name, l.tg_chat_id, l.is_reserve, round(l.week_h, 1)
  FROM load l, cfg
  WHERE l.day_h + cfg.new_h <= cfg.max_shift
    AND l.week_h + cfg.new_h <= cfg.max_week
    AND NOT EXISTS (SELECT 1 FROM assignments a WHERE a.driver_id = l.id AND m2_live(a.status)
                    AND tstzrange(a.planned_start, a.planned_end) && tstzrange(p_start, p_end))
    AND NOT EXISTS (SELECT 1 FROM assignments a WHERE a.driver_id = l.id AND a.work_date <> p_date AND a.status <> 'missed'
                    AND tstzrange(a.planned_start - make_interval(hours => cfg.min_rest::int),
                                  a.planned_end   + make_interval(hours => cfg.min_rest::int)) && tstzrange(p_start, p_end))
  ORDER BY
    CASE WHEN p_mode = 'reserve' THEN (NOT l.is_reserve)::int ELSE 0 END,
    (l.tg_chat_id IS NULL)::int,
    floor(l.week_h / greatest(cfg.new_h, 1)),
    (SELECT CASE WHEN a.driver_id = l.id THEN 0 ELSE 1 END FROM assignments a
      WHERE a.route_id = p_route_id AND a.departure_no = p_departure AND a.work_date < p_date AND a.status <> 'missed'
      ORDER BY a.work_date DESC, a.id DESC LIMIT 1) NULLS LAST,
    l.week_h, l.id
  LIMIT p_limit
$$;

-- =====================================================================
--  Наряд на дату (за замовчуванням — завтра). Ідемпотентна: заповнені виходи не чіпає.
--  Повертає рядки type=assigned / unfilled / summary.
--  SELECT r FROM m2_build_roster('{"date":"2026-11-24"}') r;
-- =====================================================================
CREATE OR REPLACE FUNCTION m2_build_roster(p jsonb DEFAULT '{}'::jsonb)
RETURNS SETOF jsonb LANGUAGE plpgsql AS $$
DECLARE
  v_date date := coalesce(nullif(p->>'date','')::date, CURRENT_DATE + 1);
  r routes%ROWTYPE; e int;
  v_start timestamptz; v_end timestamptz; v_km numeric;
  v_veh record; v_drv record; v_id int; t_from int; t_to int; i int;
  n_ok int := 0; n_bad int := 0;
BEGIN
  FOR r IN SELECT * FROM routes ORDER BY id LOOP
    SELECT id INTO t_from FROM stops WHERE route_id = r.id AND is_terminal ORDER BY seq LIMIT 1;
    SELECT id INTO t_to   FROM stops WHERE route_id = r.id AND is_terminal ORDER BY seq DESC LIMIT 1;
    CONTINUE WHEN t_from IS NULL;
    FOR e IN 1..r.departures_per_day LOOP
      CONTINUE WHEN EXISTS (SELECT 1 FROM assignments a WHERE a.work_date = v_date AND a.route_id = r.id
                              AND a.departure_no = e AND m2_live(a.status));
      v_start := coalesce(nullif(p->>'start_override','')::timestamptz, (v_date + r.first_departure)::timestamptz)
                 + make_interval(mins => (e - 1) * r.departure_interval_min);
      v_end   := v_start + make_interval(mins => r.trips_per_shift * r.trip_duration_min);
      v_km    := r.trips_per_shift * r.length_km;
      SELECT * INTO v_veh FROM m2_pick_vehicles(v_date, v_start, v_end, v_km, r.id, e, 'roster', 1);
      SELECT * INTO v_drv FROM m2_pick_drivers(v_date, v_start, v_end, r.id, e, p, 'roster', '{}', 1);
      IF v_veh.vehicle_id IS NULL OR v_drv.driver_id IS NULL THEN
        n_bad := n_bad + 1;
        RETURN NEXT jsonb_build_object('type','unfilled','date',v_date,'route_number',r.number,'departure_no',e,
          'planned_start', m2_hhmm(v_start),
          'reason', CASE WHEN v_veh.vehicle_id IS NULL THEN 'немає вільного справного автобуса'
                         ELSE 'немає вільного водія в межах норми годин' END);
        CONTINUE;
      END IF;
      INSERT INTO assignments (work_date, route_id, departure_no, vehicle_id, driver_id, planned_start, planned_end, status)
      VALUES (v_date, r.id, e, v_veh.vehicle_id, v_drv.driver_id, v_start, v_end, 'planned') RETURNING id INTO v_id;
      FOR i IN 1..r.trips_per_shift LOOP
        INSERT INTO trips (assignment_id, trip_no, planned_at, planned_end, from_stop_id, to_stop_id)
        VALUES (v_id, i, v_start + make_interval(mins => (i - 1) * r.trip_duration_min),
                v_start + make_interval(mins => i * r.trip_duration_min),
                CASE WHEN i % 2 = 1 THEN t_from ELSE t_to END, CASE WHEN i % 2 = 1 THEN t_to ELSE t_from END);
      END LOOP;
      PERFORM m2_event(v_veh.vehicle_id, 'ASSIGNED', jsonb_build_object('assignment_id', v_id, 'date', v_date,
        'route', r.number, 'departure_no', e, 'driver_id', v_drv.driver_id));
      n_ok := n_ok + 1;
      RETURN NEXT jsonb_build_object('type','assigned','assignment_id',v_id,'date',v_date,
        'route_number',r.number,'route_name',r.name,'departure_no',e,
        'board_no',v_veh.board_no,'vehicle_id',v_veh.vehicle_id,
        'driver_id',v_drv.driver_id,'driver_name',v_drv.full_name,'driver_chat_id',v_drv.tg_chat_id,
        'planned_start',m2_hhmm(v_start),'planned_end',m2_hhmm(v_end),'trips',r.trips_per_shift,
        'first_stop',(SELECT name FROM stops WHERE id = t_from));
    END LOOP;
  END LOOP;
  RETURN NEXT jsonb_build_object('type','summary','date',v_date,'assigned',n_ok,'unfilled',n_bad,
    'total_live',(SELECT count(*) FROM assignments WHERE work_date = v_date AND m2_live(status)),
    'reserve_boards',(SELECT coalesce(jsonb_agg(v.board_no ORDER BY v.board_no), '[]'::jsonb) FROM vehicles v
       WHERE v.status NOT IN ('У_РЕМОНТІ','ЗНЯТО_З_ЛІНІЇ','НЕ_ДОПУЩЕНО')
         AND NOT EXISTS (SELECT 1 FROM assignments a WHERE a.vehicle_id = v.id AND a.work_date = v_date AND m2_live(a.status))),
    'dispatcher_chats', m2_dispatcher_chats());
END $$;

-- =====================================================================
--  Кнопка «Підтверджую» (m2:c:<assignment_id>)
-- =====================================================================
CREATE OR REPLACE FUNCTION m2_confirm(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a record;
BEGIN
  SELECT q.*, s.tg_chat_id AS chat, v.board_no, r.number AS route_number INTO a
    FROM assignments q JOIN staff s ON s.id = q.driver_id
    JOIN vehicles v ON v.id = q.vehicle_id JOIN routes r ON r.id = q.route_id
   WHERE q.id = (p->>'assignment_id')::int FOR UPDATE OF q;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok',false,'message','Наряд не знайдено'); END IF;
  IF a.chat IS DISTINCT FROM (p->>'chat_id')::bigint THEN
    RETURN jsonb_build_object('ok',false,'message','Цей наряд призначено іншому водію');
  END IF;
  IF NOT m2_live(a.status) THEN RETURN jsonb_build_object('ok',false,'message','Наряд уже неактуальний ('||a.status||')'); END IF;
  IF a.confirmed_at IS NOT NULL THEN RETURN jsonb_build_object('ok',true,'already',true,'message','Вже підтверджено'); END IF;
  UPDATE assignments SET confirmed_at = now(), status = CASE WHEN status = 'planned' THEN 'confirmed' ELSE status END
   WHERE id = a.id;
  PERFORM m2_event(a.vehicle_id, 'ASSIGNMENT_CONFIRMED', jsonb_build_object('assignment_id', a.id));
  RETURN jsonb_build_object('ok',true,'already',false,
    'message', format('✅ Підтверджено: №%s, маршрут %s, вихід %s, %s', a.board_no, a.route_number, a.departure_no, m2_hhmm(a.planned_start)));
END $$;

-- =====================================================================
--  Контроль виходу (кожні 5 хв). Етап 1 (T-30): водій не підтвердив / автобус заблокований.
--  Етап 2 (T-10): автобус досі не пройшов огляд + нові проблеми. Повертає лише виходи з проблемами.
-- =====================================================================
CREATE OR REPLACE FUNCTION m2_precheck(p jsonb DEFAULT '{}'::jsonb)
RETURNS SETOF jsonb LANGUAGE plpgsql AS $$
DECLARE
  v_now timestamptz := coalesce(nullif(p->>'now','')::timestamptz, now());
  v_early int := m2_num(p,'precheck_minutes',30);
  v_late  int := m2_num(p,'late_check_minutes',10);
  a record; v_issues text[]; v_new text[]; v_stage int; v_veh record; v_drv record; v_km numeric;
BEGIN
  FOR a IN
    SELECT q.*, v.status AS vstatus, v.board_no, r.number AS route_number, r.length_km,
           s.full_name AS driver_name, s.tg_chat_id AS driver_chat,
           EXISTS (SELECT 1 FROM v_open_critical oc WHERE oc.vehicle_id = q.vehicle_id) AS critical
      FROM assignments q JOIN vehicles v ON v.id = q.vehicle_id JOIN routes r ON r.id = q.route_id
      LEFT JOIN staff s ON s.id = q.driver_id
     WHERE q.status IN ('planned','confirmed')
       AND q.planned_start > v_now - interval '60 minutes'
       AND ((q.precheck_at IS NULL AND q.planned_start <= v_now + make_interval(mins => v_early))
         OR (q.precheck_late_at IS NULL AND q.planned_start <= v_now + make_interval(mins => v_late)))
     ORDER BY q.planned_start FOR UPDATE OF q
  LOOP
    v_issues := '{}';
    IF a.status = 'planned' AND a.confirmed_at IS NULL THEN v_issues := array_append(v_issues, 'driver_not_confirmed'); END IF;
    IF a.vstatus IN ('НЕ_ДОПУЩЕНО','У_РЕМОНТІ','ЗНЯТО_З_ЛІНІЇ') OR a.critical THEN v_issues := array_append(v_issues, 'vehicle_blocked'); END IF;
    IF a.planned_start <= v_now + make_interval(mins => v_late) AND a.precheck_late_at IS NULL THEN
      v_stage := 2;
      IF a.vstatus IN ('НА_БАЗІ','ГОТОВИЙ') THEN v_issues := array_append(v_issues, 'not_inspected'); END IF;
      SELECT coalesce(array_agg(x), '{}') INTO v_new FROM unnest(v_issues) x WHERE NOT (x = ANY (coalesce(a.precheck_issues, '{}')));
      UPDATE assignments SET precheck_late_at = v_now, precheck_at = coalesce(precheck_at, v_now),
             precheck_issues = coalesce(precheck_issues, '{}') || v_new WHERE id = a.id;
    ELSE
      v_stage := 1; v_new := v_issues;
      UPDATE assignments SET precheck_at = v_now, precheck_issues = v_issues WHERE id = a.id;
    END IF;
    CONTINUE WHEN cardinality(v_new) = 0;

    v_km := (SELECT count(*) FROM trips t WHERE t.assignment_id = a.id AND t.status = 'planned') * a.length_km;
    SELECT NULL::int AS vehicle_id, NULL::text AS board_no, NULL::boolean AS needs_inspection INTO v_veh;
    SELECT NULL::int AS driver_id, NULL::text AS full_name, NULL::bigint AS tg_chat_id INTO v_drv;
    IF 'vehicle_blocked' = ANY (v_new) OR 'not_inspected' = ANY (v_new) THEN
      SELECT * INTO v_veh FROM m2_pick_vehicles(a.work_date, a.planned_start, a.planned_end, v_km, a.route_id, a.departure_no, 'reserve', 1);
    END IF;
    IF 'driver_not_confirmed' = ANY (v_new) THEN
      SELECT * INTO v_drv FROM m2_pick_drivers(a.work_date, a.planned_start, a.planned_end, a.route_id, a.departure_no, p, 'reserve', ARRAY[a.driver_id], 1);
    END IF;
    RETURN NEXT jsonb_build_object(
      'assignment_id', a.id, 'stage', v_stage, 'route_number', a.route_number, 'departure_no', a.departure_no,
      'board_no', a.board_no, 'vehicle_status', a.vstatus, 'driver_name', a.driver_name, 'driver_chat_id', a.driver_chat,
      'planned_start', m2_hhmm(a.planned_start), 'minutes_left', round(extract(epoch FROM (a.planned_start - v_now)) / 60),
      'issues', to_jsonb(v_new),
      'issue_texts', (SELECT jsonb_agg(CASE x
          WHEN 'driver_not_confirmed' THEN 'водій не підтвердив наряд'
          WHEN 'vehicle_blocked' THEN 'автобус не може вийти (статус ' || a.vstatus || CASE WHEN a.critical THEN ', відкрита критична заявка' ELSE '' END || ')'
          WHEN 'not_inspected' THEN 'автобус не пройшов передрейсовий огляд' END) FROM unnest(v_new) x),
      'candidate_vehicle', CASE WHEN v_veh.vehicle_id IS NULL THEN NULL ELSE
          jsonb_build_object('id', v_veh.vehicle_id, 'board_no', v_veh.board_no, 'needs_inspection', v_veh.needs_inspection) END,
      'candidate_driver', CASE WHEN v_drv.driver_id IS NULL THEN NULL ELSE
          jsonb_build_object('id', v_drv.driver_id, 'full_name', v_drv.full_name, 'reachable', v_drv.tg_chat_id IS NOT NULL) END,
      'dispatcher_chats', m2_dispatcher_chats());
  END LOOP;
END $$;

-- =====================================================================
--  Кнопка «Призначити» (m2:av:<наряд>:<автобус> / m2:ad:<наряд>:<водій>) — лише диспетчер
-- =====================================================================
CREATE OR REPLACE FUNCTION m2_assign(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  a record; v_role text; v_ok boolean; v_new record;
  v_vehicle int := nullif(p->>'vehicle_id','')::int;
  v_driver  int := nullif(p->>'driver_id','')::int;
BEGIN
  SELECT role INTO v_role FROM staff WHERE tg_chat_id = (p->>'chat_id')::bigint AND active;
  IF v_role IS DISTINCT FROM 'dispatcher' THEN RETURN jsonb_build_object('ok',false,'message','Призначати може лише диспетчер'); END IF;
  SELECT q.*, r.number AS route_number, r.length_km INTO a FROM assignments q JOIN routes r ON r.id = q.route_id
   WHERE q.id = (p->>'assignment_id')::int FOR UPDATE OF q;
  IF NOT FOUND OR NOT m2_live(a.status) THEN RETURN jsonb_build_object('ok',false,'message','Наряд неактуальний'); END IF;
  IF v_vehicle IS NOT NULL THEN
    SELECT EXISTS (SELECT 1 FROM m2_pick_vehicles(a.work_date, a.planned_start, a.planned_end,
             (SELECT count(*) FROM trips t WHERE t.assignment_id = a.id AND t.status = 'planned') * a.length_km,
             a.route_id, a.departure_no, 'reserve', 100) c WHERE c.vehicle_id = v_vehicle) INTO v_ok;
    IF NOT v_ok THEN RETURN jsonb_build_object('ok',false,'message','Цей автобус уже недоступний'); END IF;
    PERFORM m2_event(a.vehicle_id, 'ASSIGNMENT_VEHICLE_REMOVED', jsonb_build_object('assignment_id', a.id));
    UPDATE assignments SET vehicle_id = v_vehicle WHERE id = a.id;
    PERFORM m2_event(v_vehicle, 'ASSIGNMENT_VEHICLE_SET', jsonb_build_object('assignment_id', a.id));
  END IF;
  IF v_driver IS NOT NULL THEN
    SELECT EXISTS (SELECT 1 FROM m2_pick_drivers(a.work_date, a.planned_start, a.planned_end, a.route_id, a.departure_no,
             p, 'reserve', ARRAY[a.driver_id], 100) c WHERE c.driver_id = v_driver) INTO v_ok;
    IF NOT v_ok THEN RETURN jsonb_build_object('ok',false,'message','Цей водій уже недоступний'); END IF;
    UPDATE assignments SET driver_id = v_driver, confirmed_at = NULL, status = 'planned' WHERE id = a.id;
    PERFORM m2_event(a.vehicle_id, 'ASSIGNMENT_DRIVER_SET', jsonb_build_object('assignment_id', a.id, 'old_driver_id', a.driver_id, 'driver_id', v_driver));
  END IF;
  SELECT s.full_name, s.tg_chat_id, v.board_no INTO v_new FROM assignments x
    JOIN staff s ON s.id = x.driver_id JOIN vehicles v ON v.id = x.vehicle_id WHERE x.id = a.id;
  RETURN jsonb_build_object('ok',true,'assignment_id',a.id,'route_number',a.route_number,'departure_no',a.departure_no,
    'planned_start',m2_hhmm(a.planned_start),'board_no',v_new.board_no,'driver_name',v_new.full_name,
    'driver_chat_id',v_new.tg_chat_id,'driver_changed',v_driver IS NOT NULL,
    'old_driver_chat_id', CASE WHEN v_driver IS NOT NULL THEN (SELECT tg_chat_id FROM staff WHERE id = a.driver_id) END,
    'message', format('Призначено: №%s, водій %s — маршрут %s, вихід %s, %s', v_new.board_no, v_new.full_name,
                      a.route_number, a.departure_no, m2_hhmm(a.planned_start)));
END $$;

-- =====================================================================
--  Трекінг: позиція → positions, статус НА_ЛІНІЇ (лише з ДОПУЩЕНО), прибуття резерву
--  Вхід: {chat_id | board_no, lat, lon, ts?, source}
-- =====================================================================
CREATE OR REPLACE FUNCTION m2_ingest_position(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  v_lat float8 := (p->>'lat')::float8; v_lon float8 := (p->>'lon')::float8;
  v_ts timestamptz := coalesce(nullif(p->>'ts','')::timestamptz, now());
  v_radius float8 := m2_num(p,'terminal_radius_m',150);
  v_driver int; v_vehicle int; a record; v_pos bigint; v_status text; v_near float8;
  v_on_line boolean := false; v_arrived boolean := false; v_alert text;
BEGIN
  IF abs(extract(epoch FROM (v_ts - now()))) > 300 THEN v_ts := now(); END IF;   -- годинник пристрою «з'їхав»
  IF nullif(p->>'chat_id','') IS NOT NULL THEN
    SELECT id INTO v_driver FROM staff WHERE tg_chat_id = (p->>'chat_id')::bigint AND role = 'driver';
    IF v_driver IS NULL THEN RETURN jsonb_build_object('ok',false,'reason','not_a_driver'); END IF;
    SELECT x.* INTO a FROM assignments x WHERE x.driver_id = v_driver AND x.work_date = v_ts::date AND m2_live(x.status)
     ORDER BY (x.status = 'active') DESC, abs(extract(epoch FROM (x.planned_start - v_ts))) LIMIT 1;
    v_vehicle := a.vehicle_id;
  ELSE
    SELECT id INTO v_vehicle FROM vehicles WHERE board_no = coalesce(p->>'board_no', p->>'board_number');
    IF v_vehicle IS NULL THEN RETURN jsonb_build_object('ok',false,'reason','unknown_board'); END IF;
    SELECT x.* INTO a FROM assignments x WHERE x.vehicle_id = v_vehicle AND x.work_date = v_ts::date AND m2_live(x.status)
     ORDER BY (x.status = 'active') DESC, abs(extract(epoch FROM (x.planned_start - v_ts))) LIMIT 1;
  END IF;
  IF v_vehicle IS NULL THEN RETURN jsonb_build_object('ok',false,'reason','no_assignment_today'); END IF;

  INSERT INTO positions (vehicle_id, assignment_id, lat, lon, ts, source)
  VALUES (v_vehicle, a.id, v_lat, v_lon, v_ts, coalesce(nullif(p->>'source',''), 'telegram')) RETURNING id INTO v_pos;
  SELECT status INTO v_status FROM vehicles WHERE id = v_vehicle;

  IF a.id IS NOT NULL AND a.status <> 'active' THEN
    SELECT min(m2_dist_m(v_lat, v_lon, s.lat, s.lon)) INTO v_near FROM stops s WHERE s.route_id = a.route_id;
    IF a.replacement_lat IS NOT NULL THEN v_near := least(v_near, m2_dist_m(v_lat, v_lon, a.replacement_lat, a.replacement_lon)); END IF;
    IF v_near <= 800 THEN
      IF v_status = 'ДОПУЩЕНО' THEN
        UPDATE assignments SET status = 'active', actual_start = v_ts, confirmed_at = coalesce(confirmed_at, v_ts) WHERE id = a.id;
        PERFORM m2_set_status(v_vehicle, 'НА_ЛІНІЇ', 'ON_LINE', jsonb_build_object('assignment_id', a.id));
        v_on_line := true; v_status := 'НА_ЛІНІЇ';
      ELSIF v_status <> 'НА_ЛІНІЇ' AND NOT EXISTS (SELECT 1 FROM vehicle_events e WHERE e.vehicle_id = v_vehicle
              AND e.type = 'ALERT_NOT_ADMITTED_MOVING' AND e.ts > now() - interval '30 minutes') THEN
        v_alert := 'not_admitted_moving';
        PERFORM m2_event(v_vehicle, 'ALERT_NOT_ADMITTED_MOVING', jsonb_build_object('assignment_id', a.id, 'status', v_status));
      END IF;
    END IF;
  END IF;

  IF a.id IS NOT NULL AND a.replacement_lat IS NOT NULL AND a.replacement_arrived_at IS NULL
     AND m2_dist_m(v_lat, v_lon, a.replacement_lat, a.replacement_lon) <= greatest(v_radius, 200) THEN
    UPDATE assignments SET replacement_arrived_at = v_ts WHERE id = a.id;
    PERFORM m2_event(v_vehicle, 'REPLACEMENT_ARRIVED', jsonb_build_object('assignment_id', a.id,
      'minutes_from_signal', round(extract(epoch FROM (v_ts - a.replacement_signal_at)) / 60, 1)));
    v_arrived := true;
  END IF;

  RETURN jsonb_build_object('ok', true, 'position_id', v_pos, 'vehicle_id', v_vehicle,
    'board_no', (SELECT board_no FROM vehicles WHERE id = v_vehicle), 'assignment_id', a.id,
    'went_on_line', v_on_line, 'replacement_arrived', v_arrived,
    'minutes_from_signal', CASE WHEN v_arrived THEN round(extract(epoch FROM (v_ts - a.replacement_signal_at)) / 60, 1) END,
    'alert', v_alert, 'vehicle_status', v_status,
    'driver_chat_id', (SELECT tg_chat_id FROM staff WHERE id = a.driver_id),
    'dispatcher_chats', CASE WHEN v_alert IS NOT NULL OR v_arrived THEN m2_dispatcher_chats() END,
    'terminal_radius_m', v_radius);
END $$;

-- =====================================================================
--  Зарахування рейсів: в'їзд у зону кінцевої ПІСЛЯ протилежної кінцевої = рейс виконано.
-- =====================================================================
CREATE OR REPLACE FUNCTION m2_detect_trip(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  v_radius float8 := m2_num(p,'terminal_radius_m',150);
  pos positions%ROWTYPE; a assignments%ROWTYPE; term record; t record; v_done int; v_plan int;
BEGIN
  SELECT * INTO pos FROM positions WHERE id = (p->>'position_id')::bigint;
  IF pos.assignment_id IS NULL THEN RETURN jsonb_build_object('trip',false,'reason','no_assignment'); END IF;
  SELECT * INTO a FROM assignments WHERE id = pos.assignment_id FOR UPDATE;
  IF a.status <> 'active' THEN RETURN jsonb_build_object('trip',false,'reason','not_on_line'); END IF;
  SELECT s.id, s.name, m2_dist_m(pos.lat, pos.lon, s.lat, s.lon) AS d INTO term
    FROM stops s WHERE s.route_id = a.route_id AND s.is_terminal ORDER BY 3 LIMIT 1;
  IF term.d > v_radius THEN RETURN jsonb_build_object('trip',false,'reason','not_in_terminal_zone'); END IF;
  IF a.last_terminal_stop_id IS NULL THEN
    UPDATE assignments SET last_terminal_stop_id = term.id, last_terminal_at = pos.ts WHERE id = a.id;
    RETURN jsonb_build_object('trip',false,'reason','origin_set','terminal',term.name);
  END IF;
  IF a.last_terminal_stop_id = term.id THEN
    UPDATE assignments SET last_terminal_at = pos.ts WHERE id = a.id;
    RETURN jsonb_build_object('trip',false,'reason','dwell','terminal',term.name);
  END IF;
  SELECT * INTO t FROM trips WHERE assignment_id = a.id AND status = 'planned' ORDER BY trip_no, id LIMIT 1 FOR UPDATE;
  IF FOUND THEN
    UPDATE trips SET status = 'done', started_at = a.last_terminal_at, done_at = pos.ts, vehicle_id = pos.vehicle_id,
           from_stop_id = a.last_terminal_stop_id, to_stop_id = term.id WHERE id = t.id;
  END IF;
  UPDATE assignments SET last_terminal_stop_id = term.id, last_terminal_at = pos.ts WHERE id = a.id;
  SELECT count(*) FILTER (WHERE tr.status = 'done'), count(*) INTO v_done, v_plan
    FROM trips tr JOIN assignments x ON x.id = tr.assignment_id
   WHERE x.work_date = a.work_date AND x.route_id = a.route_id AND x.departure_no = a.departure_no;
  IF NOT EXISTS (SELECT 1 FROM trips WHERE assignment_id = a.id AND status = 'planned') THEN
    UPDATE assignments SET status = 'done', ended_at = pos.ts WHERE id = a.id;
    PERFORM m2_set_status(pos.vehicle_id, 'НА_БАЗІ', 'AT_BASE', jsonb_build_object('assignment_id', a.id, 'reason', 'all_trips_done'));
  END IF;
  PERFORM m2_event(pos.vehicle_id, 'TRIP_DONE', jsonb_build_object('assignment_id', a.id, 'trip_no', t.trip_no, 'terminal', term.name));
  RETURN jsonb_build_object('trip', true, 'trip_no', t.trip_no, 'terminal', term.name, 'done', v_done, 'planned', v_plan,
    'board_no', (SELECT board_no FROM vehicles WHERE id = pos.vehicle_id),
    'driver_chat_id', (SELECT tg_chat_id FROM staff WHERE id = a.driver_id),
    'finished', NOT EXISTS (SELECT 1 FROM trips WHERE assignment_id = a.id AND status = 'planned'));
END $$;

-- =====================================================================
--  Заміна автобуса, крок 1: кандидати. Вхід — тіло /webhook/m2/vehicle-pulled {vehicle_id, ticket_id, lat, lon}
-- =====================================================================
CREATE OR REPLACE FUNCTION m2_replacement_candidates(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  v_vehicle int := nullif(p->>'vehicle_id','')::int;
  a record; prev record; v_cands jsonb; v_drv record; v_km numeric;
  v_lat float8 := nullif(p->>'lat','')::float8; v_lon float8 := nullif(p->>'lon','')::float8; v_src text := 'signal';
  v_dlat float8 := m2_num(p,'depot_lat',49.8165); v_dlon float8 := m2_num(p,'depot_lon',23.9620);
BEGIN
  IF v_vehicle IS NULL THEN SELECT id INTO v_vehicle FROM vehicles WHERE board_no = coalesce(p->>'board_no', p->>'board_number'); END IF;
  IF v_vehicle IS NULL THEN RETURN jsonb_build_object('ok',false,'reason','unknown_vehicle','dispatcher_chats',m2_dispatcher_chats()); END IF;

  SELECT x.*, r.number AS route_number, r.name AS route_name, r.length_km, v.board_no,
         s.full_name AS driver_name, s.tg_chat_id AS driver_chat INTO a
    FROM assignments x JOIN routes r ON r.id = x.route_id JOIN vehicles v ON v.id = x.vehicle_id
    LEFT JOIN staff s ON s.id = x.driver_id
   WHERE x.vehicle_id = v_vehicle AND x.work_date = CURRENT_DATE AND m2_live(x.status)
   ORDER BY (x.status = 'active') DESC, x.planned_start LIMIT 1;
  IF NOT FOUND THEN
    SELECT n.id AS new_id, nv.board_no AS new_board INTO prev
      FROM assignments o JOIN assignments n ON n.id = o.replaced_by JOIN vehicles nv ON nv.id = n.vehicle_id
     WHERE o.vehicle_id = v_vehicle AND o.work_date = CURRENT_DATE AND o.status = 'replaced'
     ORDER BY n.id DESC LIMIT 1;
    IF FOUND THEN
      RETURN jsonb_build_object('ok',false,'reason','already_replaced','replacement_assignment_id',prev.new_id,'replacement_board',prev.new_board);
    END IF;
    RETURN jsonb_build_object('ok',false,'reason','no_active_assignment',
      'board_no',(SELECT board_no FROM vehicles WHERE id = v_vehicle),'dispatcher_chats',m2_dispatcher_chats());
  END IF;

  IF v_lat IS NULL OR v_lon IS NULL THEN
    SELECT lat, lon INTO v_lat, v_lon FROM positions WHERE vehicle_id = v_vehicle AND ts > now() - interval '30 minutes'
     ORDER BY ts DESC LIMIT 1;
    v_src := 'last_position';
    IF v_lat IS NULL THEN
      SELECT lat, lon INTO v_lat, v_lon FROM stops WHERE route_id = a.route_id ORDER BY seq LIMIT 1; v_src := 'route_start';
    END IF;
  END IF;

  v_km := (SELECT count(*) FROM trips t WHERE t.assignment_id = a.id AND t.status = 'planned') * a.length_km + 15;
  SELECT coalesce(jsonb_agg(jsonb_build_object('vehicle_id', c.vehicle_id, 'board_no', c.board_no,
           'needs_inspection', c.needs_inspection, 'km_to_service', c.km_to_service,
           'origin_lat', coalesce(c.base_lat, v_dlat), 'origin_lon', coalesce(c.base_lon, v_dlon),
           'origin', CASE WHEN c.base_lat IS NULL THEN 'депо' ELSE 'резервна стоянка' END)), '[]'::jsonb)
    INTO v_cands FROM m2_pick_vehicles(CURRENT_DATE, now(), a.planned_end, v_km, a.route_id, a.departure_no, 'reserve', 5) c;
  SELECT * INTO v_drv FROM m2_pick_drivers(CURRENT_DATE, now(), a.planned_end, a.route_id, a.departure_no, p, 'reserve',
                                           ARRAY[coalesce(a.driver_id, 0)], 1);

  RETURN jsonb_build_object('ok', jsonb_array_length(v_cands) > 0 AND v_drv.driver_id IS NOT NULL,
    'reason', CASE WHEN jsonb_array_length(v_cands) = 0 THEN 'no_reserve_vehicle' WHEN v_drv.driver_id IS NULL THEN 'no_reserve_driver' END,
    'old', jsonb_build_object('assignment_id', a.id, 'vehicle_id', v_vehicle, 'board_no', a.board_no,
             'route_id', a.route_id, 'route_number', a.route_number, 'route_name', a.route_name, 'departure_no', a.departure_no,
             'driver_name', a.driver_name, 'driver_chat_id', a.driver_chat),
    'point', jsonb_build_object('lat', v_lat, 'lon', v_lon, 'source', v_src,
             'nearest_stop', (SELECT name FROM stops s WHERE s.route_id = a.route_id ORDER BY m2_dist_m(v_lat, v_lon, s.lat, s.lon) LIMIT 1)),
    'candidates', v_cands,
    'driver', CASE WHEN v_drv.driver_id IS NULL THEN NULL ELSE
              jsonb_build_object('driver_id', v_drv.driver_id, 'full_name', v_drv.full_name, 'tg_chat_id', v_drv.tg_chat_id) END,
    'penalty_sec', m2_num(p,'inspection_penalty_min',15) * 60,
    'ors_base_url', cfg('m2.ors_base_url', 'https://api.openrouteservice.org'),
    'dispatcher_chats', m2_dispatcher_chats());
END $$;

-- =====================================================================
--  Заміна автобуса, крок 2: застосувати (одна транзакція).
--  Старий наряд → replaced (+ replaced_by = новий), новий наряд confirmed (рішення диспетчерської),
--  невиконані рейси — на резерв; перерваний рейс зарахується резерву на найближчій кінцевій.
-- =====================================================================
CREATE OR REPLACE FUNCTION m2_apply_replacement(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  o record; v_new int; v_moved int; nv record; nd record;
  v_eta int := coalesce(nullif(p->>'eta_sec','')::int, 900);
  v_sig timestamptz := coalesce(nullif(p->>'signal_at','')::timestamptz, now());
BEGIN
  SELECT x.*, r.number AS route_number, r.name AS route_name, ov.board_no AS old_board, s.tg_chat_id AS old_driver_chat INTO o
    FROM assignments x JOIN routes r ON r.id = x.route_id JOIN vehicles ov ON ov.id = x.vehicle_id
    LEFT JOIN staff s ON s.id = x.driver_id
   WHERE x.id = (p->>'old_assignment_id')::int FOR UPDATE OF x;
  IF NOT FOUND OR NOT m2_live(o.status) THEN RETURN jsonb_build_object('ok',false,'reason','assignment_not_live'); END IF;

  UPDATE assignments SET status = 'replaced', ended_at = now() WHERE id = o.id;
  INSERT INTO assignments (work_date, route_id, departure_no, vehicle_id, driver_id, planned_start, planned_end, status,
                           last_terminal_stop_id, last_terminal_at, replacement_ticket_id, replacement_signal_at,
                           replacement_eta_sec, replacement_lat, replacement_lon, precheck_at, precheck_late_at)
  VALUES (o.work_date, o.route_id, o.departure_no, (p->>'vehicle_id')::int, (p->>'driver_id')::int,
          now() + make_interval(secs => v_eta), greatest(o.planned_end, now() + make_interval(secs => v_eta) + interval '30 minutes'),
          'confirmed', o.last_terminal_stop_id, o.last_terminal_at, nullif(p->>'ticket_id','')::int, v_sig, v_eta,
          (p->>'lat')::float8, (p->>'lon')::float8, now(), now())
  RETURNING id INTO v_new;
  UPDATE assignments SET replaced_by = v_new WHERE id = o.id;
  UPDATE trips SET assignment_id = v_new WHERE assignment_id = o.id AND status = 'planned';
  GET DIAGNOSTICS v_moved = ROW_COUNT;

  SELECT id, board_no INTO nv FROM vehicles WHERE id = (p->>'vehicle_id')::int;
  SELECT id, full_name, tg_chat_id INTO nd FROM staff WHERE id = (p->>'driver_id')::int;
  PERFORM m2_event(o.vehicle_id, 'REPLACED', jsonb_build_object('assignment_id', o.id, 'by_vehicle', nv.board_no, 'ticket_id', p->'ticket_id'));
  PERFORM m2_event(nv.id, 'REPLACEMENT_ASSIGNED', jsonb_build_object('assignment_id', v_new, 'replaces', o.old_board,
    'eta_sec', v_eta, 'eta_source', p->>'eta_source', 'decision_sec', round(extract(epoch FROM (now() - v_sig))::numeric, 1)));

  RETURN jsonb_build_object('ok', true, 'assignment_id', v_new, 'old_assignment_id', o.id,
    'route_id', o.route_id, 'route_number', o.route_number, 'route_name', o.route_name, 'departure_no', o.departure_no,
    'old_board', o.old_board, 'old_vehicle_id', o.vehicle_id, 'new_board', nv.board_no, 'new_vehicle_id', nv.id,
    'driver_id', nd.id, 'driver_name', nd.full_name, 'driver_chat_id', nd.tg_chat_id, 'old_driver_chat_id', o.old_driver_chat,
    'eta_min', ceil(v_eta / 60.0)::int, 'expected_arrival', m2_hhmm(now() + make_interval(secs => v_eta)),
    'expected_arrival_at', now() + make_interval(secs => v_eta), 'trips_moved', v_moved,
    'decision_sec', round(extract(epoch FROM (now() - v_sig))::numeric, 1), 'dispatcher_chats', m2_dispatcher_chats());
END $$;

-- =====================================================================
--  Автобус готовий після ремонту (/webhook/m2/vehicle-ready) → ГОТОВИЙ, знову в резерві
-- =====================================================================
CREATE OR REPLACE FUNCTION m2_vehicle_ready(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE v record; v_changed boolean;
BEGIN
  SELECT * INTO v FROM vehicles WHERE id = nullif(p->>'vehicle_id','')::int
     OR board_no = coalesce(p->>'board_no', p->>'board_number') LIMIT 1;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok',false,'reason','unknown_vehicle'); END IF;
  IF v.status = 'НА_ЛІНІЇ' THEN RETURN jsonb_build_object('ok',false,'reason','vehicle_on_line','board_no',v.board_no); END IF;
  IF EXISTS (SELECT 1 FROM v_open_critical oc WHERE oc.vehicle_id = v.id AND oc.ticket_id IS DISTINCT FROM nullif(p->>'ticket_id','')::int) THEN
    RETURN jsonb_build_object('ok',false,'reason','other_critical_ticket_open','board_no',v.board_no,'dispatcher_chats',m2_dispatcher_chats());
  END IF;
  v_changed := m2_set_status(v.id, 'ГОТОВИЙ', 'READY', jsonb_build_object('ticket_id', p->'ticket_id'));
  RETURN jsonb_build_object('ok', true, 'changed', v_changed, 'vehicle_id', v.id, 'board_no', v.board_no,
    'repair_hours', (SELECT round(extract(epoch FROM (now() - max(e.ts))) / 3600.0, 1) FROM vehicle_events e
                      WHERE e.vehicle_id = v.id AND e.ts > now() - interval '30 days'
                        AND (e.type IN ('PULLED','IN_REPAIR') OR e.payload->>'to' IN ('ЗНЯТО_З_ЛІНІЇ','У_РЕМОНТІ'))),
    'dispatcher_chats', m2_dispatcher_chats());
END $$;

-- =====================================================================
--  Закриття: наряди, що закінчились > 90 хв тому → done (або missed, якщо не виходили),
--  невиконані рейси → missed, автобус, що лишився НА_ЛІНІЇ, → НА_БАЗІ.
-- =====================================================================
CREATE OR REPLACE FUNCTION m2_close_stale(p jsonb DEFAULT '{}'::jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a record; n int := 0;
BEGIN
  FOR a IN SELECT * FROM assignments WHERE m2_live(status) AND planned_end < now() - interval '90 minutes' FOR UPDATE LOOP
    UPDATE assignments SET status = CASE WHEN status = 'active' THEN 'done' ELSE 'missed' END,
           ended_at = coalesce(ended_at, planned_end) WHERE id = a.id;
    UPDATE trips SET status = 'missed' WHERE assignment_id = a.id AND status = 'planned';
    IF a.status = 'active' THEN
      PERFORM m2_set_status(a.vehicle_id, 'НА_БАЗІ', 'AT_BASE', jsonb_build_object('assignment_id', a.id, 'reason', 'day_closed'));
    END IF;
    n := n + 1;
  END LOOP;
  RETURN jsonb_build_object('closed', n);
END $$;

-- =====================================================================
--  Тестова команда /role driver|dispatcher (app_config m2.test_mode = true):
--  один Telegram-акаунт по черзі — резервний водій або диспетчер.
-- =====================================================================
CREATE OR REPLACE FUNCTION m2_test_role(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE v_chat bigint := (p->>'chat_id')::bigint; v_target int;
BEGIN
  IF cfg('m2.test_mode', 'false') <> 'true' THEN
    RETURN jsonb_build_object('ok',false,'message','Команда вимкнена (app_config m2.test_mode)');
  END IF;
  IF p->>'role' = 'driver' THEN
    SELECT id INTO v_target FROM staff WHERE role = 'driver' AND is_reserve AND active ORDER BY id LIMIT 1;
  ELSIF p->>'role' = 'dispatcher' THEN
    SELECT id INTO v_target FROM staff WHERE role = 'dispatcher' AND active ORDER BY id LIMIT 1;
  ELSE
    RETURN jsonb_build_object('ok',false,'message','Використання: /role driver або /role dispatcher');
  END IF;
  IF v_target IS NULL THEN RETURN jsonb_build_object('ok',false,'message','Немає відповідного запису в staff'); END IF;
  UPDATE staff SET tg_chat_id = NULL WHERE tg_chat_id = v_chat;
  UPDATE staff SET tg_chat_id = v_chat WHERE id = v_target;
  RETURN jsonb_build_object('ok',true,'message','Тепер ви: ' || (SELECT full_name || ' (' || role || ')' FROM staff WHERE id = v_target));
END $$;

-- «Мій наряд» (/naryad)
CREATE OR REPLACE FUNCTION m2_my_assignments(p jsonb) RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT jsonb_build_object('items', coalesce(jsonb_agg(jsonb_build_object(
           'assignment_id', a.id, 'date', a.work_date, 'route_number', r.number, 'route_name', r.name,
           'departure_no', a.departure_no, 'board_no', v.board_no, 'status', a.status,
           'planned_start', m2_hhmm(a.planned_start), 'planned_end', m2_hhmm(a.planned_end),
           'confirmed', a.confirmed_at IS NOT NULL OR a.status IN ('confirmed','active')) ORDER BY a.planned_start), '[]'::jsonb))
  FROM assignments a JOIN staff s ON s.id = a.driver_id JOIN routes r ON r.id = a.route_id JOIN vehicles v ON v.id = a.vehicle_id
  WHERE s.tg_chat_id = (p->>'chat_id')::bigint AND a.work_date BETWEEN CURRENT_DATE AND CURRENT_DATE + 1 AND m2_live(a.status)
$$;

-- Маршрути із зупинками (для симулятора)
CREATE OR REPLACE FUNCTION m2_routes_geo() RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT coalesce(jsonb_object_agg(r.number, (SELECT jsonb_agg(jsonb_build_object('seq', s.seq, 'name', s.name, 'lat', s.lat, 'lon', s.lon) ORDER BY s.seq)
                                              FROM stops s WHERE s.route_id = r.id)), '{}'::jsonb)
  FROM routes r WHERE EXISTS (SELECT 1 FROM stops s WHERE s.route_id = r.id)
$$;

-- =====================================================================
--  Представлення для дашборду (Grafana)
-- =====================================================================
CREATE OR REPLACE VIEW v_m2_trips_daily AS
SELECT a.work_date, a.work_date::timestamptz AS day_ts, r.number AS route_number,
       count(*) AS planned,
       count(*) FILTER (WHERE t.status = 'done')   AS done,
       count(*) FILTER (WHERE t.status = 'missed') AS missed,
       round(100.0 * count(*) FILTER (WHERE t.status = 'done') / nullif(count(*), 0), 1) AS done_pct
FROM trips t JOIN assignments a ON a.id = t.assignment_id JOIN routes r ON r.id = a.route_id
GROUP BY a.work_date, r.number;

CREATE OR REPLACE VIEW v_m2_trips_today AS
SELECT r.number AS route_number, r.name AS route_name,
       count(*) AS planned_day,
       count(*) FILTER (WHERE coalesce(t.planned_end, t.planned_at) <= now()) AS planned_by_now,
       count(*) FILTER (WHERE t.status = 'done') AS done,
       least(100, round(100.0 * count(*) FILTER (WHERE t.status = 'done')
             / nullif(count(*) FILTER (WHERE coalesce(t.planned_end, t.planned_at) <= now()), 0), 1)) AS done_pct_by_now
FROM trips t JOIN assignments a ON a.id = t.assignment_id JOIN routes r ON r.id = a.route_id
WHERE a.work_date = CURRENT_DATE
GROUP BY r.number, r.name;

CREATE OR REPLACE VIEW v_m2_last_positions AS
SELECT DISTINCT ON (p.vehicle_id)
       p.vehicle_id, v.board_no, v.status AS vehicle_status, r.number AS route_number, a.departure_no,
       s.full_name AS driver_name, p.lat, p.lon, p.ts, round(extract(epoch FROM (now() - p.ts)) / 60.0, 1) AS age_min
FROM positions p JOIN vehicles v ON v.id = p.vehicle_id
LEFT JOIN assignments a ON a.id = p.assignment_id LEFT JOIN routes r ON r.id = a.route_id LEFT JOIN staff s ON s.id = a.driver_id
WHERE p.ts > now() - interval '15 minutes'
ORDER BY p.vehicle_id, p.ts DESC;

CREATE OR REPLACE VIEW v_m2_stops_map AS
SELECT s.id, r.number AS route_number, s.seq, s.name, s.lat, s.lon, s.is_terminal FROM stops s JOIN routes r ON r.id = s.route_id;

CREATE OR REPLACE VIEW v_m2_replacements AS
SELECT n.id AS assignment_id, n.work_date, r.number AS route_number, n.departure_no,
       ov.board_no AS old_board, nv.board_no AS new_board, n.replacement_ticket_id AS ticket_id,
       n.replacement_signal_at AS signal_at, n.created_at AS assigned_at,
       round(extract(epoch FROM (n.created_at - n.replacement_signal_at))::numeric, 1) AS decision_sec,
       round(n.replacement_eta_sec / 60.0, 1) AS eta_min, n.replacement_arrived_at AS arrived_at,
       round(extract(epoch FROM (n.replacement_arrived_at - n.replacement_signal_at)) / 60.0, 1) AS replacement_min
FROM assignments o JOIN assignments n ON n.id = o.replaced_by
JOIN vehicles ov ON ov.id = o.vehicle_id JOIN vehicles nv ON nv.id = n.vehicle_id JOIN routes r ON r.id = n.route_id;

CREATE OR REPLACE VIEW v_m2_kpi AS
SELECT
  (SELECT least(100, round(100.0 * count(*) FILTER (WHERE t.status = 'done')
          / nullif(count(*) FILTER (WHERE coalesce(t.planned_end, t.planned_at) <= now()), 0), 1))
     FROM trips t JOIN assignments a ON a.id = t.assignment_id WHERE a.work_date = CURRENT_DATE) AS trips_done_pct_today,
  (SELECT round(100.0 * count(*) FILTER (WHERE t.status = 'done') / nullif(count(*), 0), 1)
     FROM trips t JOIN assignments a ON a.id = t.assignment_id
    WHERE a.work_date BETWEEN CURRENT_DATE - 30 AND CURRENT_DATE - 1) AS trips_done_pct_30d,
  (SELECT round(avg(replacement_min), 1) FROM v_m2_replacements WHERE work_date > CURRENT_DATE - 30) AS avg_replacement_min_30d,
  (SELECT round(avg(decision_sec), 1)    FROM v_m2_replacements WHERE work_date > CURRENT_DATE - 30) AS avg_decision_sec_30d,
  (SELECT count(*) FROM vehicles WHERE status = 'НА_ЛІНІЇ') AS on_line_now,
  (SELECT count(*) FROM assignments WHERE work_date = CURRENT_DATE + 1 AND m2_live(status)) AS roster_tomorrow;
