-- =====================================================================
--  Автотести правил М4 (транзакція з ROLLBACK). Потрібні міграції 001–002, seed_m2_routes.sql, db/dev/*.
--  docker compose exec -T postgres psql -U $POSTGRES_USER -d $POSTGRES_DB -v ON_ERROR_STOP=1 < db/tests/m4_test.sql
-- =====================================================================
BEGIN;
\pset tuples_only on
\pset format unaligned
CREATE OR REPLACE FUNCTION pg_temp.ok(cond boolean, name text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF cond IS NOT TRUE THEN RAISE EXCEPTION 'FAILED: %', name; END IF; RAISE NOTICE 'ok  %', name; END $$;

SELECT m2_dev_fleet();
SELECT m2_dev_demo_reset('{}');
-- №204 «на лінії» (v_current_assignment бачить confirmed/active), у водія — Telegram
UPDATE staff SET tg_chat_id = 5550001 WHERE id = (SELECT driver_id FROM assignments a JOIN vehicles v ON v.id = a.vehicle_id
                                                   WHERE v.board_no = '204' AND a.work_date = CURRENT_DATE);

SELECT pg_temp.ok((m4_start_session('{"chat_id": 4001, "board_no": "204"}')->>'route_number') = 'Т1', 'QR: борт → маршрут');
SELECT pg_temp.ok((m4_start_session('{"chat_id": 4002, "board_no": "000"}')->>'ok')::boolean = false, 'QR: невідомий борт');
SELECT pg_temp.ok((m4_check('{"chat_id": 4999}')->>'reason') = 'no_session', 'без QR звернення не приймаємо');

CREATE TEMP TABLE s AS SELECT m4_save_report('{"chat_id":4001,"message_type":"text","text":"Забула синю парасольку",
  "ai":{"category":"LOST_ITEM","summary":"забута парасолька","urgency":"normal","item_description":"синя парасолька"}}') AS j;
SELECT pg_temp.ok((SELECT (j->>'lost_item_id') IS NOT NULL AND (j->>'driver_chat_id')::bigint = 5550001 FROM s),
                  'забута річ: запис у lost_items і водій поточного рейсу');
SELECT pg_temp.ok((SELECT driver_id IS NOT NULL AND route_id IS NOT NULL AND assignment_id IS NOT NULL
                   FROM passenger_reports WHERE id = (SELECT (j->>'report_id')::int FROM s)), 'звернення прив''язане до автобуса, маршруту, водія, наряду');
SELECT pg_temp.ok((m4_lost_answer(jsonb_build_object('lost_item_id', (SELECT j->>'lost_item_id' FROM s), 'found', true, 'chat_id', 1))->>'ok')::boolean = false,
                  'чужий не може відповісти за водія');
SELECT pg_temp.ok((m4_lost_answer(jsonb_build_object('lost_item_id', (SELECT j->>'lost_item_id' FROM s), 'found', true, 'chat_id', 5550001))->>'passenger_chat_id')::bigint = 4001,
                  'водій знайшов → повідомляємо пасажира');
SELECT pg_temp.ok((SELECT status FROM lost_items WHERE id = (SELECT (j->>'lost_item_id')::int FROM s)) = 'found', 'статус found');

CREATE TEMP TABLE before AS SELECT score FROM v_m4_driver_rating WHERE driver_id = (SELECT (j->>'driver_id')::int FROM s);
SELECT m4_save_report('{"chat_id":4001,"text":"телефон за кермом","ai":{"category":"SAFETY","summary":"телефон","urgency":"high"}}');
SELECT m4_save_report('{"chat_id":4001,"text":"дякую","ai":{"category":"THANKS","summary":"дякую","urgency":"normal"}}');
SELECT pg_temp.ok((SELECT score FROM v_m4_driver_rating WHERE driver_id = (SELECT (j->>'driver_id')::int FROM s)) = (SELECT score FROM before) - 3 + 1,
                  'рейтинг: −3 за термінову скаргу, +1 за подяку');
SELECT m4_save_report('{"chat_id":4001,"message_type":"voice","ai":{"category":"???","transcript":"щось нерозбірливе"}}');
SELECT pg_temp.ok((SELECT category = 'OTHER' AND text = 'щось нерозбірливе' FROM passenger_reports WHERE chat_id = 4001 ORDER BY id DESC LIMIT 1),
                  'невідома категорія → OTHER, голос → текст із transcript');
SELECT m4_save_report('{"chat_id":4001,"text":"б","ai":{"category":"OTHER"}}');
SELECT pg_temp.ok((m4_check('{"chat_id": 4001}')->>'reason') = 'rate_limited', 'ліміт 5 звернень на годину');

UPDATE app_config SET value = '@test_channel' WHERE key = 'm4.default_channel';
CREATE TEMP TABLE rc AS SELECT m4_route_change(jsonb_build_object('event_id','t-1','route_id',(SELECT id FROM routes WHERE number='Т1'),
  'vehicle_id',(SELECT id FROM vehicles WHERE board_no='204'),'eta_min',11,'text','тест')) AS j;
SELECT pg_temp.ok((SELECT j->>'channel' = '@test_channel' AND j->'passenger_chats' @> '[4001]' FROM rc), 'зміна маршруту: канал + пасажири знятого автобуса');
SELECT pg_temp.ok((m4_route_change('{"event_id":"t-1"}')->>'duplicate')::boolean, 'повторна подія не публікується вдруге');
SELECT pg_temp.ok((SELECT count(*) FROM v_mgmt_kpi) = 1 AND (SELECT tech_readiness_pct FROM v_mgmt_kpi) > 0, 'дашборд керівника: показники рахуються');

DO $$ BEGIN RAISE NOTICE 'ALL M4 TESTS PASSED'; END $$;
ROLLBACK;
