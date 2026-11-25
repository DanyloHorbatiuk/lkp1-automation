-- Повний стартовий набір даних (модуль М1):
-- 3 моделі, 25 автобусів, 35 працівників, базовий маршрут Т1 (А-1..А-4 додає seed_m2_routes.sql),
-- наряди на сьогодні + 18 днів історії змін, оглядів, заправок, заявок і подій.

INSERT INTO vehicle_models (name, capacity, fuel_norm_l100, service_interval_km) VALUES
  ('Електрон А185', 100, 32.0, 15000),
  ('МАЗ 203',       102, 34.0, 15000),
  ('Атаман А092',    67, 24.0, 12000);

-- 25 автобусів (ID 1..5 — базові демо-бортові; далі розширення парку та тестові кейси М1)
INSERT INTO vehicles (board_no, plate, model_id, odometer_km, next_service_km, insurance_until, inspection_until, status) VALUES
  -- Базові 5 (не змінювати порядок: використовуються в демо та нарядах)
  ('204', 'BC 1204 AA', 1, 249850, 250000, CURRENT_DATE + 120, CURRENT_DATE + 200, 'НА_БАЗІ'),   -- 150 км до ТО (демо)
  ('117', 'BC 1117 AA', 1, 180300, 195000, CURRENT_DATE + 90,  CURRENT_DATE + 150, 'ГОТОВИЙ'),   -- резерв
  ('305', 'BC 1305 AA', 2, 312000, 315000, CURRENT_DATE + 10,  CURRENT_DATE + 60,  'НА_БАЗІ'),   -- страховка за 10 днів + перевитрата пального
  ('412', 'BC 1412 AA', 3,  98000, 108000, CURRENT_DATE + 200, CURRENT_DATE + 300, 'НА_БАЗІ'),
  ('418', 'BC 1418 AA', 3, 101500, 108000, CURRENT_DATE + 180, CURRENT_DATE + 280, 'У_РЕМОНТІ'), -- у ремонті + відкрита CRITICAL заявка
  -- Електрон А185 (+7)
  ('205', 'BC 1205 AA', 1, 142500, 155000, CURRENT_DATE + 140, CURRENT_DATE + 210, 'НА_БАЗІ'),
  ('206', 'BC 1206 AA', 1, 165200, 178000, CURRENT_DATE + 165, CURRENT_DATE + 190, 'НА_БАЗІ'),
  ('207', 'BC 1207 AA', 1, 198400, 210000, CURRENT_DATE + 110, CURRENT_DATE + 175, 'НА_БАЗІ'),
  ('208', 'BC 1208 AA', 1, 214000, 225000, CURRENT_DATE + 85,  CURRENT_DATE + 140, 'ГОТОВИЙ'),
  ('209', 'BC 1209 AA', 1, 173600, 186000, CURRENT_DATE + 130, CURRENT_DATE + 220, 'НА_БАЗІ'),   -- перевитрата пального > 15%
  ('210', 'BC 1210 AA', 1, 129000, 142000, CURRENT_DATE + 190, CURRENT_DATE + 240, 'НА_БАЗІ'),
  ('211', 'BC 1211 AA', 1, 154800, 168000, CURRENT_DATE + 150, CURRENT_DATE + 195, 'ГОТОВИЙ'),
  -- МАЗ 203 (+7)
  ('306', 'BC 1306 AA', 2, 276400, 289000, CURRENT_DATE + 100, CURRENT_DATE + 180, 'НА_БАЗІ'),
  ('307', 'BC 1307 AA', 2, 289100, 302000, CURRENT_DATE + 145, CURRENT_DATE + 215, 'НА_БАЗІ'),
  ('308', 'BC 1308 AA', 2, 261000, 274000, CURRENT_DATE + 115, CURRENT_DATE + 160, 'НА_БАЗІ'),
  ('309', 'BC 1309 AA', 2, 294500, 307000, CURRENT_DATE + 95,  CURRENT_DATE + 5,   'НА_БАЗІ'),   -- техогляд за 5 днів (алерт М1)
  ('310', 'BC 1310 AA', 2, 304200, 316000, CURRENT_DATE + 125, CURRENT_DATE + 170, 'НА_БАЗІ'),   -- відкрита CRITICAL заявка (блокує допуск)
  ('311', 'BC 1311 AA', 2, 241800, 255000, CURRENT_DATE + 175, CURRENT_DATE + 230, 'ГОТОВИЙ'),
  ('312', 'BC 1312 AA', 2, 252300, 266000, CURRENT_DATE + 160, CURRENT_DATE + 205, 'НА_БАЗІ'),
  -- Атаман А092 (+6)
  ('413', 'BC 1413 AA', 3,  84200,  94000, CURRENT_DATE + 185, CURRENT_DATE + 260, 'НА_БАЗІ'),
  ('414', 'BC 1414 AA', 3,  91600, 102000, CURRENT_DATE + 155, CURRENT_DATE + 235, 'НА_БАЗІ'),
  ('415', 'BC 1415 AA', 3,  76500,  87000, CURRENT_DATE + 210, CURRENT_DATE + 270, 'НА_БАЗІ'),
  ('416', 'BC 1416 AA', 3,  88900,  99000, CURRENT_DATE - 2,   CURRENT_DATE + 120, 'НА_БАЗІ'),   -- прострочена страховка (авто-відмова М1)
  ('417', 'BC 1417 AA', 3,  69400,  80000, CURRENT_DATE + 195, CURRENT_DATE + 250, 'ГОТОВИЙ'),
  ('419', 'BC 1419 AA', 3, 107650, 108000, CURRENT_DATE + 135, CURRENT_DATE + 190, 'НА_БАЗІ');   -- 350 км до ТО (попередження М1)

