#!/bin/bash
# selftest.sh — полный прогон моста через тестовый вход (нужны: Pro Tools с открытой сессией, мост в автозапуске).
# Трогает панораму/курсор выделенных дорожек и возвращает всё как было (стерео — края, моно — центр).
#   ./selftest.sh "<стерео-дорожка>" "<моно-дорожка>"
cd "$(dirname "$0")"
ST="${1:-31 - Additional Instruments 1}"; MO="${2:-Audio 2}"
P(){ python3 pantest.py "$@"; }
SEL(){ python3 -I ../ptsl/seltest.py "$1" >/dev/null; sleep 1.3; }
Q(){ python3 -I - <<'EOF'
import sys; sys.path.insert(0, '../ptsl'); import ptslmini
c = ptslmini.Client(); c.connect(); print(c._call('GetTimelineSelection', {'time_scale': 'BarsBeats'})['in_time'].replace(' ', ''))
EOF
}
ok=0; bad=0
chk(){ if [ "$2" = "$3" ]; then echo "  OK   $1 = $2"; ok=$((ok+1)); else echo "  FAIL $1 = $2 (ждали $3)"; bad=$((bad+1)); fi; }

echo "== выделение и банк"
for t in "DRUM BUS" "17 - Guitar Doubled" "Audio 1" "08 - Drums 8" "$ST"; do
  SEL "$t"; chk "«$t» на канале 1" "$(tail -1 huibridge-agent.log | grep -c "«$t» на канале 1")" 1
done

echo "== стерео «$ST»"
P btn 112 >/dev/null; P push; chk "сброс" "$(P lr)" "L=01 R=0B"
P spin 30; chk "баланс +30" "$(P lr)" "L=04 R=0B"
P spin -30; chk "баланс -30" "$(P lr)" "L=01 R=0B"
P spin -45; P spin 45; chk "баланс через упор" "$(P lr)" "L=01 R=0B"
P btn 113 >/dev/null; P spin -50; chk "ширина в моно" "$(P lr)" "L=46 R=46"
P spin 50; chk "ширина обратно" "$(P lr)" "L=01 R=0B"
P btn 114 >/dev/null; P spin 50; chk "L/R: L в центр" "$(P lr)" "L=46 R=0B"
P push; P spin -50; chk "L/R: R в центр" "$(P lr)" "L=46 R=46"
P spin 50; P push; P spin -50; chk "L/R: обратно" "$(P lr)" "L=01 R=0B"
P btn 112 >/dev/null

echo "== моно «$MO»"
SEL "$MO"; P push; chk "сброс в центр" "$(P lr | cut -c1-4)" "L=46"
P spin 12; chk "+12" "$(P lr | cut -c1-4)" "L=07"
P push; chk "нажатие = центр" "$(P lr | cut -c1-4)" "L=46"

echo "== колесо"
a=$(Q); ./huitest 0.3 "B0 0D 41" >/dev/null; sleep 0.4; b=$(Q); ./huitest 0.3 "B0 0D 01" >/dev/null; sleep 0.4; c=$(Q)
[ "$a" != "$b" ] && [ "$a" = "$c" -o "${c##*|}" = "000" ] && { echo "  OK   колесо: $a → $b → $c"; ok=$((ok+1)); } || { echo "  FAIL колесо: $a → $b → $c"; bad=$((bad+1)); }

SEL "$ST"
echo "== итог: OK $ok, FAIL $bad"
