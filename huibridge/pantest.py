#!/usr/bin/env python3
"""pantest — проверка моста через тестовый вход и порт-зеркало (работает с мостом из автозапуска).
   pantest.py state            — имена 8 каналов, кольца, дисплей назначения
   pantest.py lr [k]           — реальные кольца L и R канала k (по умолчанию 0)
   pantest.py turn N [k]       — повернуть ноб k на N щелчков
   pantest.py push [k]         — нажать ноб k
   pantest.py btn 112..115     — кнопка моста (CC на 16-м канале)
   pantest.py bank +1|-1|+8|-8 — сдвинуть банк/канал
"""
import subprocess, sys, os
D = os.path.dirname(os.path.abspath(__file__))
T = os.path.join(D, 'huitest')
PAN = "F0 7D 01 F7"                       # служебное: Pan напрямую в Pro Tools

def run(secs, *msgs):
    out = subprocess.run([T, str(secs), *msgs], capture_output=True, text=True).stdout
    return [[int(x, 16) for x in l.split()] for l in out.splitlines() if l.strip()]

def scan(pkts):
    rings, names, disp = {}, {}, None
    for b in pkts:
        if b[:7] == [0xF0, 0, 0, 0x66, 5, 0, 0x10] and len(b) > 9:
            t = bytes(b[8:-1]).decode('latin1')
            if b[7] == 8: disp = t
            else: names[b[7]] = t
            continue
        for i in range(len(b) - 2):
            if b[i] == 0xB0 and 0x10 <= b[i+1] <= 0x17: rings[b[i+1] - 0x10] = b[i+2]
    return rings, names, disp

def lr(k=0):
    import time; time.sleep(0.8)
    r = scan(run(0.5, PAN))[0].get(k)
    l = scan(run(0.5, PAN))[0].get(k)
    return l, r

def turn(n, k=0):
    msgs, left = [], abs(n)
    while left:
        s = min(left, 15); msgs.append(f"B0 {0x40+k:02X} {s | (0x40 if n > 0 else 0):02X}"); left -= s
    return run(0.4, *msgs)

if __name__ == '__main__':
    c = sys.argv[1]; a = sys.argv[2:]
    if c == 'state':
        # сдвинуть банк туда-обратно — Pro Tools пришлёт всё заново
        rings, names, disp = scan(run(1.5, "B0 0F 0A", "B0 2F 40", "B0 0F 0A", "B0 2F 00", "B0 0F 0A", "B0 2F 42", "B0 0F 0A", "B0 2F 02"))
        print(' | '.join(f"{i}:{names.get(i,'?')}:{rings.get(i,0):02X}" for i in range(8)), '| дисплей:', disp)
    elif c == 'lr':
        l, r = lr(int(a[0]) if a else 0); print(f"L={l:02X} R={r:02X}" if l is not None and r is not None else (l, r))
    elif c == 'turn':
        turn(int(a[0]), int(a[1]) if len(a) > 1 else 0)
    elif c == 'spin':                       # быстрая прокрутка: N сообщений по ±1 щелчку с интервалом 8 мс
        n = int(a[0]); k = int(a[1]) if len(a) > 1 else 0
        os.environ['GAP_US'] = '8000'
        run(0.5, *([f"B0 {0x40+k:02X} {0x41 if n > 0 else 0x01:02X}"] * abs(n)))
    elif c == 'push':
        k = int(a[0]) if a else 0
        run(1.5, f"B0 0F {k:02X}", "B0 2F 44", f"B0 0F {k:02X}", "B0 2F 04")
    elif c == 'btn':
        n = int(a[0]); print(scan(run(0.5, f"BF {n:02X} 7F", f"BF {n:02X} 00"))[2])
    elif c == 'bank':
        port = {'-1': 0, '-8': 1, '+1': 2, '+8': 3}[a[0]]
        run(1.0, "B0 0F 0A", f"B0 2F {0x40+port:02X}", "B0 0F 0A", f"B0 2F {port:02X}")