-- 35 працівників: 24 основних водії, 4 резервних, 4 механіки, 2 диспетчери, 1 керівник
INSERT INTO staff (full_name, role, license_cat, is_reserve) VALUES
  -- Базові 6
  ('Водій Тестовий 1',    'driver',     'D',  false),
  ('Водій Тестовий 2',    'driver',     'D',  false),
  ('Водій Резервний',     'driver',     'D',  true),
  ('Механік Тестовий',    'mechanic',   NULL, false),
  ('Диспетчер Тестовий',  'dispatcher', NULL, false),
  ('Керівник Тестовий',   'manager',    NULL, false),
  -- Додаткові основні водії (+22)
  ('Коваленко Андрій',    'driver',     'D',  false),
  ('Мельник Василь',      'driver',     'D',  false),
  ('Шевченко Ігор',       'driver',     'D',  false),
  ('Бондаренко Олег',     'driver',     'D',  false),
  ('Ткаченко Дмитро',     'driver',     'D',  false),
  ('Кравченко Сергій',    'driver',     'D',  false),
  ('Олійник Тарас',       'driver',     'D',  false),
  ('Шевчук Роман',        'driver',     'D',  false),
  ('Поліщук Микола',      'driver',     'D',  false),
  ('Бойко Віталій',       'driver',     'D',  false),
  ('Ткачук Юрій',         'driver',     'D',  false),
  ('Савченко Максим',     'driver',     'D',  false),
  ('Руденко Олександр',   'driver',     'D',  false),
  ('Мороз Степан',        'driver',     'D',  false),
  ('Лисенко Петро',       'driver',     'D',  false),
  ('Павленко Богдан',     'driver',     'D',  false),
  ('Гаврилюк Іван',       'driver',     'D',  false),
  ('Романюк Назар',       'driver',     'D',  false),
  ('Левченко Віктор',     'driver',     'D',  false),
  ('Сидоренко Михайло',   'driver',     'D',  false),
  ('Марченко Євген',      'driver',     'D',  false),
  ('Климчук Володимир',   'driver',     'D',  false),
  -- Додаткові резервні водії (+3)
  ('Захарчук Руслан',     'driver',     'D',  true),
  ('Гриценко Артем',      'driver',     'D',  true),
  ('Костюк Денис',        'driver',     'D',  true),
  -- Додаткові механіки (+3)
  ('Петренко Ярослав',    'mechanic',   NULL, false),
  ('Дяченко Анатолій',    'mechanic',   NULL, false),
  ('Федоренко Вадим',     'mechanic',   NULL, false),
  -- Додатковий диспетчер (+1)
  ('Соколова Оксана',     'dispatcher', NULL, false);

