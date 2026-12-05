#!/usr/bin/env python3
"""imap-add-pan-buttons.py — добавить в конфиг iMap (P1-Nano) 4 кнопки режимов панорамы моста.

Берёт файл, сохранённый в iMap кнопкой «SAVE FILE» (.imap), находит слот, где выбран режим Pro Tools,
и назначает 4 ячейки сенсорного экрана на странице User 2 (кнопка «5»), 3-й ряд:

    Pan Bal   Pan Wide   Pan L/R   L <> R          → MIDI CC 112–115 на 16-м канале

Мост huibridge ловит эти CC и в Pro Tools их не пропускает. Результат — новый файл рядом
(<имя>-pan.imap); его загружают в iMap кнопкой «LOAD FILE». Исходный файл не меняется.

    python3 imap-add-pan-buttons.py ~/Desktop/P1Nano.imap

Если нужные ячейки уже чем-то заняты, скрипт ничего не пишет и говорит об этом (флаг --force — заменить).
"""
import re, sys, os

CELLS = {173: ("Pan Bal", 112), 174: ("Pan Wide", 113), 175: ("Pan L/R", 114), 176: ("L <> R", 115)}

def main():
    args = [a for a in sys.argv[1:] if not a.startswith('--')]
    force = '--force' in sys.argv
    if not args:
        print(__doc__); sys.exit(1)
    src = args[0]
    s = open(src, encoding='utf-8').read()

    # слот, в котором текущий режим — pro-tools
    target = None
    for ms in re.finditer(r'<slot id="(\d+)" current="(\d+)"[^>]*>.*?</slot>', s, re.S):
        slot, cur = ms.group(0), ms.group(2)
        mm = re.search(r'<mode id="%s" mode="([^"]+)"[^>]*>.*?</mode>' % cur, slot, re.S)
        if mm and mm.group(1) == 'pro-tools':
            target = (ms, mm); break
    if not target:
        sys.exit("Не нашёл слот DAW с режимом Pro Tools. В iMap выбери для нужного слота «Pro tools» и сохрани файл заново.")
    ms, mm = target
    slot_id = re.search(r'<slot id="(\d+)"', ms.group(0)).group(1)

    busy = []
    def fix(c):
        t = c.group(0)
        i = int(re.search(r'id="(\d+)"', t).group(1))
        if i not in CELLS: return t
        vt = re.search(r'valueType="([^"]*)"', t).group(1)
        name = re.search(r'name="([^"]*)"', t).group(1)
        empty = vt == 'null' or (vt == 'func' and name == '')
        if not empty and name != CELLS[i][0] and not force:
            busy.append(f"ячейка {i}: «{name}»"); return t
        label, cc = CELLS[i]
        for a, b in [(r'valueType="[^"]*"', 'valueType="midi"'), (r' value="[^"]*"', f' value="{cc}"'),
                     (r'name="[^"]*"', f'name="{label}"'), (r' type="[^"]*"', ' type="cc"'),
                     (r' chan="[^"]*"', ' chan="16"')]:
            t = re.sub(a, b, t)
        return t
    mode_new = re.sub(r'<ctl [^>]*/>', fix, mm.group(0))
    if busy:
        sys.exit("Ячейки заняты (добавь --force, чтобы заменить): " + ", ".join(busy))
    slot_new = ms.group(0)[:mm.start()] + mode_new + ms.group(0)[mm.end():]
    out = s[:ms.start()] + slot_new + s[ms.end():]
    dst = os.path.splitext(src)[0] + '-pan.imap'
    open(dst, 'w', encoding='utf-8', newline='').write(out)
    print(f"Готово: слот DAW {int(slot_id) + 1} (Pro Tools), 4 кнопки на странице User 2 → {dst}")
    print("Загрузи его в iMap кнопкой LOAD FILE.")

if __name__ == '__main__':
    main()
