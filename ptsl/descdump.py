#!/usr/bin/env python3
"""Достаёт из PTSL_pb2.py сериализованный FileDescriptorProto и печатает enum/message (без protobuf-библиотеки)."""
import ast, sys
src = open(sys.argv[1], encoding='utf-8').read()
tree = ast.parse(src)
blob = None
for node in ast.walk(tree):
    if isinstance(node, ast.Call) and getattr(node.func, 'attr', '') == 'AddSerializedFile':
        blob = ast.literal_eval(node.args[0]); break
def varint(b, i):
    r = s = 0
    while True:
        x = b[i]; i += 1; r |= (x & 0x7F) << s; s += 7
        if x < 0x80: return r, i
def fields(b):
    i = 0
    while i < len(b):
        k, i = varint(b, i); f, t = k >> 3, k & 7
        if t == 0: v, i = varint(b, i)
        elif t == 2: n, i = varint(b, i); v = b[i:i+n]; i += n
        elif t == 5: v = b[i:i+4]; i += 4
        elif t == 1: v = b[i:i+8]; i += 8
        else: raise ValueError(t)
        yield f, v
want = set(sys.argv[2:])
for f, v in fields(blob):
    if f == 5:  # enum_type
        name = None; vals = []
        for ef, ev in fields(v):
            if ef == 1: name = ev.decode()
            if ef == 2:
                d = dict(fields(ev)); vals.append((d[1].decode(), d.get(2, 0)))
        if name in want: print("enum", name, vals)
    if f == 4:  # message_type
        name = None; fl = []
        for mf, mv in fields(v):
            if mf == 1: name = mv.decode()
            if mf == 2:
                d = {}
                for a, b2 in fields(mv): d[a] = b2
                fl.append((d[1].decode(), d.get(3), d.get(5), (d.get(6) or b'').decode()))
        if name in want: print("msg", name, fl)
