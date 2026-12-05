#!/bin/bash
# Сборка моста (нужны Xcode Command Line Tools: xcode-select --install)
set -e
cd "$(dirname "$0")"
swiftc -O huiport.swift -o huibridge      # держатель порта (его запускает автозапуск)
swiftc -O huicore.swift -o huicore        # логика (держатель запускает и перезапускает её сам)
swiftc -O huitest.swift -o huitest        # тесты
swiftc -O huisend.swift -o huisend
echo "Готово: huibridge, huicore, huitest, huisend"
