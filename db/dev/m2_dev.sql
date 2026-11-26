-- =====================================================================
--  М2 · dev-утиліти (лише для локальної розробки й демо; не міграція).
--  Застосовує scripts/db_migrate.sh --dev.
--
--   SELECT m2_dev_fleet();                  -- +20 автобусів і +20 водіїв, поки М1 не дав повний seed
--   SELECT m2_dev_generate_history('{"days":14}');   -- історія нарядів/рейсів/замін для дашборду
--   SELECT m2_dev_demo_reset('{}');          -- «день уже йде»: №204 на Т1, №117 у резерві
-- =====================================================================

-- Тимчасовий парк і водії (борти 5xx, імена «DEV …») — щоб наряд на 5 маршрутів було з кого складати.
CREATE OR REPLACE FUNCTION m2_dev_fleet() RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE i int; n_v int := 0; n_s int := 0;
BEGIN
  FOR i IN 1..20 LOOP
    INSERT INTO vehicles (board_no, plate, model_id, odometer_km, next_service_km, insurance_until, inspection_until, status)
    SELECT (500 + i)::text, 'BC 15' || lpad(i::text, 2, '0') || ' DV', 1 + (i % 3), 150000 + i * 9000,
           150000 + i * 9000 + 1500 + (i * 731) % 9000, CURRENT_DATE + 200, CURRENT_DATE + 150, 'НА_БАЗІ'
    WHERE NOT EXISTS (SELECT 1 FROM vehicles WHERE board_no = (500 + i)::text);
    IF FOUND THEN n_v := n_v + 1; END IF;
    INSERT INTO staff (full_name, role, license_cat, is_reserve)
    SELECT 'DEV Водій ' || lpad(i::text, 2, '0'), 'driver', 'D', false
    WHERE NOT EXISTS (SELECT 1 FROM staff WHERE full_name = 'DEV Водій ' || lpad(i::text, 2, '0'));
    IF FOUND THEN n_s := n_s + 1; END IF;
  END LOOP;
  RETURN jsonb_build_object('vehicles_added', n_v, 'drivers_added', n_s);
END $$;

