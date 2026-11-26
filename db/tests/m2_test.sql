-- =====================================================================
--  Автотести правил М2. Транзакція з ROLLBACK — дані не змінюються.
--  Потрібні: міграція 001, seed_m2_routes.sql, db/dev/m2_dev.sql (scripts/db_migrate.sh --dev).
--  docker compose exec -T postgres psql -U $POSTGRES_USER -d $POSTGRES_DB -v ON_ERROR_STOP=1 < db/tests/m2_test.sql
-- =====================================================================
BEGIN;
\pset tuples_only on
\pset format unaligned
CREATE OR REPLACE FUNCTION pg_temp.ok(cond boolean, name text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF cond IS NOT TRUE THEN RAISE EXCEPTION 'FAILED: %', name; END IF; RAISE NOTICE 'ok  %', name; END $$;

SELECT m2_dev_fleet();
-- перевірочні випадки правил підбору
UPDATE vehicles SET insurance_until = CURRENT_DATE - 1 WHERE board_no = '501';                -- прострочена страховка
UPDATE vehicles SET next_service_km = odometer_km + 30 WHERE board_no = '502';                 -- до ТО 30 км
INSERT INTO tickets (vehicle_id, source, text, node, severity, status)
SELECT id, 'driver', 'тест', 'гальма', 'CRITICAL', 'new' FROM vehicles WHERE board_no = '503';  -- критична заявка

-- ---------- наряд ----------
DELETE FROM trips WHERE assignment_id IN (SELECT id FROM assignments WHERE work_date = CURRENT_DATE + 5);
DELETE FROM assignments WHERE work_date = CURRENT_DATE + 5;
CREATE TEMP TABLE r AS SELECT x FROM m2_build_roster(jsonb_build_object('date', CURRENT_DATE + 5)) x;
SELECT pg_temp.ok((SELECT count(*) FROM r WHERE x->>'type' = 'assigned') > 15, 'наряд: виходи укомплектовано');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM r WHERE x->>'board_no' IN ('501','502','503','418')),
                  'наряд: без простроченої страховки / малого запасу до ТО / критичної заявки / ремонту');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM r JOIN staff s ON s.id = (x->>'driver_id')::int WHERE s.is_reserve),
                  'наряд: резервні водії не потрапляють у наряд');
SELECT pg_temp.ok((SELECT count(DISTINCT x->>'vehicle_id') = count(*) FROM r WHERE x->>'type' = 'assigned'), 'наряд: один автобус — один вихід');
SELECT pg_temp.ok((SELECT count(DISTINCT x->>'driver_id') = count(*) FROM r WHERE x->>'type' = 'assigned'), 'наряд: один водій — один вихід');
SELECT pg_temp.ok((SELECT count(*) FROM m2_build_roster(jsonb_build_object('date', CURRENT_DATE + 5)) x WHERE x->>'type' = 'assigned') = 0,
                  'наряд: повторний запуск не дублює');
SELECT pg_temp.ok((SELECT bool_and(a.status = 'planned') FROM assignments a WHERE a.work_date = CURRENT_DATE + 5), 'наряд: статус planned');

-- ---------- демо-день і трекінг (Т1: Центр → Сихів) ----------
SELECT m2_dev_demo_reset('{}');
CREATE TEMP TABLE a204 AS SELECT a.id FROM assignments a JOIN vehicles v ON v.id = a.vehicle_id WHERE v.board_no = '204' AND a.work_date = CURRENT_DATE;
DO $$
DECLARE pt record; res jsonb;
BEGIN
  FOR pt IN SELECT * FROM (VALUES (1, 49.83975, 24.02975), (2, 49.83972, 24.02972), (3, 49.8200, 24.0420),
                                  (4, 49.79302, 24.05802), (5, 49.79305, 24.05805)) v(n, lat, lon) ORDER BY n LOOP
    res := m2_ingest_position(jsonb_build_object('board_no','204','lat',pt.lat,'lon',pt.lon,'source','simulator'));
    PERFORM m2_detect_trip(jsonb_build_object('position_id', res->>'position_id'));
  END LOOP;
END $$;
SELECT pg_temp.ok((SELECT status FROM vehicles WHERE board_no = '204') = 'НА_ЛІНІЇ', 'трекінг: ДОПУЩЕНО → НА_ЛІНІЇ');
SELECT pg_temp.ok((SELECT status FROM assignments WHERE id = (SELECT id FROM a204)) = 'active', 'трекінг: наряд active');
SELECT pg_temp.ok(EXISTS (SELECT 1 FROM v_current_assignment WHERE board_no = '204'), 'v_current_assignment бачить №204');
SELECT pg_temp.ok((SELECT count(*) FROM trips WHERE assignment_id = (SELECT id FROM a204) AND status = 'done') = 1,
                  'рейси: Центр → Сихів = рівно 1 рейс (стоянка в зоні не множить)');

-- ---------- заміна (М3 спершу ставить ЗНЯТО_З_ЛІНІЇ) ----------
UPDATE vehicles SET status = 'ЗНЯТО_З_ЛІНІЇ' WHERE board_no = '204';
CREATE TEMP TABLE c AS SELECT m2_replacement_candidates(jsonb_build_object('vehicle_id', (SELECT id FROM vehicles WHERE board_no = '204'),
                                                                           'lat', 49.82, 'lon', 24.042)) AS j;
