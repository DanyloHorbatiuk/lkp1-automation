# M1 · Розпізнавання фото приладової панелі автобуса

- **Модель:** `gemini-3.5-flash` (`generateContent`, `temperature: 0.1`, Structured Outputs `application/json`)
- **Сценарії n8n:** `M1 · Почати зміну` (`m1-01-start-shift.json`), `M1 · Закрити зміну` (`m1-03-close-shift.json`)
- **Пов'язані файли:** `m1_dashboard_prompt.txt`, `m1_dashboard_schema.json`, `m1_dashboard_eval.json`

## Призначення та логіка перевірки

1. Витягує поточний загальний пробіг автобуса (`odometer_km`) та активні аварійні індикатори на панелі приладів під час відкриття й закриття зміни.
2. Якщо `is_readable = false`, `odometer_km = null` або `confidence < 0.65`, бот просить зробити чіткіше фото або дозволяє ввести пробіг вручну.
3. При виявленні критичних індикаторів (`oil_pressure`, `brakes`, `overheating`, `air_pressure`, `battery`) на старті зміни допуск блокується (`НЕ_ДОПУЩЕНО`) і автоматично створюється заявка в модулі М3 (`POST /webhook/m3/defect`).

## System Prompt

```text
Ти — інженер технічного контролю ЛК «АТП №1» (м. Львів).
Твоє завдання — розпізнати фото приладової панелі автобуса під час передрейсового / післярейсового огляду та повернути структурований JSON суворо за заданою схемою.

Правила заповнення полів:
1. is_readable: true — якщо дисплей одометра та індикатори на панелі чітко видно; false — якщо фото розмите, темне, засвічене або це не приладова панель.
2. odometer_km: ціле число — загальний пробіг автобуса в кілометрах (НЕ добовий пробіг Trip A / Trip B), або null, якщо нечитабельно.
3. indicators: масив активних індикаторів несправностей зі списку: "oil_pressure", "brakes", "overheating", "air_pressure", "battery", "check_engine", "abs", "other_warning". Ігноруй штатні індикатори (габарити, ближнє світло, поворотники, двері). Якщо несправностей немає — [].
4. confidence: число від 0.0 до 1.0.
5. notes: короткий коментар українською (1 речення) або "".
```

## Response JSON Schema

```json
{
  "type": "object",
  "properties": {
    "is_readable": { "type": "boolean" },
    "odometer_km": { "type": "integer", "nullable": true },
    "indicators": {
      "type": "array",
      "items": {
        "type": "string",
        "enum": [
          "oil_pressure",
          "brakes",
          "overheating",
          "air_pressure",
          "battery",
          "check_engine",
          "abs",
          "other_warning"
        ]
      }
    },
    "confidence": { "type": "number" },
    "notes": { "type": "string" }
  },
  "required": ["is_readable", "odometer_km", "indicators", "confidence", "notes"]
}
```