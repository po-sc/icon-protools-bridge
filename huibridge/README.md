# huibridge — для разработки

Общее описание, установка и настройка — в [README в корне](../README.md).

## Файлы
| файл | что |
|---|---|
| `huiport.swift` → `huibridge` | держатель порта «P1 HUI Bridge»: ответ на ping, пересылка в huicore через «P1 HUI Link PT/Core», перезапуск huicore (упал → 1 с, файл пересобран → автоматически) |
| `huicore.swift` → `huicore` | логика: банк за выделением, фейдер, панорама, колесо, кнопки; запускает `../ptsl/ptslwatch.py` |
| `huitest.swift`, `huisend.swift` | тестовые утилиты: шлют в «P1 HUI Bridge TEST» (как от контроллера), читают «P1 HUI Bridge MON» (что ушло на контроллер) |
| `pantest.py` | `state` · `lr [k]` (реальные кольца L/R) · `turn N` · `spin N` (быстро по щелчку) · `push` · `btn 112..115` · `bank ±1/±8` |
| `measure.py` | замер, как Pro Tools отрабатывает шаги V-pot разной величины и темпа |
| `selftest.sh` | полный прогон (выделение, фейдер, панорама, колесо) |
| `build.sh`, `install-autostart.sh` | сборка и автозапуск (LaunchAgent `io.github.icon-protools-bridge`) |

Служебные сообщения тестового входа: `F0 7D 01 F7` — Pan напрямую в Pro Tools; `F0 7D 02 cc vv … F7` — сырые `B0 cc vv` в Pro Tools (мимо склейки).

## Обновить логику на ходу
```bash
swiftc -O huicore.swift -o huicore     # держатель сам перезапустит huicore через ~2 с, Pro Tools связь не теряет
```
`huibridge` (держатель) пересобирать только при изменении `huiport.swift`; после этого в Pro Tools один раз Setup → Peripherals → OK.

## Протокол HUI (что проверено)
- ping `90 00 00` → ответ `90 00 7F`; кнопки/лампы — зона `B0 0F/0C zz` + порт `B0 2F/2C 4p|0p`;
- фейдер `B0 0n hi` + `B0 2n lo`; V-pot `B0 4n vv` (бит 0x40 — вправо), кольцо `B0 1n` (01…0B, центр 46; моно на стороне R — 00);
- имена `F0 00 00 66 05 00 10 nn c c c c F7`, nn 8 — дисплей назначения («Pan »/«PanR»);
- зона 0x0A: канал ←/банк ←/канал →/банк → (порты 0–3), банк страничный; зона 0x0B порт 2 — Pan; 0x0C порт 1 — Default;
  0x0D порт 5/6 — Scrub/Shuttle; колесо — `B0 0D`; нажатие энкодера iCON — зона n порт 4, Select — порт 1, касание фейдера — порт 0.
