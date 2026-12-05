#!/usr/bin/env python3
"""selftest_pick.py — помощь для huibridge/selftest.sh.
   без аргументов: 1-я строка — первая стерео-дорожка, 2-я — первая моно, дальше — 4 дорожки по всей сессии
   --cursor:       позиция курсора в тактах (bar|beat|tick)
"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ptslmini

c = ptslmini.Client(); c.connect()
if '--cursor' in sys.argv:
    print(c._call('GetTimelineSelection', {'time_scale': 'BarsBeats'})['in_time'].replace(' ', ''))
    sys.exit()
t = [x for x in c.tracks() if not x['hidden']]
st = next((x['name'] for x in t if x['format'] == 'TF_Stereo' and x['type'] == 'TT_Audio'), '')
mo = next((x['name'] for x in t if x['format'] == 'TF_Mono' and x['type'] == 'TT_Audio'), '')
print(st); print(mo)
n = len(t)
for i in sorted({0, n // 3, n // 2, n - 1}):
    print(t[i]['name'])
