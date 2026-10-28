-- Спільна схема БД проєкту «Лінія без простоїв» (ЛК «АТП №1»).
-- Змінюємо ЛИШЕ за згодою команди; кожна зміна = новий файл db/migrations/NNN_опис.sql.

-- ---------- Довідники ----------
CREATE TABLE vehicle_models (
  id              SERIAL PRIMARY KEY,
  name            TEXT NOT NULL UNIQUE,          -- напр. «Електрон А185»
  capacity        INT  NOT NULL,                  -- місткість, пасажирів
  fuel_norm_l100  NUMERIC(5,1) NOT NULL,          -- норма пального, л/100 км
  service_interval_km INT NOT NULL DEFAULT 15000  -- інтервал ТО
);

CREATE TABLE vehicles (
  id               SERIAL PRIMARY KEY,
  board_no         TEXT NOT NULL UNIQUE,          -- бортовий номер, напр. '204'
  plate            TEXT UNIQUE,                   -- держномер
  model_id         INT  NOT NULL REFERENCES vehicle_models(id),
  odometer_km      INT  NOT NULL DEFAULT 0,
  next_service_km  INT  NOT NULL,                 -- пробіг наступного ТО
  insurance_until  DATE,
  inspection_until DATE,
  status           TEXT NOT NULL DEFAULT 'НА_БАЗІ' CHECK (status IN
                   ('НА_БАЗІ','ДОПУЩЕНО','НЕ_ДОПУЩЕНО','НА_ЛІНІЇ','ЗНЯТО_З_ЛІНІЇ','У_РЕМОНТІ','ГОТОВИЙ'))
);

CREATE TABLE staff (
  id            SERIAL PRIMARY KEY,
  full_name     TEXT NOT NULL,
  role          TEXT NOT NULL CHECK (role IN ('driver','mechanic','dispatcher','manager')),
  tg_chat_id    BIGINT UNIQUE,                    -- заповнюється при першому /start
  license_cat   TEXT,                             -- категорія прав (для водіїв)
  is_reserve    BOOLEAN NOT NULL DEFAULT false,   -- резервний водій
  active        BOOLEAN NOT NULL DEFAULT true
);

CREATE TABLE routes (
  id                 SERIAL PRIMARY KEY,
  number             TEXT NOT NULL UNIQUE,        -- номер маршруту
  name               TEXT NOT NULL,
  departures_per_day INT  NOT NULL DEFAULT 4,     -- кількість виходів
  trips_per_shift    INT  NOT NULL DEFAULT 8,     -- рейсів за зміну на вихід
  tg_channel         TEXT                         -- канал інформування пасажирів (М4)
);

CREATE TABLE stops (
  id          SERIAL PRIMARY KEY,
  route_id    INT  NOT NULL REFERENCES routes(id) ON DELETE CASCADE,
  seq         INT  NOT NULL,
  name        TEXT NOT NULL,
  lat         DOUBLE PRECISION NOT NULL,
  lon         DOUBLE PRECISION NOT NULL,
  is_terminal BOOLEAN NOT NULL DEFAULT false,
  UNIQUE (route_id, seq)
);

-- ---------- М2: наряд, рейси, позиції ----------
CREATE TABLE assignments (
  id            SERIAL PRIMARY KEY,
  work_date     DATE NOT NULL,
  route_id      INT  NOT NULL REFERENCES routes(id),
  departure_no  INT  NOT NULL,                    -- номер виходу
  vehicle_id    INT  REFERENCES vehicles(id),
  driver_id     INT  REFERENCES staff(id),
  planned_start TIMESTAMPTZ NOT NULL,
  planned_end   TIMESTAMPTZ NOT NULL,
  status        TEXT NOT NULL DEFAULT 'planned' CHECK (status IN
                ('planned','confirmed','active','done','replaced','missed')),
  replaced_by   INT  REFERENCES assignments(id)
);
CREATE INDEX ON assignments (work_date, status);

CREATE TABLE trips (
  id            SERIAL PRIMARY KEY,
  assignment_id INT NOT NULL REFERENCES assignments(id),
  planned_at    TIMESTAMPTZ NOT NULL,
  done_at       TIMESTAMPTZ,
  status        TEXT NOT NULL DEFAULT 'planned' CHECK (status IN ('planned','done','missed'))
);

CREATE TABLE positions (
  id         BIGSERIAL PRIMARY KEY,
  vehicle_id INT NOT NULL REFERENCES vehicles(id),
  ts         TIMESTAMPTZ NOT NULL DEFAULT now(),
  lat        DOUBLE PRECISION NOT NULL,
  lon        DOUBLE PRECISION NOT NULL
);
CREATE INDEX ON positions (vehicle_id, ts DESC);

-- ---------- М1: зміни, огляди, пальне ----------
CREATE TABLE shifts (
  id              SERIAL PRIMARY KEY,
  assignment_id   INT REFERENCES assignments(id),
  vehicle_id      INT NOT NULL REFERENCES vehicles(id),
  driver_id       INT NOT NULL REFERENCES staff(id),
  started_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  ended_at        TIMESTAMPTZ,
  odometer_start  INT,
  odometer_end    INT,
  admitted        BOOLEAN,
  reject_reason   TEXT
);

