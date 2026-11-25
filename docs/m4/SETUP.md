# М4: що додати до налаштування (~15 хв)

Спершу виконайте `docs/m2/SETUP.md`: середовище, credentials і скрипти в обох модулів спільні.

| Що | Де взяти | Куди |
|---|---|---|
| Бот пасажирів (**окремий** від бота персоналу) | @BotFather → `/newbot` | `.env`: `TG_PASSENGER_BOT_TOKEN`, `TG_PASSENGER_BOT_USERNAME` → credential «LBP Telegram (бот пасажирів)» |
| Ключ Gemini | aistudio.google.com → **Get API key** (пошта НУЛП) | `.env`: `GEMINI_API_KEY_M4` → credential «LBP Gemini M4» |
| Канал маршруту | Telegram → новий публічний канал (напр. `@lbp_route_t1`) → Адміністратори → додати бота пасажирів із правом публікації | `UPDATE routes SET tg_channel = '@lbp_route_t1' WHERE number = 'Т1';` або для всіх маршрутів одразу: `UPDATE app_config SET value = '@lbp_route_t1' WHERE key = 'm4.default_channel';` |

Для приватного каналу потрібен id `-100…`: перешліть будь-який пост із каналу боту @userinfobot.

```bash
./scripts/n8n_import.sh                   # якщо додали ключі М4 після першого імпорту
python3 scripts/m4_eval.py                # точність на 20 зверненнях (потрібно ≥ 17)
pip install reportlab                     # один раз
python3 scripts/m4_qr_pdf.py              # qr_codes.pdf — усі автобуси, 6 на аркуш A4
python3 scripts/m4_qr_pdf.py --single 204 # великий QR для слайда / демо
```

Інші налаштування М4 зберігаються в `app_config`: `m4.rate_limit_per_hour`, `m4.session_hours`, `m4.gemini_model`, `m4.lost_found_office`.

## Перевірка руками (5 хв)

1. Відскануйте `qr_204.pdf`. Бот має відповісти «Ви в автобусі №204, маршрут Т1…». Маршрут з'являється, лише коли №204 має наряд на сьогодні (`m2_dev_demo_reset`).
2. Напишіть «не працює кондиціонер». Має прийти відповідь «Передали в ремонтну службу, заявка №…», а в `tickets` з'явиться рядок із `source = 'passenger'`.
3. Напишіть «забула синю парасольку». Водій №204 отримає кнопки «Знайшов / Не знайшов». Якщо в нього немає Telegram, кнопки отримає диспетчер.
4. Надішліть голосове або фото. Вони теж класифікуються.
5. Демо-заміна з `docs/m2/DEMO.md` має завершитися повідомленням у каналі.

| Симптом | Що зробити |
|---|---|
| Бот пасажирів мовчить | Перевірте, що `M4 · Бот пасажирів` опубліковано, і що в credential «LBP Telegram (бот пасажирів)» токен саме бота пасажирів |
| Усе класифікується як «інше» | Невірний ключ у «LBP Gemini M4» або застаріла модель (`app_config m4.gemini_model`). Подивіться execution, вузол «Gemini: класифікація» |
| У канал нічого не приходить | Бот пасажирів не адміністратор каналу, або канал не задано (`routes.tg_channel` / `m4.default_channel`) |
