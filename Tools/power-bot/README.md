# power-bot — «есть ли свет дома»

Telegram-бот на Raspberry Pi и read-only API для Mac Utils. Node 20+, одна зависимость (`grammy`).
О самом доме в коде ничего нет: всё в `.env` (образец — `.env.example`).

## Как определяется свет
- Основной датчик — лампочка Tapo с прямым питанием, резервный — роутер (Wi-Fi) на ИБП.
- Смена принимается после `CONFIRM_CHECKS` проверок подряд.
- Лампа не в сети `BULB_STALE_HOURS` часов при роутере в сети — дальше проверка по роутеру (точность ниже).
- Ошибка облака Tapo состояние не меняет; через 10 минут — сообщение админу.

## Данные
`state.json` пишется атомарно (временный файл → `rename`), прошлая версия — `state.json.bak`. Порченый файл не затирается:
он остаётся как `state.json.corrupt-…`, берётся копия, админу — сообщение. Если проверок не было дольше трёх интервалов
(бот стоял, облако не отвечало), промежуток отмечается как «нет данных».

## API (только чтение)
Слушает только адрес Tailscale (`API_HOST=tailscale`), порт `API_PORT`, нужен `Authorization: Bearer <API_TOKEN>`
(от 32 знаков; без него API выключен). Только `GET`. Время — ISO 8601 (UTC). Ответы с `ETag`.
Id чатов, имён, адреса и id устройств в ответах нет.

| Запрос | Что отдаёт |
|---|---|
| `/v1/status` | `power`: `on` / `off` / `unknown` (`reason`: `starting` / `stale`), `since`, `source` (`lamp` / `router`), `sensors`, `cloud`, `next`, `group`; до первой проверки — 503 |
| `/v1/schedule` | все дни графика и отключения, склеенные через полночь |
| `/v1/schedule?date=YYYY-MM-DD` | один день (дата дома); `status`: `applies` / `waiting` / `emergency` |
| `/v1/history?days=1…14` | отключения (`end: null` — идёт) и промежутки «нет данных» |
| `/v1/events` | SSE: `power`, `schedule`; `Last-Event-ID` — пропущенное (последние 50) |

## Тесты
`npm test` (`node --test`), сеть и пакеты не нужны.

## Обновление на Pi
Только после слияния и разрешения владельца. `APP` — папка бота.

```bash
cp -a "$APP" "$APP.bak-$(date +%F)"                       # вместе с .env и state.json
# скопировать из репозитория: *.mjs, lib/, tools/, test/, package.json, package-lock.json
# НЕ трогать: .env, state.json, tapo-session.json, tapo-ca.pem
cd "$APP"
node tools/migrate-env.mjs "$APP.bak-$(date +%F)" .env     # допишет настройки и токен API, значения не печатает
node --test
ss -ltn | grep ':8787 ' || echo "порт свободен"            # до перезапуска
pm2 restart power-bot && pm2 describe power-bot && pm2 logs power-bot --lines 30 --nostream
```
Проверить API с другой машины в Tailscale: `curl -H "Authorization: Bearer …" http://<адрес>:8787/v1/status`.
Откат: вернуть файлы из `.bak-<дата>` (кроме `state.json`, если он уже обновлён и читается старым кодом) и `pm2 restart power-bot`.

## Известные ограничения (правила определения света не менялись)
- Лампу выключили выключателем — это «свет пропал».
- Отключение дольше `BULB_STALE_HOURS`, пока роутер жив от ИБП, — ложное «свет появился».
- Минуты слотов Yasno прибавляются к полуночи как прошедшие: в сутки перевода часов график может сдвинуться на час.