-- Базовий маршрут Т1 (маршрути А-1..А-4 додає db/seed_m2_routes.sql)
INSERT INTO routes (number, name, departures_per_day, trips_per_shift) VALUES
  ('Т1', 'Тестовий маршрут: Центр – Сихів', 4, 8);

INSERT INTO stops (route_id, seq, name, lat, lon, is_terminal) VALUES
  (1, 1, 'Кінцева «Центр»',     49.8397, 24.0297, true),
  (1, 2, 'Зупинка 2',           49.8320, 24.0350, false),
  (1, 3, 'Зупинка 3',           49.8200, 24.0420, false),
  (1, 4, 'Зупинка 4',           49.8050, 24.0500, false),
  (1, 5, 'Кінцева «Сихів»',     49.7930, 24.0580, true);

-- Наряди на сьогодні (щоб одразу працювали v_current_assignment і М1)
INSERT INTO assignments (work_date, route_id, departure_no, vehicle_id, driver_id, planned_start, planned_end, status) VALUES
  (CURRENT_DATE, 1, 1, 1, 1, CURRENT_DATE + time '06:30', CURRENT_DATE + time '15:00', 'confirmed'),
  (CURRENT_DATE, 1, 2, 3, 2, CURRENT_DATE + time '07:00', CURRENT_DATE + time '15:30', 'confirmed');

-- Базові запчастини (повний каталог додає db/seed_m3_parts.sql)
INSERT INTO parts (name, model_id, qty, min_qty, price_uah) VALUES
  ('Колодки гальмівні передні', 1, 4, 2, 2800),
  ('Колодки гальмівні передні', 2, 2, 2, 3100),
  ('Стійка стабілізатора',      NULL, 6, 2, 950),
  ('Лампа фари H7',             NULL, 20, 5, 120),
  ('Фільтр масляний',           3, 3, 2, 650);

-- Заявки (історичні + 2 відкриті CRITICAL для перевірки v_open_critical у М1)
INSERT INTO tickets (vehicle_id, source, reporter_id, text, node, severity, est_hours, status, created_at, closed_at) VALUES
  ((SELECT id FROM vehicles WHERE board_no = '418'), 'driver',     7,  'Падає тиск у пневмосистемі гальм',          'гальма',   'CRITICAL',     4.0, 'in_progress', now() - interval '1 day',   NULL),
  ((SELECT id FROM vehicles WHERE board_no = '310'), 'inspection', 8,  'Горить червоний індикатор тиску масла',     'двигун',   'CRITICAL',     3.5, 'new',         now() - interval '5 hours', NULL),
  ((SELECT id FROM vehicles WHERE board_no = '204'), 'driver',     1,  'Перегоріла лампа ближнього світла зліва',   'електрика','PLAN_TONIGHT', 0.5, 'done',        now() - interval '10 days', now() - interval '9 days'),
  ((SELECT id FROM vehicles WHERE board_no = '305'), 'passenger',  NULL,'Не працює кондиціонер у задній частині',   'салон',    'PLAN_TONIGHT', 2.0, 'done',        now() - interval '8 days',  now() - interval '7 days'),
  ((SELECT id FROM vehicles WHERE board_no = '412'), 'inspection', 9,  'Стукіт у передній підвісці на ямах',        'ходова',   'PLAN_TONIGHT', 2.5, 'done',        now() - interval '6 days',  now() - interval '5 days'),
  ((SELECT id FROM vehicles WHERE board_no = '206'), 'planned_to', 4,  'Планова заміна фільтрів та мастила',        'двигун',   'PLAN_TO',      3.0, 'done',        now() - interval '12 days', now() - interval '11 days');

