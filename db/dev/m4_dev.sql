-- =====================================================================
--  М4 · dev-утиліти: історія звернень пасажирів для дашборду (тестові дані, не міграція).
--  SELECT m4_dev_generate_history('{"days":14}');   -- після m2_dev_generate_history
-- =====================================================================
CREATE OR REPLACE FUNCTION m4_dev_generate_history(p jsonb DEFAULT '{}'::jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  v_days int := coalesce(nullif(p->>'days','')::int, 14); ar record; v_cat text; v_rep int; v_t timestamptz; v_tk int; v_txt text; n int := 0;
  texts jsonb := '{
    "DEFECT":    ["Не працює кондиціонер, дуже душно", "Не зачиняються задні двері", "Не працює валідатор біля середніх дверей", "Зламане сидіння в кінці салону", "Не світить табло зупинок"],
    "SAFETY":    ["Водій говорив по телефону за кермом", "Різко гальмує, люди падають", "Проїхав на червоний біля Оперного"],
    "LOST_ITEM": ["Забула синю парасольку на задньому сидінні", "Залишив чорний рюкзак біля дверей", "Загубила сірі рукавички"],
    "THANKS":    ["Дякую водію, дочекався мене на зупинці", "Дуже ввічливий водій, допоміг з візком"],
    "OTHER":     ["Коли буде новий розклад?", "Чому автобус так рідко ходить вечорами?"]
  }';
BEGIN
  IF EXISTS (SELECT 1 FROM passenger_reports WHERE created_at < CURRENT_DATE::timestamptz) THEN
    RETURN jsonb_build_object('ok', false, 'message', 'history already exists');
  END IF;
  PERFORM setseed(0.17);
  FOR ar IN SELECT x.* FROM assignments x WHERE x.work_date BETWEEN CURRENT_DATE - v_days AND CURRENT_DATE - 1
              AND x.status IN ('done','replaced') AND random() < 0.45 LOOP
    v_cat := (ARRAY['DEFECT','DEFECT','SAFETY','LOST_ITEM','LOST_ITEM','THANKS','THANKS','OTHER'])[1 + floor(random() * 8)::int];
    v_t   := ar.planned_start + (ar.planned_end - ar.planned_start) * random();
    v_txt := (texts->v_cat)->>(floor(random() * jsonb_array_length(texts->v_cat)))::int;
    INSERT INTO passenger_reports (vehicle_id, route_id, driver_id, assignment_id, chat_id, text, category, urgency,
                                   message_type, summary, created_at)
    VALUES (ar.vehicle_id, ar.route_id, ar.driver_id, ar.id, 900000 + floor(random() * 500)::int, v_txt, v_cat,
            CASE WHEN v_cat = 'SAFETY' AND random() < 0.4 THEN 'high' ELSE 'normal' END,
            (ARRAY['text','text','text','voice'])[1 + floor(random() * 4)::int], v_txt, v_t)
    RETURNING id INTO v_rep;
    IF v_cat = 'DEFECT' THEN
      INSERT INTO tickets (vehicle_id, source, text, node, severity, status, created_at, closed_at)
      VALUES (ar.vehicle_id, 'passenger', v_txt, 'салон', 'PLAN_TONIGHT', 'done', v_t, v_t + interval '20 hours') RETURNING id INTO v_tk;
      UPDATE passenger_reports SET ticket_id = v_tk WHERE id = v_rep;
    ELSIF v_cat = 'SAFETY' THEN
      INSERT INTO driver_feedback (driver_id, report_id, kind, delta, created_at)
      VALUES (ar.driver_id, v_rep, 'SAFETY', CASE WHEN random() < 0.4 THEN -3 ELSE -1 END, v_t);
    ELSIF v_cat = 'THANKS' THEN
      INSERT INTO driver_feedback (driver_id, report_id, kind, delta, created_at) VALUES (ar.driver_id, v_rep, 'THANKS', 1, v_t);
    ELSIF v_cat = 'LOST_ITEM' THEN
      INSERT INTO lost_items (report_id, description, status, created_at, resolved_at)
      VALUES (v_rep, v_txt, CASE WHEN random() < 0.7 THEN 'returned' ELSE 'not_found' END, v_t, v_t + make_interval(mins => 5 + (random() * 40)::int));
    END IF;
    n := n + 1;
  END LOOP;
  -- заявки ремзони від водіїв/оглядів — щоб частка «від пасажирів» була реалістичною
  INSERT INTO tickets (vehicle_id, source, text, node, severity, status, created_at, closed_at)
  SELECT x.vehicle_id, (ARRAY['driver','inspection','planned_to'])[1 + floor(random() * 3)::int], 'Тестова заявка',
         (ARRAY['гальма','двигун','ходова','електрика'])[1 + floor(random() * 4)::int], 'PLAN_TONIGHT', 'done',
         x.planned_start + interval '2 hours', x.planned_start + interval '30 hours'
  FROM assignments x WHERE x.work_date BETWEEN CURRENT_DATE - v_days AND CURRENT_DATE - 1 AND random() < 0.25;
  RETURN jsonb_build_object('ok', true, 'reports', n);
END $$;
