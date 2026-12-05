# icon-protools-bridge

Мост iCON P1-Nano ⇄ Pro Tools (HUI) с выделением дорожек через PTSL, точной стерео-панорамой
(баланс / ширина / L-R) и колесом-навигацией по таймлайну.

- `huibridge/` — мост (Swift, CoreMIDI): держатель порта `huiport.swift` + логика `huicore.swift`, тесты, автозапуск. Подробно — `huibridge/README.md`.
- `ptsl/` — клиент Pro Tools Scripting Library на чистом Python (без grpcio/protobuf) и помощник `ptslwatch.py`.

Сборка: `cd huibridge && swiftc -O huiport.swift -o huibridge && swiftc -O huicore.swift -o huicore && swiftc -O huitest.swift -o huitest && swiftc -O huisend.swift -o huisend`.
