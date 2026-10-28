-- Мінімальні стартові дані, щоб усе запускалось. Повний набір (25 автобусів, 35 працівників,
-- 5 маршрутів, історія за 2–3 тижні) — завдання модуля М1. Дані навчальні, координати умовні.

INSERT INTO vehicle_models (name, capacity, fuel_norm_l100, service_interval_km) VALUES
  ('Електрон А185', 100, 32.0, 15000),
  ('МАЗ 203',       102, 34.0, 15000),
  ('Атаман А092',    67, 24.0, 12000);

INSERT INTO vehicles (board_no, plate, model_id, odometer_km, next_service_km, insurance_until, inspection_until, status) VALUES
  ('204', 'BC 1204 AA', 1, 249850, 250000, CURRENT_DATE + 120, CURRENT_DATE + 200, 'НА_БАЗІ'),
  ('117', 'BC 1117 AA', 1, 180300, 195000, CURRENT_DATE + 90,  CURRENT_DATE + 150, 'ГОТОВИЙ'),
  ('305', 'BC 1305 AA', 2, 312000, 315000, CURRENT_DATE + 10,  CURRENT_DATE + 60,  'НА_БАЗІ'),
  ('412', 'BC 1412 AA', 3,  98000, 108000, CURRENT_DATE + 200, CURRENT_DATE + 300, 'НА_БАЗІ'),
  ('418', 'BC 1418 AA', 3, 101500, 108000, CURRENT_DATE + 180, CURRENT_DATE + 280, 'У_РЕМОНТІ');

INSERT INTO staff (full_name, role, license_cat, is_reserve) VALUES
  ('Водій Тестовий 1', 'driver', 'D', false),
  ('Водій Тестовий 2', 'driver', 'D', false),
  ('Водій Резервний',  'driver', 'D', true),
  ('Механік Тестовий', 'mechanic', NULL, false),
  ('Диспетчер Тестовий','dispatcher', NULL, false),
  ('Керівник Тестовий','manager', NULL, false);
-- tg_chat_id кожен вписує свій для тестового бота:
-- UPDATE staff SET tg_chat_id = <твій chat_id> WHERE full_name = 'Водій Тестовий 1';

INSERT INTO routes (number, name, departures_per_day, trips_per_shift) VALUES
  ('Т1', 'Тестовий маршрут: Центр – Сихів', 4, 8);

INSERT INTO stops (route_id, seq, name, lat, lon, is_terminal) VALUES
  (1, 1, 'Кінцева «Центр»',     49.8397, 24.0297, true),
  (1, 2, 'Зупинка 2',           49.8320, 24.0350, false),
  (1, 3, 'Зупинка 3',           49.8200, 24.0420, false),
  (1, 4, 'Зупинка 4',           49.8050, 24.0500, false),
  (1, 5, 'Кінцева «Сихів»',     49.7930, 24.0580, true);

-- наряд на сьогодні, щоб працювали v_current_assignment і М1
INSERT INTO assignments (work_date, route_id, departure_no, vehicle_id, driver_id, planned_start, planned_end, status) VALUES
  (CURRENT_DATE, 1, 1, 1, 1, CURRENT_DATE + time '06:30', CURRENT_DATE + time '15:00', 'confirmed'),
  (CURRENT_DATE, 1, 2, 3, 2, CURRENT_DATE + time '07:00', CURRENT_DATE + time '15:30', 'confirmed');

INSERT INTO parts (name, model_id, qty, min_qty, price_uah) VALUES
  ('Колодки гальмівні передні', 1, 4, 2, 2800),
  ('Колодки гальмівні передні', 2, 2, 2, 3100),
  ('Стійка стабілізатора',      NULL, 6, 2, 950),
  ('Лампа фари H7',             NULL, 20, 5, 120),
  ('Фільтр масляний',           3, 3, 2, 650);
