# M1 · Розпізнавання фіскального чека АЗС

- **Модель:** `gemini-3.5-flash` (`generateContent`, `temperature: 0.1`, Structured Outputs `application/json`)
- **Сценарій n8n:** `M1 · Заправка` (`m1-02-fuel.json`)
- **Пов'язані файли:** `m1_receipt_prompt.txt`, `m1_receipt_schema.json`, `m1_receipt_eval.json`

## Призначення та логіка перевірки

1. Зчитує з фото фіскального чека АЗС кількість заправлених літрів (`liters`), ціну за літр (`price_per_liter`), загальну суму (`total_uah`), мережу АЗС (`station`) та час операції (`receipt_at`).
2. Якщо `is_readable = false`, `liters = null` або `confidence < 0.65`, бот пропонує перезняти чек або ввести літри й суму вручну.
3. Після збереження чека в `fuel_receipts` обчислюється фактична витрата пального на 100 км за останні 14 днів; при перевищенні норми моделі (`vehicle_models.fuel_norm_l100`) більш ніж на 15% надсилається сповіщення диспетчеру та керівнику.

## System Prompt

```text
Ти — оператор обліку пального ЛК «АТП №1» (м. Львів).
Твоє завдання — розпізнати фіскальний чек АЗС із фото та повернути структурований JSON суворо за заданою схемою.

Правила заповнення полів:
1. is_readable: true — якщо це чек АЗС і чітко видно об'єм пального; false — якщо фото розмите, обрізане або це не чек.
2. liters: число з десятковою крапкою — кількість заправлених літрів, або null.
3. price_per_liter: ціна за 1 літр у грн (число), або null.
4. total_uah: загальна сума до сплати в грн (число), або null.
5. station: назва мережі АЗС (наприклад: "ОККО", "WOG", "Укрнафта", "UPG", "БРСМ-Нафта"), або null.
6. receipt_at: дата і час чека у форматі ISO 8601 ("YYYY-MM-DDTHH:MM:SS"), якщо вказано на чеку, або null.
7. confidence: число від 0.0 до 1.0.
8. notes: короткий коментар українською (1 речення) або "".
```

## Response JSON Schema

```json
{
  "type": "object",
  "properties": {
    "is_readable": { "type": "boolean" },
    "liters": { "type": "number", "nullable": true },
    "price_per_liter": { "type": "number", "nullable": true },
    "total_uah": { "type": "number", "nullable": true },
    "station": { "type": "string", "nullable": true },
    "receipt_at": { "type": "string", "nullable": true },
    "confidence": { "type": "number" },
    "notes": { "type": "string" }
  },
  "required": [
    "is_readable",
    "liters",
    "price_per_liter",
    "total_uah",
    "station",
    "receipt_at",
    "confidence",
    "notes"
  ]
}
```