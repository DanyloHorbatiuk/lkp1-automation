# М2 (і М4): запуск локально

## 1. Ключі (≈20 хв, один раз)

| Що | Де взяти | У `.env` |
|---|---|---|
| Тестовий бот персоналу | Telegram → @BotFather → `/newbot` → токен | `TG_STAFF_BOT_TOKEN` |
| Бот пасажирів (М4) | @BotFather → `/newbot` (окремий бот) → токен і username | `TG_PASSENGER_BOT_TOKEN`, `TG_PASSENGER_BOT_USERNAME` |
| ngrok | dashboard.ngrok.com → **Your Authtoken**; **Domains** → безкоштовний статичний домен | `NGROK_AUTHTOKEN`, `NGROK_DOMAIN`, `WEBHOOK_URL=https://<домен>/` |
| OpenRouteService (М2) | openrouteservice.org → Dashboard → токен Standard | `ORS_API_KEY` |
| Gemini (М4) | aistudio.google.com → Get API key (пошта НУЛП) | `GEMINI_API_KEY_M4` |
| Ваш chat_id | бот @userinfobot | (див. крок 3) |

Ключі не потрапляють у контейнери і в git: `scripts/n8n_import.sh` переносить їх у зашифровані credentials n8n.

## 2. Запуск

```bash
cp .env.example .env                      # заповнити
docker compose up -d && docker compose --profile tunnel up -d
./scripts/db_migrate.sh --dev             # міграції М2/М4, маршрути, промпт; --dev — тестовий парк і історія
./scripts/n8n_import.sh                   # 5 credentials + workflows + публікація
```

Відкрийте http://localhost:5678 і створіть обліковий запис власника (лише першого разу). Якщо після цього бот не відповідає, ще раз запустіть `./scripts/n8n_import.sh`.

**Credentials вручну** (якщо не через скрипт): створіть у n8n credentials з **точно такими** назвами, а потім у кожному workflow відкрийте вузли з червоним значком і виберіть потрібний credential.

| Назва | Тип | Поля |
|---|---|---|
| `LBP Postgres` | Postgres | host `postgres`, база/користувач/пароль з `.env` |
| `LBP Telegram (бот персоналу)` | Telegram API | токен бота персоналу |
| `LBP Telegram (бот пасажирів)` | Telegram API | токен бота пасажирів |
| `LBP Gemini M4` | Google Gemini(PaLM) Api | API Key |
| `LBP OpenRouteService` | Header Auth | Name `Authorization`, Value — ключ ORS |

## 3. Хто ви в боті

У `db/seed.sql` є записи «Диспетчер Тестовий» і «Водій Резервний» (`is_reserve`). Впишіть свій chat_id:

```sql
UPDATE staff SET tg_chat_id = <ваш_id> WHERE full_name = 'Диспетчер Тестовий';
```

Далі в боті команда `/role driver` перемикає вас на «Водій Резервний», а `/role dispatcher` повертає назад. Команду вмикає `app_config m2.test_mode = true`.

Перевірка: напишіть боту `/start`. Він має відповісти «Вітаю, Диспетчер Тестовий (dispatcher)».

## 4. Налаштування М2 (без перезапуску)

```sql
SELECT * FROM app_config WHERE module IN ('m2', 'router');
UPDATE app_config SET value = '49.8170' WHERE key = 'm2.depot_lat';   -- уточнити депо
```

## Якщо щось не так

| Симптом | Що зробити |
|---|---|
| Бот мовчить | Перевірте http://localhost:4040: чи доходять запити від Telegram. `WEBHOOK_URL` має дорівнювати `https://<NGROK_DOMAIN>/`. Перезапустіть `docker compose restart n8n` |
| Вузол із червоним значком credential | Credential не створено або в нього інша назва (див. таблицю вище) |
| «Наряд на завтра» неповний | Мало водіїв (seed мінімальний; `--dev` додає тимчасових), або ввечері після демо-скидання діє правило 12 год відпочинку |
| Час доїзду «оцінка без ORS» | Порожній або невірний ключ у credential «LBP OpenRouteService». Заміна працює й без нього |