-- Історія за N днів: наряди тим самим алгоритмом, ~96% рейсів виконано, заміна кожні ~3 дні.
CREATE OR REPLACE FUNCTION m2_dev_generate_history(p jsonb DEFAULT '{}'::jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE v_days int := coalesce(nullif(p->>'days','')::int, 14); d date; ar record; v_res int; v_drv int; v_sig timestamptz; v_new int; n int := 0;
BEGIN
  IF EXISTS (SELECT 1 FROM assignments WHERE work_date < CURRENT_DATE - 1) THEN
    RETURN jsonb_build_object('ok', false, 'message', 'history already exists');
  END IF;
  PERFORM setseed(0.42);
  FOR d IN SELECT generate_series(CURRENT_DATE - v_days, CURRENT_DATE - 1, interval '1 day')::date LOOP
    PERFORM m2_build_roster(jsonb_build_object('date', d));
    UPDATE assignments SET status = 'done', confirmed_at = planned_start - interval '10 hours',
           actual_start = planned_start + make_interval(mins => (random() * 6)::int), ended_at = planned_end
     WHERE work_date = d AND status IN ('planned','confirmed','active');
    UPDATE trips t SET status = CASE WHEN random() < 0.96 THEN 'done' ELSE 'missed' END,
           started_at = t.planned_at + make_interval(mins => (random() * 5)::int),
           done_at = coalesce(t.planned_end, t.planned_at + interval '35 minutes') + make_interval(mins => (random() * 8 - 2)::int),
           vehicle_id = a.vehicle_id
      FROM assignments a WHERE a.id = t.assignment_id AND a.work_date = d;
    UPDATE trips t SET started_at = NULL, done_at = NULL FROM assignments a
     WHERE a.id = t.assignment_id AND a.work_date = d AND t.status = 'missed';
    IF extract(doy FROM d)::int % 3 = 0 THEN
      SELECT * INTO ar FROM assignments WHERE work_date = d AND status = 'done' ORDER BY random() LIMIT 1;
      SELECT v.id INTO v_res FROM vehicles v WHERE v.status <> 'У_РЕМОНТІ'
         AND NOT EXISTS (SELECT 1 FROM assignments x WHERE x.vehicle_id = v.id AND x.work_date = d) LIMIT 1;
      SELECT s.id INTO v_drv FROM staff s WHERE s.role = 'driver' AND s.is_reserve LIMIT 1;
      CONTINUE WHEN ar.id IS NULL OR v_res IS NULL OR v_drv IS NULL;
      v_sig := ar.planned_start + (ar.planned_end - ar.planned_start) / 2;
      INSERT INTO assignments (work_date, route_id, departure_no, vehicle_id, driver_id, planned_start, planned_end, status,
                               confirmed_at, actual_start, ended_at, replacement_signal_at, replacement_eta_sec,
                               replacement_arrived_at, created_at)
      VALUES (d, ar.route_id, ar.departure_no, v_res, v_drv, v_sig + interval '12 minutes', ar.planned_end, 'done',
              v_sig + interval '40 seconds', v_sig + interval '13 minutes', ar.planned_end, v_sig, 600 + (random() * 300)::int,
              v_sig + make_interval(mins => 10 + (random() * 7)::int), v_sig + make_interval(secs => 20 + (random() * 30)::int))
      RETURNING id INTO v_new;
      UPDATE assignments SET status = 'replaced', ended_at = v_sig, replaced_by = v_new WHERE id = ar.id;
      UPDATE trips SET assignment_id = v_new, vehicle_id = v_res WHERE assignment_id = ar.id AND planned_at >= v_sig;
      INSERT INTO vehicle_events (vehicle_id, module, type, payload, ts) VALUES
        (ar.vehicle_id, 'm3', 'PULLED', '{"history":true,"to":"ЗНЯТО_З_ЛІНІЇ"}', v_sig),
        (ar.vehicle_id, 'm2', 'READY',  '{"history":true,"to":"ГОТОВИЙ"}', v_sig + make_interval(hours => 6 + (ar.id % 20)));
      n := n + 1;
    END IF;
  END LOOP;
  RETURN jsonb_build_object('ok', true, 'days', v_days, 'replacements', n,
                            'assignments', (SELECT count(*) FROM assignments WHERE work_date < CURRENT_DATE));
END $$;

-- Демо «один день автобуса №204» (розд. 9 загального документа).
-- Видаляє наряди/рейси/позиції за сьогодні й завтра і будує день, що «вже йде»:
--   усі виходи стартували ~40 хв тому і на лінії; №204 — Т1, вихід 1, виходить «зараз»;
--   №117 — у резерві ДОПУЩЕНО; резервний водій (staff.is_reserve) вільний.
-- admit_204=false → №204 лишається НА_БАЗІ, його допускає М1 (крок 1 загального демо).
CREATE OR REPLACE FUNCTION m2_dev_demo_reset(p jsonb DEFAULT '{}'::jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE v_204 int; v_117 int; a1 record; v_other int;
BEGIN
  SELECT id INTO v_204 FROM vehicles WHERE board_no = '204';
  SELECT id INTO v_117 FROM vehicles WHERE board_no = '117';
  IF v_204 IS NULL OR v_117 IS NULL THEN RETURN jsonb_build_object('ok', false, 'message', 'немає автобусів 204/117'); END IF;

  -- посилання інших модулів на наряди, що видаляються (зміни М1, звернення М4) — відв'язуємо
  UPDATE shifts SET assignment_id = NULL WHERE assignment_id IN (SELECT id FROM assignments WHERE work_date >= CURRENT_DATE);
  UPDATE passenger_reports SET assignment_id = NULL WHERE assignment_id IN (SELECT id FROM assignments WHERE work_date >= CURRENT_DATE);
  DELETE FROM positions WHERE ts >= CURRENT_DATE::timestamptz OR assignment_id IN (SELECT id FROM assignments WHERE work_date >= CURRENT_DATE);
  DELETE FROM trips WHERE assignment_id IN (SELECT id FROM assignments WHERE work_date >= CURRENT_DATE);
  UPDATE assignments SET replaced_by = NULL WHERE work_date >= CURRENT_DATE OR replaced_by IN (SELECT id FROM assignments WHERE work_date >= CURRENT_DATE);
  DELETE FROM assignments WHERE work_date >= CURRENT_DATE;

  UPDATE vehicles SET status = 'ДОПУЩЕНО' WHERE status NOT IN ('У_РЕМОНТІ');
  UPDATE vehicles SET next_service_km = odometer_km + 8800 WHERE id IN (v_204, v_117);
  UPDATE vehicles SET status = 'У_РЕМОНТІ' WHERE id = v_117;            -- тимчасово, щоб не потрапив у наряд
  PERFORM m2_build_roster(jsonb_build_object('date', CURRENT_DATE, 'start_override', now() - interval '40 minutes'));
  UPDATE vehicles SET status = 'ДОПУЩЕНО' WHERE id = v_117;

  -- коротший демо-день (до now+3 год), щоб водії встигли відпочити до завтрашнього наряду
  UPDATE assignments SET planned_end = least(planned_end, now() + interval '3 hours') WHERE work_date = CURRENT_DATE;
  DELETE FROM trips t USING assignments a WHERE a.id = t.assignment_id AND a.work_date = CURRENT_DATE AND t.planned_at >= a.planned_end;

  -- №204 — Т1, вихід 1
  SELECT a.* INTO a1 FROM assignments a JOIN routes r ON r.id = a.route_id
   WHERE a.work_date = CURRENT_DATE AND r.number = 'Т1' AND a.departure_no = 1;
  IF a1.id IS NULL THEN RETURN jsonb_build_object('ok', false, 'message', 'не вдалося скласти наряд на Т1 (немає водіїв?)'); END IF;
  IF a1.vehicle_id <> v_204 THEN
    SELECT id INTO v_other FROM assignments WHERE work_date = CURRENT_DATE AND vehicle_id = v_204;
    IF v_other IS NOT NULL THEN UPDATE assignments SET vehicle_id = a1.vehicle_id WHERE id = v_other; END IF;
    UPDATE assignments SET vehicle_id = v_204 WHERE id = a1.id;
  END IF;
  -- №204 виходить «зараз» (через 2 хв)
  UPDATE trips t SET planned_at = t.planned_at + (now() + interval '2 minutes' - a.planned_start),
                     planned_end = t.planned_end + (now() + interval '2 minutes' - a.planned_start)
    FROM assignments a WHERE a.id = t.assignment_id AND a.work_date = CURRENT_DATE AND a.vehicle_id = v_204;
  UPDATE assignments SET planned_end = planned_end + (now() + interval '2 minutes' - planned_start), planned_start = now() + interval '2 minutes'
   WHERE work_date = CURRENT_DATE AND vehicle_id = v_204;

  UPDATE assignments SET confirmed_at = now() - interval '12 hours', status = 'confirmed', precheck_at = now(), precheck_late_at = now()
   WHERE work_date = CURRENT_DATE;
  UPDATE assignments SET status = 'active', actual_start = planned_start WHERE work_date = CURRENT_DATE AND vehicle_id <> v_204;
  UPDATE vehicles SET status = 'НА_ЛІНІЇ' WHERE id IN (SELECT vehicle_id FROM assignments WHERE work_date = CURRENT_DATE AND status = 'active');
  UPDATE trips t SET status = 'done', started_at = t.planned_at + interval '1 minute', done_at = t.planned_end + interval '2 minutes', vehicle_id = a.vehicle_id
    FROM assignments a WHERE a.id = t.assignment_id AND a.work_date = CURRENT_DATE AND a.vehicle_id <> v_204 AND t.planned_end <= now();

  -- інші резервні ще не оглянуті → №117 перший кандидат
  UPDATE vehicles v SET status = 'НА_БАЗІ' WHERE v.status = 'ДОПУЩЕНО' AND v.id NOT IN (v_117, v_204)
     AND NOT EXISTS (SELECT 1 FROM assignments a WHERE a.vehicle_id = v.id AND a.work_date = CURRENT_DATE);
  -- закриваємо відкриті заявки №204/№117 від попередніх прогонів
  UPDATE tickets SET status = 'done', closed_at = now() WHERE vehicle_id IN (v_204, v_117) AND status NOT IN ('done','cancelled');
  IF coalesce((p->>'admit_204')::boolean, true) = false THEN UPDATE vehicles SET status = 'НА_БАЗІ' WHERE id = v_204; END IF;

  RETURN jsonb_build_object('ok', true,
    'on_line', (SELECT count(*) FROM vehicles WHERE status = 'НА_ЛІНІЇ'),
    'v204', (SELECT row_to_json(x) FROM (SELECT a.id AS assignment_id, r.number, a.departure_no, v.status
               FROM assignments a JOIN routes r ON r.id = a.route_id JOIN vehicles v ON v.id = a.vehicle_id
              WHERE a.vehicle_id = v_204 AND a.work_date = CURRENT_DATE) x),
    'reserve', (SELECT jsonb_agg(board_no ORDER BY board_no) FROM vehicles v WHERE status = 'ДОПУЩЕНО'
                 AND NOT EXISTS (SELECT 1 FROM assignments a WHERE a.vehicle_id = v.id AND a.work_date = CURRENT_DATE)),
    'reserve_driver', (SELECT jsonb_build_object('name', full_name, 'chat_id', tg_chat_id) FROM staff
                        WHERE role = 'driver' AND is_reserve AND active ORDER BY id LIMIT 1));
END $$;
