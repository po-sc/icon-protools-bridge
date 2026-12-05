#!/usr/bin/env python3
"""ptslwatch — следит за Pro Tools через PTSL и печатает мосту huibridge события (по строке, в stdout):

  PT UP                      — Pro Tools ответил, соединение зарегистрировано
  PT DOWN                    — Pro Tools недоступен (закрыт / нет сессии)
  TRACKS <json>              — видимые дорожки по порядку: [[имя, "S"|"M"|"-"], …] (S стерео, M моно, - без панорамы)
  SEL <i>                    — индекс выделенной дорожки среди видимых (первой из выделенных), -1 — ничего

Мост сам запускает этот процесс и перезапускает, если он упал. Опрос — каждые 120 мс (запрос ≈ 30 мс).

Команды от моста (stdin, по строке):
  JOG <n>   — сдвинуть курсор на n щелчков колеса (n>0 вправо). Шаг: бит; при быстрой прокрутке — такт.
              Привязка к сетке битов; считается в сэмплах (темп из позиции в тактах, размер 4/4).
"""
import json, os, sys, threading, time, queue
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ptslmini

POLL = 0.12
NO_PAN = {'TT_Master', 'TT_Vca', 'TT_BasicFolder', 'TT_Midi', 'TT_Video', 'TT_Markers', 'TT_Tempo',
          'TT_Meter', 'TT_KeySignature', 'TT_ChordSymbols', 'TT_Heat'}

def out(line):
    sys.stdout.write(line + '\n'); sys.stdout.flush()

def fmt(t):
    if t['type'] in NO_PAN: return '-'
    return 'S' if t['format'] == 'TF_Stereo' else ('M' if t['format'] == 'TF_Mono' else '-')

# ---------- колесо: навигация по таймлайну ----------
jogq = queue.Queue()

def parse_bb(s):
    b, beat, tick = [int(x) for x in s.replace(' ', '').split('|')]
    return b, beat, tick

def jog_worker():
    c = None
    while True:
        n = jogq.get()
        time.sleep(0.03)                              # склеить щелчки, пришедшие подряд
        while not jogq.empty():
            n += jogq.get()
        if n == 0: continue
        try:
            if c is None:
                c = ptslmini.Client(timeout=2.0); c.connect()
            st = c._call('GetTransportState', {}).get('current_setting', '')
            if 'Stopped' not in st:
                continue                              # во время воспроизведения/записи курсор не трогаем
            bb = c._call('GetTimelineSelection', {'time_scale': 'BarsBeats'})
            sm = c._call('GetTimelineSelection', {'time_scale': 'Samples'})
            bar, beat, tick = parse_bb(bb['in_time'])
            pos = int(sm['in_time'])
            beats_from_start = (bar - 1) * 4 + (beat - 1) + tick / 960.0
            if beats_from_start <= 0.01:
                spb = None
            else:
                spb = pos / beats_from_start           # сэмплов на бит (размер 4/4, постоянный темп)
            if not spb:
                # в самом начале темп не вычислить — шаг 0,5 с при 48 кГц
                spb = 24000.0
            step_beats = 4 if abs(n) >= 4 else 1        # быстрая прокрутка — тактами
            cur_beats = pos / spb
            if n > 0:
                target = (int(cur_beats / step_beats + 1e-6) + n) * step_beats
            else:
                import math
                target = (math.ceil(cur_beats / step_beats - 1e-6) + n) * step_beats
            target = max(0.0, target)
            new = int(round(target * spb))
            c._call('SetTimelineSelection', {'in_time': str(new), 'out_time': str(new), 'location_type': 'TLType_Samples'})
        except Exception as e:
            c = None
            out('JOGERR ' + str(e)[:120])

def stdin_reader():
    for line in sys.stdin:
        line = line.strip()
        if line.startswith('JOG '):
            try: jogq.put(int(line[4:]))
            except ValueError: pass
    os._exit(0)                                       # stdin закрыт — мост (родитель) завершился, уходим вместе с ним

def main():
    threading.Thread(target=jog_worker, daemon=True).start()
    threading.Thread(target=stdin_reader, daemon=True).start()
    c = None
    state_up = None
    last_tracks = None
    last_sel = None
    last_full = 0.0
    visible = []
    while True:
        try:
            if c is None:
                c = ptslmini.Client(timeout=2.0)
                c.connect()
            now = time.time()
            sel_resp = c._call('GetTrackList', {'page_limit': 2000,
                                                'track_filter_list': [{'filter': 'Selected', 'is_inverted': False}]})
            sel_names = [t.get('name', '') for t in sel_resp.get('track_list', [])]
            # полный список — раз в 2 с или если выделена дорожка, которой мы не знаем
            if now - last_full > 2.0 or any(n not in visible for n in sel_names):
                tl = c.tracks()
                vis = [t for t in tl if not t['hidden']]
                visible = [t['name'] for t in vis]
                tracks = [[t['name'], fmt(t)] for t in vis]
                if tracks != last_tracks:
                    out('TRACKS ' + json.dumps(tracks, ensure_ascii=False)); last_tracks = tracks
                last_full = now
            if state_up is not True:
                out('PT UP'); state_up = True
            idx = -1
            for i, n in enumerate(visible):
                if n in sel_names: idx = i; break
            if idx != last_sel:
                out('SEL %d' % idx); last_sel = idx
            time.sleep(POLL)
        except Exception as e:
            if state_up is not False:
                out('PT DOWN ' + str(e)[:120]); state_up = False
            c = None; last_tracks = None; last_sel = None; visible = []
            time.sleep(2.0)

if __name__ == '__main__':
    main()
