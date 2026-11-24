-- =====================================================================
--  002 · М4 «Пасажири»
--  Лише ДОПОВНЮЄ спільну схему. Потребує 001_m2_dispatch.sql (app_config, cfg(), m2_dispatcher_chats()).
--  Категорії й терміновість — коди схеми команди: DEFECT/SAFETY/LOST_ITEM/THANKS/OTHER, high/normal.
--  Пасажирів не ідентифікуємо: зберігаємо лише chat_id для відповіді. Ідемпотентна.
-- =====================================================================

INSERT INTO app_config (key, value, module, description) VALUES
  ('m4.rate_limit_per_hour', '5',  'm4', 'Звернень з одного чату за годину'),
  ('m4.session_hours',       '3',  'm4', 'Скільки годин діє сканування QR (сесія пасажира)'),
  ('m4.default_channel',     '',   'm4', 'Канал для повідомлень, якщо в routes.tg_channel порожньо (@канал або -100…)'),
  ('m4.gemini_base_url', 'https://generativelanguage.googleapis.com', 'm4', 'Gemini API (ключ — credential «LBP Gemini M4»)'),
  ('m4.gemini_model', 'gemini-3.5-flash-lite', 'm4', 'Модель класифікації; якщо точність < 17/20 — gemini-3.6-flash'),
  ('m4.lost_found_office', 'бюро знахідок АТП (вул. Авіаційна)', 'm4', 'Куди передають знайдені речі')
ON CONFLICT (key) DO NOTHING;

-- ---------- Нові колонки (лише додаємо) ----------
ALTER TABLE passenger_reports ADD COLUMN IF NOT EXISTS assignment_id INT REFERENCES assignments(id);
ALTER TABLE passenger_reports ADD COLUMN IF NOT EXISTS message_type  TEXT;      -- text / voice / photo
ALTER TABLE passenger_reports ADD COLUMN IF NOT EXISTS file_id       TEXT;      -- Telegram file_id (голос/фото)
ALTER TABLE passenger_reports ADD COLUMN IF NOT EXISTS summary       TEXT;      -- коротко від ШІ
CREATE INDEX IF NOT EXISTS ix_preports_chat_time ON passenger_reports (chat_id, created_at DESC);

ALTER TABLE lost_items ADD COLUMN IF NOT EXISTS created_at  TIMESTAMPTZ NOT NULL DEFAULT now();
ALTER TABLE lost_items ADD COLUMN IF NOT EXISTS resolved_at TIMESTAMPTZ;

