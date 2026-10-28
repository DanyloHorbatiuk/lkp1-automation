# Лінія без простоїв — ЛК «АТП №1»

Командний проєкт з дисципліни «Інформаційні технології розумного підприємства».
Автоматизація циклу автобуса: випуск на лінію → маршрут → несправність → ремонт → повернення.

Модулі: **М1** Випуск на лінію · **М2** Диспетчеризація · **М3** Ремзона · **М4** Пасажири.
Стек: n8n, PostgreSQL, Grafana, Telegram, Gemini, OpenRouteService.

## Запуск
```bash
cp .env.example .env              # заповнити паролі й домен ngrok
docker compose up -d              # n8n :5678, Grafana :3000, PostgreSQL :5432
docker compose --profile tunnel up -d   # тунель ngrok для Telegram
```
Схема і стартові дані з `db/` застосовуються автоматично при першому запуску.
Оновити базу після змін у `db/`: `docker compose down -v && docker compose up -d` (видаляє локальні дані).

У n8n credentials для PostgreSQL: host `postgres`, port `5432`, дані з `.env`.

## Структура
- `db/` — схема і тестові дані
- `docs/contracts.md` — вебхуки й формати між модулями
- `prompts/` — промпти й JSON-схеми ШІ
- `workflows/` — експорт workflows за модулями
- `grafana/` — підключення бази до Grafana

## Правила
Працюємо лише у своїх workflows. Зміни в `db/` і `docs/contracts.md` — після згоди в чаті.
`.env`, токени й ключі не комітимо.