CREATE TABLE inspections (
  id         SERIAL PRIMARY KEY,
  shift_id   INT NOT NULL REFERENCES shifts(id),
  checklist  JSONB NOT NULL DEFAULT '{}',          -- {"шини":"ok","гальма":"problem",...}
  photo_url  TEXT,
  ai_result  JSONB,                                -- відповідь Gemini
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE fuel_receipts (
  id          SERIAL PRIMARY KEY,
  shift_id    INT REFERENCES shifts(id),
  vehicle_id  INT NOT NULL REFERENCES vehicles(id),
  liters      NUMERIC(7,2) NOT NULL,
  total_uah   NUMERIC(9,2),
  station     TEXT,
  receipt_at  TIMESTAMPTZ,
  photo_url   TEXT,
  ai_result   JSONB
);

-- ---------- М3: заявки, склад ----------
CREATE TABLE tickets (
  id            SERIAL PRIMARY KEY,
  vehicle_id    INT NOT NULL REFERENCES vehicles(id),
  source        TEXT NOT NULL CHECK (source IN ('driver','passenger','inspection','planned_to')),
  reporter_id   INT REFERENCES staff(id),
  text          TEXT,                              -- опис / транскрипт
  photo_url     TEXT,
  node          TEXT,                              -- гальма, ходова, двигун ...
  severity      TEXT CHECK (severity IN ('CRITICAL','PLAN_TONIGHT','PLAN_TO')),
  est_hours     NUMERIC(4,1),
  ai_result     JSONB,
  status        TEXT NOT NULL DEFAULT 'new' CHECK (status IN
                ('new','waiting_parts','scheduled','in_progress','done','cancelled')),
  calendar_event_id TEXT,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  closed_at     TIMESTAMPTZ
);
CREATE INDEX ON tickets (vehicle_id, status);

CREATE TABLE parts (
  id          SERIAL PRIMARY KEY,
  name        TEXT NOT NULL,
  model_id    INT REFERENCES vehicle_models(id),   -- NULL = універсальна
  qty         INT NOT NULL DEFAULT 0,
  reserved    INT NOT NULL DEFAULT 0,
  min_qty     INT NOT NULL DEFAULT 1,
  price_uah   NUMERIC(9,2)
);

CREATE TABLE ticket_parts (
  ticket_id INT NOT NULL REFERENCES tickets(id) ON DELETE CASCADE,
  part_id   INT NOT NULL REFERENCES parts(id),
  qty       INT NOT NULL DEFAULT 1,
  PRIMARY KEY (ticket_id, part_id)
);

-- ---------- М4: пасажири ----------
CREATE TABLE passenger_reports (
  id          SERIAL PRIMARY KEY,
  vehicle_id  INT NOT NULL REFERENCES vehicles(id),
  route_id    INT REFERENCES routes(id),
  driver_id   INT REFERENCES staff(id),
  chat_id     BIGINT,                              -- лише для відповіді пасажиру
  text        TEXT NOT NULL,
  category    TEXT CHECK (category IN ('DEFECT','SAFETY','LOST_ITEM','THANKS','OTHER')),
  urgency     TEXT CHECK (urgency IN ('high','normal')),
  ai_result   JSONB,
  ticket_id   INT REFERENCES tickets(id),
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE lost_items (
  id          SERIAL PRIMARY KEY,
  report_id   INT NOT NULL REFERENCES passenger_reports(id),
  description TEXT NOT NULL,
  status      TEXT NOT NULL DEFAULT 'searching' CHECK (status IN ('searching','found','not_found','returned'))
);

-- ---------- Спільне ----------
CREATE TABLE vehicle_events (
  id         BIGSERIAL PRIMARY KEY,
  ts         TIMESTAMPTZ NOT NULL DEFAULT now(),
  vehicle_id INT NOT NULL REFERENCES vehicles(id),
  module     TEXT NOT NULL CHECK (module IN ('m1','m2','m3','m4')),
  type       TEXT NOT NULL,      -- ADMITTED, NOT_ADMITTED, ON_LINE, PULLED, IN_REPAIR, READY, REPLACED, PASSENGER_REPORT ...
  payload    JSONB NOT NULL DEFAULT '{}'
);
CREATE INDEX ON vehicle_events (vehicle_id, ts DESC);

CREATE TABLE bot_state (
  chat_id    BIGINT PRIMARY KEY,
  module     TEXT,                -- m1 / m2 / m3 / m4: хто зараз веде діалог
  step       TEXT,                -- напр. 'awaiting_dash_photo'
  context    JSONB NOT NULL DEFAULT '{}',
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ---------- Представлення для обміну між модулями ----------
-- М2 → М4, М3: хто зараз на борту (сьогоднішній активний / підтверджений наряд)
CREATE VIEW v_current_assignment AS
SELECT DISTINCT ON (a.vehicle_id)
       a.vehicle_id, v.board_no, a.id AS assignment_id, a.route_id, r.number AS route_number,
       a.departure_no, a.driver_id, s.full_name AS driver_name, s.tg_chat_id AS driver_chat_id
FROM assignments a
JOIN vehicles v ON v.id = a.vehicle_id
JOIN routes   r ON r.id = a.route_id
LEFT JOIN staff s ON s.id = a.driver_id
WHERE a.work_date = CURRENT_DATE AND a.status IN ('confirmed','active')
ORDER BY a.vehicle_id, a.planned_start DESC;

-- М3 → М1: відкриті критичні заявки (блокують допуск)
CREATE VIEW v_open_critical AS
SELECT t.id AS ticket_id, t.vehicle_id, v.board_no, t.node, t.text, t.created_at
FROM tickets t JOIN vehicles v ON v.id = t.vehicle_id
WHERE t.severity = 'CRITICAL' AND t.status NOT IN ('done','cancelled');
