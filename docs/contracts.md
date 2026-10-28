# Контракти між модулями

Модулі живуть в одному n8n, тому викликають один одного за адресою
`http://localhost:5678/webhook/...` (вузол HTTP Request, метод POST, JSON).
Назви й поля нижче змінюємо лише за згодою команди.

| Вебхук | Хто викликає | Хто обробляє |
|---|---|---|
| `POST /webhook/m3/defect` | М1, М4 | М3 |
| `POST /webhook/m2/vehicle-pulled` | М3 | М2 |
| `POST /webhook/m2/vehicle-ready` | М3 | М2 |
| `POST /webhook/m4/route-change` | М2 | М4 |

Представлення в БД: `v_current_assignment` (М2 → М3, М4), `v_open_critical` (М3 → М1).

## m3/defect — нова несправність
```json
{ "vehicle_id": 1, "source": "driver | passenger | inspection | planned_to",
  "text": "не працює кондиціонер", "photo_url": null, "reporter_chat_id": 123456789 }
```

## m2/vehicle-pulled — автобус знято з лінії
```json
{ "vehicle_id": 1, "ticket_id": 15, "lat": 49.8200, "lon": 24.0420 }
```

## m2/vehicle-ready — ремонт завершено
```json
{ "vehicle_id": 1, "ticket_id": 15 }
```

## m4/route-change — зміна на маршруті
```json
{ "route_id": 1, "vehicle_id": 2, "eta_min": 11,
  "text": "На маршруті Т1 автобус зійшов з лінії, резервний буде через 11 хв" }
```

## Як тестувати без інших модулів
Надіслати запит вручну:
```bash
curl -X POST http://localhost:5678/webhook-test/m3/defect \
  -H 'Content-Type: application/json' \
  -d '{"vehicle_id":1,"source":"passenger","text":"не працює кондиціонер"}'
```
(`webhook-test` — поки workflow не активований, `webhook` — після Publish.)

Вихідні виклики до чужих модулів поки що спрямовуй на свій workflow-заглушку
(Webhook з тим самим шляхом → Respond `{"ok": true}`) і видали його перед інтеграцією.

## Відповідь ШІ
Завжди JSON за схемою з `prompts/`. Рішення про допуск і зняття з лінії додатково
перевіряються правилами в коді (вузол Code).
