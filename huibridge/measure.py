#!/usr/bin/env python3
"""measure.py — как Pro Tools отрабатывает повороты V-pot (HUI) в зависимости от величины шага и темпа.

Метод: канал k (стерео, сторона L) уводим в крайнее левое; отправляем тестовую серию СЫРЫХ сообщений
(мимо склейки моста, служебная команда F0 7D 02 cc vv F7); потом возвращаем медленными одиночными
щелчками (-1 раз в 120 мс) и считаем, сколько их понадобилось до кольца 01 (= ровно край).
Это число = сколько щелчков реально прошёл Pro Tools.

   measure.py [канал]
"""
import os, subprocess, sys, time
D = os.path.dirname(os.path.abspath(__file__))
T = os.path.join(D, 'huitest')
K = int(sys.argv[1]) if len(sys.argv) > 1 else 0
CC = 0x40 + K

def raw(pairs, gap_us=0, wait=0.15):
    msgs = [f"F0 7D 02 {CC:02X} {v:02X} F7" for v in pairs]
    env = dict(os.environ, GAP_US=str(gap_us))
    out = subprocess.run([T, str(wait), *msgs], capture_output=True, text=True, env=env).stdout
    ring = None
    for l in out.splitlines():
        b = [int(x, 16) for x in l.split()]
        for i in range(len(b) - 2):
            if b[i] == 0xB0 and b[i+1] == 0x10 + K: ring = b[i+2]
    return ring

def to_edge():
    for _ in range(12): raw([0x0F], wait=0.05)      # с запасом влево
    time.sleep(0.5)

def count_back(limit=130):
    n = 0
    while n < limit:
        r = raw([0x01], wait=0.12)
        n += 1
        if r == 0x01: return n - 1 if n > 1 else 0   # последний щелчок уже упёрся в край
    return None

def test(name, pairs, gap_us):
    to_edge()
    raw(pairs, gap_us=gap_us, wait=0.6)
    time.sleep(0.4)
    got = count_back()
    sent = sum(v & 0x0F for v in pairs)
    print(f"{name:32s} отправлено {sent:3d}  прошёл {got}", flush=True)

if __name__ == '__main__':
    # проверка метода: 30 медленных одиночных
    test("1 × 30, по 150 мс", [0x41] * 30, 150_000)
    test("1 × 30, по 40 мс", [0x41] * 30, 40_000)
    test("1 × 30, по 10 мс", [0x41] * 30, 10_000)
    test("1 × 30, одной пачкой", [0x41] * 30, 0)
    for k in (2, 4, 8, 15):
        test(f"{k} × {30 // k}, по 150 мс", [0x40 | k] * (30 // k), 150_000)
    test("15 × 2, одной пачкой", [0x4F] * 2, 0)