-- Історія за 18 днів: наряди, зміни, передрейсові огляди, чеки АЗС (вкл. перевитрату на 305 і 209) та події
DO $$
DECLARE
  v_day        DATE;
  v_slot       INT;
  v_assign_id  INT;
  v_shift_id   INT;
  v_veh_id     INT;
  v_drv_id     INT;
  v_odo_now    INT;
  v_norm       NUMERIC(5,1);
  v_board      TEXT;
  v_dist       INT;
  v_odo_end    INT;
  v_odo_start  INT;
  v_liters     NUMERIC(7,2);
  v_station    TEXT;
  v_stations   TEXT[] := ARRAY['ОККО', 'WOG', 'Укрнафта', 'UPG'];
  v_pool_veh   INT[]  := ARRAY[1, 2, 3, 4, 6, 7, 8, 9, 10, 13, 14, 20];
  v_pool_drv   INT[]  := ARRAY[1, 2, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16];
  v_rej_shift  INT;
  r            RECORD;
BEGIN
  -- 108 успішних змін (18 днів * 6 змін/день)
  FOR d IN 1..18 LOOP
    v_day := CURRENT_DATE - d;

    FOR v_slot IN 1..6 LOOP
      v_veh_id := v_pool_veh[((d + v_slot - 2) % array_length(v_pool_veh, 1)) + 1];
      v_drv_id := v_pool_drv[((d * 2 + v_slot - 2) % array_length(v_pool_drv, 1)) + 1];

      SELECT v.odometer_km, m.fuel_norm_l100, v.board_no
      INTO v_odo_now, v_norm, v_board
      FROM vehicles v
      JOIN vehicle_models m ON m.id = v.model_id
      WHERE v.id = v_veh_id;

      v_dist      := 170 + ((d * 13 + v_slot * 17) % 60);
      v_odo_end   := v_odo_now - (d - 1) * 190;
      v_odo_start := v_odo_end - v_dist;

      INSERT INTO assignments (work_date, route_id, departure_no, vehicle_id, driver_id, planned_start, planned_end, status)
      VALUES (
        v_day, 1, v_slot, v_veh_id, v_drv_id,
        v_day + time '06:00' + ((v_slot - 1) * interval '20 minutes'),
        v_day + time '14:30' + ((v_slot - 1) * interval '20 minutes'),
        'done'
      )
      RETURNING id INTO v_assign_id;

      INSERT INTO shifts (assignment_id, vehicle_id, driver_id, started_at, ended_at, odometer_start, odometer_end, admitted)
      VALUES (
        v_assign_id, v_veh_id, v_drv_id,
        v_day + time '05:45' + ((v_slot - 1) * interval '20 minutes'),
        v_day + time '14:40' + ((v_slot - 1) * interval '20 minutes'),
        v_odo_start, v_odo_end, true
      )
      RETURNING id INTO v_shift_id;

      INSERT INTO inspections (shift_id, checklist, ai_result, created_at)
      VALUES (
        v_shift_id,
        '{"шини":"ok","гальма":"ok","світло":"ok","рідини":"ok","салон":"ok"}'::jsonb,
        jsonb_build_object(
          'is_readable', true,
          'odometer_km', v_odo_start,
          'indicators', '[]'::jsonb,
          'confidence', 0.96,
          'notes', ''
        ),
        v_day + time '05:42' + ((v_slot - 1) * interval '20 minutes')
      );

      -- Автобуси 305 і 209 мають перевитрату +22%..+26% для аналітики пального
      IF v_board IN ('305', '209') THEN
        v_liters := round((v_dist / 100.0 * v_norm * (1.22 + (d % 5) * 0.01))::numeric, 2);
      ELSE
        v_liters := round((v_dist / 100.0 * v_norm * (0.96 + ((d + v_slot) % 5) * 0.02))::numeric, 2);
      END IF;

      v_station := v_stations[((d + v_slot) % 4) + 1];

      INSERT INTO fuel_receipts (shift_id, vehicle_id, liters, total_uah, station, receipt_at, ai_result)
      VALUES (
        v_shift_id, v_veh_id, v_liters,
        round((v_liters * 54.50)::numeric, 2),
        v_station,
        v_day + time '14:15' + ((v_slot - 1) * interval '20 minutes'),
        jsonb_build_object(
          'is_readable', true,
          'liters', v_liters,
          'price_per_liter', 54.50,
          'total_uah', round((v_liters * 54.50)::numeric, 2),
          'station', v_station,
          'confidence', 0.95
        )
      );

      INSERT INTO vehicle_events (ts, vehicle_id, module, type, payload)
      VALUES (
        v_day + time '05:45' + ((v_slot - 1) * interval '20 minutes'),
        v_veh_id, 'm1', 'ADMITTED',
        jsonb_build_object('shift_id', v_shift_id, 'odometer_km', v_odo_start)
      );
    END LOOP;
  END LOOP;

  -- 4 історичні відмови в допуску (для графіка допусків/відмов у Grafana)
  FOR r IN (
    SELECT * FROM (VALUES
      (3,  '310', 8,  'Критичний індикатор на панелі: oil_pressure', '{"шини":"ok","гальма":"ok","світло":"ok","рідини":"problem","салон":"ok"}'::jsonb, '["oil_pressure"]'::jsonb),
      (7,  '418', 11, 'Проблема з гальмами за чеклістом',            '{"шини":"ok","гальма":"problem","світло":"ok","рідини":"ok","салон":"ok"}'::jsonb,  '["brakes"]'::jsonb),
      (11, '416', 12, 'Прострочена страховка',                       '{"шини":"ok","гальма":"ok","світло":"ok","рідини":"ok","салон":"ok"}'::jsonb,       '[]'::jsonb),
      (15, '308', 14, 'Критичний індикатор на панелі: overheating',  '{"шини":"ok","гальма":"ok","світло":"ok","рідини":"problem","салон":"ok"}'::jsonb,  '["overheating"]'::jsonb)
    ) AS t(days_ago, board_no, drv_id, reason, chk, inds)
  ) LOOP
    SELECT id, odometer_km INTO v_veh_id, v_odo_now FROM vehicles WHERE board_no = r.board_no;

    INSERT INTO shifts (vehicle_id, driver_id, started_at, ended_at, odometer_start, admitted, reject_reason)
    VALUES (
      v_veh_id, r.drv_id,
      (CURRENT_DATE - r.days_ago) + time '05:50',
      (CURRENT_DATE - r.days_ago) + time '05:55',
      v_odo_now - r.days_ago * 150, false, r.reason
    )
    RETURNING id INTO v_rej_shift;

    INSERT INTO inspections (shift_id, checklist, ai_result, created_at)
    VALUES (
      v_rej_shift, r.chk,
      jsonb_build_object('is_readable', true, 'odometer_km', v_odo_now - r.days_ago * 150, 'indicators', r.inds, 'confidence', 0.94, 'notes', r.reason),
      (CURRENT_DATE - r.days_ago) + time '05:50'
    );

    INSERT INTO vehicle_events (ts, vehicle_id, module, type, payload)
    VALUES (
      (CURRENT_DATE - r.days_ago) + time '05:50',
      v_veh_id, 'm1', 'NOT_ADMITTED',
      jsonb_build_object('shift_id', v_rej_shift, 'reason', r.reason)
    );
  END LOOP;
END $$;