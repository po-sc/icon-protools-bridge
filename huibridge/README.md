# huibridge — iCON P1-Nano ⇄ Pro Tools (HUI)

Мост между контроллером iCON P1-Nano (слот DAW 2 = «iCON P1-Nano Порт 2») и Pro Tools.

## Что делает
- **Ping.** Прошивка P1-Nano в HUI не отвечает на ping Pro Tools → «unable to communicate with HUI». Отвечает мост.
- **Фейдер и ноб 1 — на выделенной дорожке.** Выделил дорожку в любом месте сессии — банк сдвигается так,
  что она на канале 1, следующие 7 — на нобах 2–8. Выделение узнаём через PTSL (Pro Tools Scripting Library).
- **Стерео-панорама, 3 режима** (кнопки на экране, страница User 2 = кнопка «5», 3-й ряд):
  Pan Bal (баланс, по умолчанию) · Pan Wide (ширина) · Pan L/R (одна сторона) · L <> R (сменить сторону).
  Нажатие ноба: в L/R — сменить сторону; в баланс/ширина — сброс (стерео: L/R в края, моно: центр).
- **Колесо — навигация по таймлайну** (когда Scrub/Shuttle выключены): щелчок = бит, быстро = такт;
  при остановленном транспорте. Со Scrub/Shuttle — штатно.

## Процессы
| файл | что |
|---|---|
| `huibridge` (`huiport.swift`) | держатель порта «P1 HUI Bridge» для Pro Tools; сам отвечает на ping; запускает и перезапускает `huicore` (в т.ч. когда файл пересобран). Почти никогда не перезапускается → Pro Tools не теряет связь. |
| `huicore` (`huicore.swift`) | вся логика; запускает помощника PTSL |
| `../ptsl/ptslwatch.py` | помощник PTSL: список дорожек, выделение, навигация колесом |
| `../ptsl/ptslmini.py` | минимальный клиент PTSL без зависимостей (HTTP/2 + gRPC + protobuf вручную) |

Автозапуск: LaunchAgent `com.poscripty.p1-huibridge` (`install-autostart.sh`, удалить — `--remove`).
Логи: `huibridge-agent.log` (события), `huibridge-icon.log` (всё, что прислал контроллер, без ping).

## Обновить логику
```bash
swiftc -O huicore.swift -o huicore     # держатель сам перезапустит huicore через ~2 с
```
Пересобирать `huibridge` (держатель) — только если менялся `huiport.swift`; после этого в Pro Tools
один раз Setup → Peripherals → OK.

## Тесты (без рук)
- `huitest <сек> "B0 …" …` — отправить в «P1 HUI Bridge TEST» (как от контроллера) и вывести, что ушло на контроллер («… MON»).
  Служебные: `F0 7D 01 F7` — Pan напрямую в PT; `F0 7D 02 cc vv … F7` — сырые `B0 cc vv` в PT.
- `pantest.py state|lr|turn|spin|push|btn|bank` — панорама/банк.
- `../ptsl/seltest.py "<дорожка>"` — выделить дорожку через PTSL.
- `measure.py` — как PT отрабатывает шаги V-pot разной величины/темпа.

## Pro Tools
Setup → MIDI → MIDI Input Devices: «P1 HUI Bridge» включён. Setup → Peripherals → MIDI Controllers #1:
HUI, Receive From / Send To = «P1 HUI Bridge», 8 каналов.
