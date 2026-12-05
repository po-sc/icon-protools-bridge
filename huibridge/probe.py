#!/usr/bin/env python3
"""probe — разведка HUI через тестовый вход моста.
   probe.py state            — имена 8 каналов и кольца из лога (последние известные)
   probe.py send "B0 .." ... — отправить и показать ответ Pro Tools
"""
import re, subprocess, sys, time, os
D = os.path.dirname(os.path.abspath(__file__))
LOG = os.path.join(D, 'bridge.log')

def lines():
    return open(LOG, encoding='utf-8', errors='replace').readlines()

def parse(ls):
    names, rings, disp = {}, {}, {}
    for l in ls:
        m = re.search(r'->ICON (.*)', l)
        if not m: continue
        b = [int(x, 16) for x in m.group(1).split()]
        if b[:6] == [0xF0, 0, 0, 0x66, 5, 0] and len(b) > 8:
            if b[6] == 0x10: names[b[7]] = bytes(b[8:-1]).decode('latin1')
            continue
        i = 0
        while i + 2 < len(b) + 1 and i + 2 <= len(b) - 1:
            if b[i] == 0xB0 and 0x10 <= b[i+1] <= 0x17: rings[b[i+1]-0x10] = b[i+2]
            i += 3
    return names, rings

def send(*msgs):
    n = len(lines())
    subprocess.run([os.path.join(D, 'huisend'), *msgs])
    time.sleep(0.6)
    return lines()[n:]

if __name__ == '__main__':
    if sys.argv[1] == 'state':
        names, rings = parse(lines())
        print(' | '.join(f"{i}:{names.get(i,'?')}:{rings.get(i,0):02X}" for i in range(8)), '| disp8:', names.get(8))
    else:
        new = send(*sys.argv[2:])
        names, rings = parse(new)
        print('new names', names, 'rings', {k: f'{v:02X}' for k, v in rings.items()})