-- ---------- Нові таблиці М4 ----------
CREATE TABLE IF NOT EXISTS passenger_sessions (          -- у якому автобусі пасажир (після QR)
  chat_id     BIGINT PRIMARY KEY,
  vehicle_id  INT NOT NULL REFERENCES vehicles(id),
  hint        TEXT,                                       -- категорія, обрана кнопкою (підказка для ШІ)
  started_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at  TIMESTAMPTZ NOT NULL
);
CREATE TABLE IF NOT EXISTS driver_feedback (             -- рейтинг водія
  id          SERIAL PRIMARY KEY,
  driver_id   INT NOT NULL REFERENCES staff(id),
  report_id   INT REFERENCES passenger_reports(id),
  kind        TEXT NOT NULL CHECK (kind IN ('THANKS','SAFETY')),
  delta       INT NOT NULL,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS m4_channel_posts (            -- ідемпотентність публікацій у канал
  event_id    TEXT PRIMARY KEY,
  route_id    INT REFERENCES routes(id),
  channel     TEXT,
  posted_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS m4_prompts (                  -- промпт і JSON-схема з prompts/m4_classification.md
  name        TEXT PRIMARY KEY,
  content     TEXT NOT NULL,
  schema      JSONB NOT NULL,
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Подія М4 в журнал
CREATE OR REPLACE FUNCTION m4_event(p_vehicle int, p_type text, p_payload jsonb DEFAULT '{}'::jsonb)
RETURNS void LANGUAGE sql AS $$
  INSERT INTO vehicle_events (vehicle_id, module, type, payload) VALUES (p_vehicle, 'm4', p_type, coalesce(p_payload, '{}'::jsonb))
$$;

-- «Керівнику»: керівники з Telegram, інакше — диспетчери
CREATE OR REPLACE FUNCTION m4_manager_chats() RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT CASE WHEN EXISTS (SELECT 1 FROM staff WHERE role = 'manager' AND active AND tg_chat_id IS NOT NULL)
    THEN (SELECT jsonb_agg(tg_chat_id) FROM staff WHERE role = 'manager' AND active AND tg_chat_id IS NOT NULL)
    ELSE m2_dispatcher_chats() END
$$;

-- QR → /start bus_204
CREATE OR REPLACE FUNCTION m4_start_session(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE v record; c record; r record;
BEGIN
  SELECT * INTO v FROM vehicles WHERE board_no = coalesce(p->>'board_no', p->>'board_number');
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'reason', 'unknown_board'); END IF;
  INSERT INTO passenger_sessions (chat_id, vehicle_id, expires_at)
  VALUES ((p->>'chat_id')::bigint, v.id, now() + make_interval(hours => cfg('m4.session_hours', '3')::int))
  ON CONFLICT (chat_id) DO UPDATE SET vehicle_id = EXCLUDED.vehicle_id, hint = NULL, started_at = now(), expires_at = EXCLUDED.expires_at;
  SELECT * INTO c FROM v_current_assignment WHERE vehicle_id = v.id;
  SELECT * INTO r FROM routes WHERE id = c.route_id;
  RETURN jsonb_build_object('ok', true, 'board_no', v.board_no, 'on_route', c.assignment_id IS NOT NULL,
                            'route_number', c.route_number, 'route_name', r.name);
END $$;

CREATE OR REPLACE FUNCTION m4_set_hint(p jsonb) RETURNS jsonb LANGUAGE sql AS $$
  WITH u AS (UPDATE passenger_sessions SET hint = p->>'hint', expires_at = greatest(expires_at, now() + interval '30 minutes')
             WHERE chat_id = (p->>'chat_id')::bigint AND expires_at > now() RETURNING vehicle_id)
  SELECT jsonb_build_object('ok', EXISTS (SELECT 1 FROM u))
$$;

-- Перед класифікацією: сесія + ліміт; заодно контекст для ШІ
CREATE OR REPLACE FUNCTION m4_check(p jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE s record; n int; lim int := coalesce(nullif(p->>'limit_per_hour','')::int, cfg('m4.rate_limit_per_hour','5')::int);
BEGIN
  SELECT ps.*, v.board_no INTO s FROM passenger_sessions ps JOIN vehicles v ON v.id = ps.vehicle_id
   WHERE ps.chat_id = (p->>'chat_id')::bigint AND ps.expires_at > now();
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'reason', 'no_session'); END IF;
  SELECT count(*) INTO n FROM passenger_reports WHERE chat_id = (p->>'chat_id')::bigint AND created_at > now() - interval '1 hour';
  IF n >= lim THEN RETURN jsonb_build_object('ok', false, 'reason', 'rate_limited', 'limit', lim); END IF;
  RETURN jsonb_build_object('ok', true, 'board_no', s.board_no, 'hint', s.hint,
    'route_number', (SELECT route_number FROM v_current_assignment WHERE vehicle_id = s.vehicle_id),
    'gemini_base_url', cfg('m4.gemini_base_url', 'https://generativelanguage.googleapis.com'),
    'gemini_model', cfg('m4.gemini_model', 'gemini-3.5-flash-lite'));
END $$;

-- =====================================================================
--  Зберегти звернення + дії в БД за категорією.
--  Вхід: {chat_id, message_type, text, file_id, ai:{category, summary, urgency, item_description, node, transcript}}
-- =====================================================================
CREATE OR REPLACE FUNCTION m4_save_report(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  s record; c record; ai jsonb := coalesce(p->'ai', '{}'::jsonb);
  v_cat text := CASE WHEN ai->>'category' IN ('DEFECT','SAFETY','LOST_ITEM','THANKS','OTHER') THEN ai->>'category' ELSE 'OTHER' END;
  v_urg text := CASE WHEN ai->>'urgency' = 'high' THEN 'high' ELSE 'normal' END;
  v_text text; v_rep int; v_lost int; v_route record;
BEGIN
  SELECT * INTO s FROM passenger_sessions WHERE chat_id = (p->>'chat_id')::bigint AND expires_at > now();
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'reason', 'no_session'); END IF;
  SELECT * INTO c FROM v_current_assignment WHERE vehicle_id = s.vehicle_id;
  SELECT * INTO v_route FROM routes WHERE id = c.route_id;
  v_text := coalesce(nullif(p->>'text',''), nullif(ai->>'transcript',''), '[' || coalesce(p->>'message_type','повідомлення') || ']');

  INSERT INTO passenger_reports (vehicle_id, route_id, driver_id, assignment_id, chat_id, text, category, urgency,
                                 ai_result, message_type, file_id, summary)
  VALUES (s.vehicle_id, c.route_id, c.driver_id, c.assignment_id, s.chat_id, v_text, v_cat, v_urg,
          ai, coalesce(nullif(p->>'message_type',''), 'text'), nullif(p->>'file_id',''), left(ai->>'summary', 300))
  RETURNING id INTO v_rep;

  IF v_cat = 'SAFETY' AND c.driver_id IS NOT NULL THEN
    INSERT INTO driver_feedback (driver_id, report_id, kind, delta) VALUES (c.driver_id, v_rep, 'SAFETY', CASE WHEN v_urg = 'high' THEN -3 ELSE -1 END);
  ELSIF v_cat = 'THANKS' AND c.driver_id IS NOT NULL THEN
    INSERT INTO driver_feedback (driver_id, report_id, kind, delta) VALUES (c.driver_id, v_rep, 'THANKS', 1);
  ELSIF v_cat = 'LOST_ITEM' THEN
    INSERT INTO lost_items (report_id, description) VALUES (v_rep, coalesce(nullif(ai->>'item_description',''), ai->>'summary', v_text))
    RETURNING id INTO v_lost;
  END IF;
  UPDATE passenger_sessions SET hint = NULL WHERE chat_id = s.chat_id;
  PERFORM m4_event(s.vehicle_id, 'PASSENGER_REPORT', jsonb_build_object('report_id', v_rep, 'category', v_cat, 'urgency', v_urg));

  RETURN jsonb_build_object('ok', true, 'report_id', v_rep, 'category', v_cat, 'urgency', v_urg,
    'summary', coalesce(ai->>'summary', v_text), 'node', ai->>'node', 'text', v_text,
    'vehicle_id', s.vehicle_id, 'board_no', (SELECT board_no FROM vehicles WHERE id = s.vehicle_id),
    'route_number', c.route_number, 'route_name', v_route.name,
    'driver_id', c.driver_id, 'driver_name', c.driver_name, 'driver_chat_id', c.driver_chat_id,
    'lost_item_id', v_lost, 'item_description', coalesce(nullif(ai->>'item_description',''), ai->>'summary', v_text),
    'message_type', coalesce(nullif(p->>'message_type',''), 'text'), 'file_id', nullif(p->>'file_id',''),
    'reporter_chat_id', s.chat_id,
    'manager_chats', m4_manager_chats(), 'dispatcher_chats', m2_dispatcher_chats());
END $$;

-- Відповідь М3 на /webhook/m3/defect → прив'язати заявку до звернення
CREATE OR REPLACE FUNCTION m4_link_ticket(p jsonb) RETURNS jsonb LANGUAGE sql AS $$
  WITH u AS (UPDATE passenger_reports SET ticket_id = nullif(p->>'ticket_id','')::int
             WHERE id = (p->>'report_id')::int AND EXISTS (SELECT 1 FROM tickets WHERE id = nullif(p->>'ticket_id','')::int)
             RETURNING id)
  SELECT jsonb_build_object('linked', EXISTS (SELECT 1 FROM u))
$$;

-- Кнопки водія «Знайшов / Не знайшов» (бот персоналу, m4:lf:<id>:1|0)
CREATE OR REPLACE FUNCTION m4_lost_answer(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE li record; v_role text; v_found boolean := (p->>'found')::boolean;
BEGIN
  SELECT l.*, r.chat_id AS passenger_chat, r.vehicle_id, v.board_no, d.tg_chat_id AS driver_chat INTO li
    FROM lost_items l JOIN passenger_reports r ON r.id = l.report_id JOIN vehicles v ON v.id = r.vehicle_id
    LEFT JOIN staff d ON d.id = r.driver_id
   WHERE l.id = (p->>'lost_item_id')::int FOR UPDATE OF l;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'message', 'Запис не знайдено'); END IF;
  SELECT role INTO v_role FROM staff WHERE tg_chat_id = (p->>'chat_id')::bigint AND active;
  IF li.driver_chat IS DISTINCT FROM (p->>'chat_id')::bigint AND v_role IS DISTINCT FROM 'dispatcher' THEN
    RETURN jsonb_build_object('ok', false, 'message', 'Це повідомлення для водія цього автобуса');
  END IF;
  IF li.status <> 'searching' THEN RETURN jsonb_build_object('ok', false, 'message', 'Відповідь уже надано: ' || li.status); END IF;
  UPDATE lost_items SET status = CASE WHEN v_found THEN 'found' ELSE 'not_found' END, resolved_at = now() WHERE id = li.id;
  PERFORM m4_event(li.vehicle_id, CASE WHEN v_found THEN 'LOST_ITEM_FOUND' ELSE 'LOST_ITEM_NOT_FOUND' END, jsonb_build_object('lost_item_id', li.id));
  RETURN jsonb_build_object('ok', true, 'found', v_found, 'lost_item_id', li.id, 'report_id', li.report_id,
    'description', li.description, 'board_no', li.board_no, 'passenger_chat_id', li.passenger_chat,
    'office', cfg('m4.lost_found_office', 'бюро знахідок АТП'),
    'message', CASE WHEN v_found THEN '✅ Дякуємо! Пасажира повідомлено.' ELSE 'Зрозуміло, пасажира повідомлено.' END);
END $$;

-- =====================================================================
--  Подія від М2 /webhook/m4/route-change → що публікувати і кому.
--  Базові поля контракту: {route_id, vehicle_id (знятий), eta_min, text};
--  розширення від М2: event_id, new_vehicle_id, old_board_no, new_board_no, expected_arrival, nearest_stop.
-- =====================================================================
CREATE OR REPLACE FUNCTION m4_route_change(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE r record; v_event text := coalesce(nullif(p->>'event_id',''), md5(p::text)); v_chan text;
  v_old int := nullif(p->>'vehicle_id','')::int;
BEGIN
  SELECT * INTO r FROM routes WHERE id = nullif(p->>'route_id','')::int;
  v_chan := coalesce(nullif(r.tg_channel,''), nullif(cfg('m4.default_channel',''),''));
  INSERT INTO m4_channel_posts (event_id, route_id, channel) VALUES (v_event, r.id, v_chan) ON CONFLICT (event_id) DO NOTHING;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', true, 'duplicate', true); END IF;
  IF v_old IS NOT NULL THEN PERFORM m4_event(v_old, 'PASSENGERS_NOTIFIED', jsonb_build_object('event_id', v_event, 'channel', v_chan)); END IF;
  RETURN jsonb_build_object('ok', true, 'duplicate', false, 'channel', v_chan,
    'text', coalesce(nullif(p->>'text',''), format('Зміна на маршруті %s: резервний автобус буде через %s хв.', r.number, p->>'eta_min')),
    'passenger_chats', (SELECT coalesce(jsonb_agg(chat_id), '[]'::jsonb) FROM passenger_sessions
                         WHERE vehicle_id = v_old AND started_at > now() - interval '2 hours'));
END $$;

-- Дайджест керівнику (щодня)
CREATE OR REPLACE FUNCTION m4_digest(p jsonb DEFAULT '{}'::jsonb) RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT jsonb_build_object('date', CURRENT_DATE,
    'by_category', (SELECT coalesce(jsonb_object_agg(category, n), '{}'::jsonb) FROM
                     (SELECT category, count(*) n FROM passenger_reports WHERE created_at >= CURRENT_DATE::timestamptz GROUP BY 1) x),
    'safety', (SELECT coalesce(jsonb_agg(jsonb_build_object('board', v.board_no, 'route', ro.number, 'driver', s.full_name,
                 'summary', coalesce(r.summary, r.text), 'urgency', r.urgency, 'time', m2_hhmm(r.created_at)) ORDER BY r.created_at), '[]'::jsonb)
               FROM passenger_reports r JOIN vehicles v ON v.id = r.vehicle_id
               LEFT JOIN routes ro ON ro.id = r.route_id LEFT JOIN staff s ON s.id = r.driver_id
               WHERE r.category = 'SAFETY' AND r.created_at >= CURRENT_DATE::timestamptz),
    'lost_open', (SELECT count(*) FROM lost_items WHERE status = 'searching'),
    'manager_chats', m4_manager_chats())
$$;

-- =====================================================================
--  Представлення для дашборду М4
-- =====================================================================
CREATE OR REPLACE FUNCTION m4_category_ua(c text) RETURNS text LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE c WHEN 'DEFECT' THEN 'несправність' WHEN 'SAFETY' THEN 'безпека' WHEN 'LOST_ITEM' THEN 'забута річ'
                WHEN 'THANKS' THEN 'подяка' ELSE 'інше' END
$$;

CREATE OR REPLACE VIEW v_m4_reports_daily AS
SELECT created_at::date AS day, created_at::date::timestamptz AS day_ts, category, m4_category_ua(category) AS category_ua, count(*) AS reports
FROM passenger_reports GROUP BY 1, 2, 3;

CREATE OR REPLACE VIEW v_m4_reports_by_category AS
SELECT category, m4_category_ua(category) AS category_ua, count(*) AS reports_30d,
       count(*) FILTER (WHERE created_at >= CURRENT_DATE::timestamptz) AS reports_today
FROM passenger_reports WHERE created_at > now() - interval '30 days' GROUP BY category;

CREATE OR REPLACE VIEW v_m4_driver_rating AS
SELECT s.id AS driver_id, s.full_name AS driver_name,
       count(*) FILTER (WHERE f.kind = 'THANKS') AS thanks, count(*) FILTER (WHERE f.kind = 'SAFETY') AS complaints,
       coalesce(sum(f.delta), 0) AS score
FROM staff s LEFT JOIN driver_feedback f ON f.driver_id = s.id AND f.created_at > now() - interval '30 days'
WHERE s.role = 'driver' GROUP BY s.id, s.full_name;

CREATE OR REPLACE VIEW v_m4_passenger_defect_share AS
SELECT count(*) AS tickets_30d, count(*) FILTER (WHERE source = 'passenger') AS from_passengers,
       round(100.0 * count(*) FILTER (WHERE source = 'passenger') / nullif(count(*), 0), 1) AS passenger_pct
FROM tickets WHERE created_at > now() - interval '30 days';

CREATE OR REPLACE VIEW v_m4_lost_items AS
SELECT count(*) AS total_30d,
       count(*) FILTER (WHERE status IN ('found','returned')) AS found,
       count(*) FILTER (WHERE status = 'not_found') AS not_found,
       count(*) FILTER (WHERE status = 'searching') AS searching,
       round(100.0 * count(*) FILTER (WHERE status IN ('found','returned')) / nullif(count(*) FILTER (WHERE status <> 'searching'), 0), 1) AS found_pct,
       round(avg(extract(epoch FROM (resolved_at - created_at)) / 60.0) FILTER (WHERE resolved_at IS NOT NULL), 1) AS avg_answer_min
FROM lost_items WHERE created_at > now() - interval '30 days';

-- =====================================================================
--  Дашборд керівника (збирає М4): ключові показники з базових таблиць усіх модулів
-- =====================================================================
CREATE OR REPLACE VIEW v_mgmt_kpi AS
SELECT
  (SELECT trips_done_pct_today FROM v_m2_kpi) AS trips_done_pct_today,
  (SELECT trips_done_pct_30d   FROM v_m2_kpi) AS trips_done_pct_30d,
  (SELECT round(100.0 * count(*) FILTER (WHERE status NOT IN ('У_РЕМОНТІ','ЗНЯТО_З_ЛІНІЇ','НЕ_ДОПУЩЕНО')) / nullif(count(*), 0), 1)
     FROM vehicles) AS tech_readiness_pct,
  (SELECT round(100.0 * count(*) FILTER (WHERE status = 'НА_ЛІНІЇ') / nullif(count(*), 0), 1) FROM vehicles) AS release_pct,
  (SELECT avg_replacement_min_30d FROM v_m2_kpi) AS avg_replacement_min_30d,
  -- простій у ремонті: від першої події PULLED/IN_REPAIR до READY (ремонти, завершені за 30 днів)
  (SELECT round(avg(extract(epoch FROM (g.ts - (
            SELECT min(d.ts) FROM vehicle_events d
             WHERE d.vehicle_id = g.vehicle_id AND d.type IN ('PULLED','IN_REPAIR') AND d.ts < g.ts
               AND d.ts > coalesce((SELECT max(g2.ts) FROM vehicle_events g2 WHERE g2.vehicle_id = g.vehicle_id
                                      AND g2.type = 'READY' AND g2.ts < g.ts), '-infinity')))) / 3600.0), 1)
     FROM vehicle_events g WHERE g.type = 'READY' AND g.ts > now() - interval '30 days') AS avg_repair_downtime_h,
  (SELECT count(*) FROM v_open_critical) AS open_critical_tickets,
  (SELECT count(*) FROM passenger_reports WHERE created_at >= CURRENT_DATE::timestamptz) AS passenger_reports_today;

CREATE OR REPLACE VIEW v_mgmt_timeline AS
SELECT e.ts, upper(e.module) AS module, v.board_no,
       CASE e.type
         WHEN 'ADMITTED' THEN 'допущено на лінію'
         WHEN 'NOT_ADMITTED' THEN 'не допущено'
         WHEN 'ON_LINE' THEN 'вийшов на лінію'
         WHEN 'TRIP_DONE' THEN 'рейс ' || coalesce(e.payload->>'trip_no', '') || ' виконано (' || coalesce(e.payload->>'terminal', '') || ')'
         WHEN 'PULLED' THEN 'знято з лінії'
         WHEN 'IN_REPAIR' THEN 'у ремонті'
         WHEN 'READY' THEN 'готовий, повернувся в резерв'
         WHEN 'REPLACED' THEN 'замінено автобусом №' || coalesce(e.payload->>'by_vehicle', '')
         WHEN 'REPLACEMENT_ASSIGNED' THEN 'призначено на заміну №' || coalesce(e.payload->>'replaces', '') || ', рішення за ' || coalesce(e.payload->>'decision_sec', '?') || ' с'
         WHEN 'REPLACEMENT_ARRIVED' THEN 'резерв прибув за ' || coalesce(e.payload->>'minutes_from_signal', '?') || ' хв'
         WHEN 'PASSENGER_REPORT' THEN 'звернення пасажира: ' || m4_category_ua(e.payload->>'category')
         WHEN 'PASSENGERS_NOTIFIED' THEN 'пасажирів маршруту повідомлено'
         WHEN 'AT_BASE' THEN 'повернувся на базу'
         ELSE lower(e.type)
       END AS what
FROM vehicle_events e LEFT JOIN vehicles v ON v.id = e.vehicle_id
WHERE e.type NOT IN ('ASSIGNED');