SELECT pg_temp.ok((SELECT (j->>'ok')::boolean FROM c), 'заміна: є кандидати');
SELECT pg_temp.ok((SELECT j->'candidates'->0->>'board_no' FROM c) = '117', 'заміна: перший кандидат — оглянутий №117');
SELECT pg_temp.ok((SELECT s.is_reserve FROM c JOIN staff s ON s.id = (j->'driver'->>'driver_id')::int), 'заміна: водій — резервний');
CREATE TEMP TABLE ap AS SELECT m2_apply_replacement(jsonb_build_object('old_assignment_id', j->'old'->>'assignment_id',
  'vehicle_id', j->'candidates'->0->>'vehicle_id', 'driver_id', j->'driver'->>'driver_id', 'eta_sec', 660, 'lat', 49.82, 'lon', 24.042)) AS j FROM c;
SELECT pg_temp.ok((SELECT (j->>'ok')::boolean AND (j->>'trips_moved')::int > 0 FROM ap), 'заміна: застосовано, рейси перенесено');
SELECT pg_temp.ok((SELECT status = 'replaced' AND replaced_by = (SELECT (j->>'assignment_id')::int FROM ap) FROM assignments WHERE id = (SELECT id FROM a204)),
                  'заміна: старий наряд replaced, replaced_by → новий');
SELECT pg_temp.ok((m2_replacement_candidates(jsonb_build_object('vehicle_id', (SELECT id FROM vehicles WHERE board_no = '204')))->>'reason') = 'already_replaced',
                  'заміна: повторний сигнал не призначає другий резерв');
SELECT pg_temp.ok((SELECT board_no FROM v_current_assignment WHERE assignment_id = (SELECT (j->>'assignment_id')::int FROM ap)) = '117',
                  'v_current_assignment: №117 на виході №204');
DO $$
DECLARE res jsonb;
BEGIN
  res := m2_ingest_position('{"board_no":"117","lat":49.8201,"lon":24.0421}');
  PERFORM m2_detect_trip(jsonb_build_object('position_id', res->>'position_id'));
  res := m2_ingest_position('{"board_no":"117","lat":49.83975,"lon":24.02975}');
  PERFORM m2_detect_trip(jsonb_build_object('position_id', res->>'position_id'));
END $$;
SELECT pg_temp.ok((SELECT replacement_arrived_at IS NOT NULL FROM assignments WHERE id = (SELECT (j->>'assignment_id')::int FROM ap)), 'заміна: прибуття резерву зафіксовано');
SELECT pg_temp.ok(EXISTS (SELECT 1 FROM v_m2_replacements WHERE new_board = '117' AND work_date = CURRENT_DATE), 'дашборд: заміна в v_m2_replacements');

-- ---------- готовий після ремонту ----------
SELECT pg_temp.ok((m2_vehicle_ready('{"vehicle_id": 0, "board_no": "503"}')->>'reason') = 'other_critical_ticket_open',
                  'ready: з відкритою критичною заявкою в резерв не повертаємо');
SELECT pg_temp.ok((m2_vehicle_ready(jsonb_build_object('vehicle_id', (SELECT id FROM vehicles WHERE board_no = '204')))->>'ok')::boolean, 'ready: сигнал прийнято');
SELECT pg_temp.ok((SELECT status FROM vehicles WHERE board_no = '204') = 'ГОТОВИЙ', 'ready: №204 → ГОТОВИЙ');
SELECT pg_temp.ok(EXISTS (SELECT 1 FROM vehicle_events WHERE module = 'm2' AND type = 'READY' AND ts > now() - interval '1 minute'), 'журнал: подія READY');

-- ---------- контроль виходу ----------
UPDATE vehicles SET status = 'НЕ_ДОПУЩЕНО' WHERE board_no = '412';
INSERT INTO assignments (work_date, route_id, departure_no, vehicle_id, driver_id, planned_start, planned_end, status)
SELECT CURRENT_DATE, (SELECT id FROM routes WHERE number = 'А-4'), 99, (SELECT id FROM vehicles WHERE board_no = '412'),
       (SELECT id FROM staff WHERE full_name = 'DEV Водій 20'), now() + interval '20 minutes', now() + interval '2 hours', 'planned';
CREATE TEMP TABLE pc AS SELECT x FROM m2_precheck('{}') x WHERE (x->>'departure_no')::int = 99;
SELECT pg_temp.ok((SELECT x->'issues' ? 'vehicle_blocked' AND x->'issues' ? 'driver_not_confirmed' FROM pc), 'контроль: недопуск і непідтвердження');
SELECT pg_temp.ok((SELECT count(*) FROM m2_precheck('{}') x WHERE (x->>'departure_no')::int = 99) = 0, 'контроль: повторна перевірка не спамить');
SELECT pg_temp.ok((m2_confirm(jsonb_build_object('assignment_id', (SELECT (x->>'assignment_id')::int FROM pc), 'chat_id', 1))->>'ok')::boolean = false,
                  'підтвердження: чужий наряд не можна');

DO $$ BEGIN RAISE NOTICE 'ALL M2 TESTS PASSED'; END $$;
ROLLBACK;
