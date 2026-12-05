#!/bin/bash
# selftest.sh — полный прогон моста через тестовый вход (нужны: Pro Tools с открытой сессией, мост запущен).
# Трогает панораму стерео- и моно-дорожки, громкость выделенной дорожки (возвращает) и курсор;
# в конце панорама — «по умолчанию» (стерео — края, моно — центр). Лучше запускать на тестовой сессии.
#   ./selftest.sh                                  — дорожки выберет сам (первая стерео и первая моно)
#   ./selftest.sh "<стерео-дорожка>" "<моно-дорожка>"
cd "$(dirname "$0")"
PICKS="$(python3 -I ../ptsl/selftest_pick.py)" || { echo "Pro Tools/PTSL недоступен"; exit 1; }
ST="${1:-$(sed -n 1p <<<"$PICKS")}"; MO="${2:-$(sed -n 2p <<<"$PICKS")}"
SPREAD=(); while IFS= read -r l; do SPREAD+=("$l"); done < <(sed -n '3,$p' <<<"$PICKS")

P(){ python3 pantest.py "$@"; }
SEL(){ python3 -I ../ptsl/seltest.py "$1" >/dev/null; sleep 1.3; }
Q(){ python3 -I ../ptsl/selftest_pick.py --cursor; }
FAD(){ ./huitest 1.2 "B0 0F 0A" "B0 2F 40" "B0 0F 0A" "B0 2F 00" "B0 0F 0A" "B0 2F 42" "B0 0F 0A" "B0 2F 02" | python3 -c "
import sys
hi=lo=None
for l in sys.stdin:
    b=[int(x,16) for x in l.split()]
    for i in range(len(b)-2):
        if b[i]==0xB0 and b[i+1]==0x00: hi=b[i+2]
        if b[i]==0xB0 and b[i+1]==0x20: lo=b[i+2]
print('%02X %02X'%(hi or 0, lo or 0))"; }
ok=0; bad=0
chk(){ if [ "$2" = "$3" ]; then echo "  OK   $1 = $2"; ok=$((ok+1)); else echo "  FAIL $1 = $2 (ждали $3)"; bad=$((bad+1)); fi; }

echo "== выделение и банк (дорожка — на канал 1)"
for t in "${SPREAD[@]}" "$ST"; do
  SEL "$t"; chk "«$t» на канале 1" "$(tail -1 huibridge-agent.log | grep -c "«$t» на канале 1")" 1
done

echo "== фейдер (с любого канала iCON → выделенная дорожка)"
orig=$(FAD)
./huitest 0.6 "B0 0F 05" "B0 2F 40" "B0 05 40" "B0 25 00" "B0 0F 05" "B0 2F 00" >/dev/null   # как iCON после Select на канале 6
chk "фейдер с канала 6 двигает выделенную" "$(FAD)" "40 00"
read -r H L <<<"$orig"
./huitest 0.6 "B0 0F 00" "B0 2F 40" "B0 00 $H" "B0 20 $L" "B0 0F 00" "B0 2F 00" >/dev/null
chk "громкость возвращена (старший байт)" "$(FAD | cut -c1-2)" "$H"

echo "== стерео «$ST»"
SEL "$ST"
P btn 112 >/dev/null; P push; chk "сброс" "$(P lr)" "L=01 R=0B"
P spin 30; chk "баланс +30" "$(P lr)" "L=04 R=0B"
P spin -30; chk "баланс -30" "$(P lr)" "L=01 R=0B"
P spin -45; P spin 45; chk "баланс через упор" "$(P lr)" "L=01 R=0B"
P turn -25; P turn 25; chk "баланс большими шагами" "$(P lr)" "L=01 R=0B"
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
[ "$a" != "$b" ] && [ -n "$b" ] && { echo "  OK   колесо: $a → $b → $c"; ok=$((ok+1)); } || { echo "  FAIL колесо: $a → $b → $c"; bad=$((bad+1)); }

SEL "$ST"
echo "== итог: OK $ok, FAIL $bad"
