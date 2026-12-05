#!/usr/bin/env python3
"""ptslmini — минимальный клиент Pro Tools Scripting Library (PTSL) без внешних библиотек.

PTSL = gRPC (HTTP/2 без TLS) на 127.0.0.1:31416, метод /ptsl.PTSL/SendGrpcRequest.
Конверт (protobuf):  Request{1: RequestHeader{2: command, 3: version, 4: session_id}, 2: request_body_json}
                     Response{1: ResponseHeader{3: status}, 2: response_body_json, 3: response_error_json}
Номера команд (из PTSL_pb2 py-ptsl 601): GetTrackList=3, HostReadyCheck=13, RegisterConnection=70.
"""
import json, socket, struct

PTSL_VERSION = 5
CMD = {'GetTrackList': 3, 'HostReadyCheck': 13, 'GetSessionName': 42, 'RegisterConnection': 70,
       'SelectTracksByName': 73, 'GetTransportState': 59,
       'SetTimelineSelection': 81, 'GetTimelineSelection': 82}


# ---------- protobuf (минимум) ----------
def _varint(n):
    out = bytearray()
    while True:
        b = n & 0x7F; n >>= 7
        out.append(b | (0x80 if n else 0))
        if not n: return bytes(out)

def _field(num, wt, payload):
    key = _varint((num << 3) | wt)
    if wt == 0: return key + _varint(payload)
    return key + _varint(len(payload)) + payload

def _parse(b):
    i, out = 0, {}
    while i < len(b):
        k = 0; s = 0
        while True:
            x = b[i]; i += 1; k |= (x & 0x7F) << s; s += 7
            if x < 0x80: break
        f, t = k >> 3, k & 7
        if t == 0:
            v = 0; s = 0
            while True:
                x = b[i]; i += 1; v |= (x & 0x7F) << s; s += 7
                if x < 0x80: break
        elif t == 2:
            n = 0; s = 0
            while True:
                x = b[i]; i += 1; n |= (x & 0x7F) << s; s += 7
                if x < 0x80: break
            v = b[i:i+n]; i += n
        elif t == 5: v = b[i:i+4]; i += 4
        elif t == 1: v = b[i:i+8]; i += 8
        else: raise ValueError('wire type %d' % t)
        out[f] = v
    return out


# ---------- HTTP/2 (минимум для одного unary-вызова) ----------
def _frame(ftype, flags, stream, payload):
    return struct.pack('>I', len(payload))[1:] + bytes([ftype, flags]) + struct.pack('>I', stream) + payload

def _hpack_literal(name, value):
    # «literal header field without indexing — new name», без Huffman
    def s(x):
        x = x.encode()
        assert len(x) < 127
        return bytes([len(x)]) + x
    return b'\x00' + s(name) + s(value)


class PTSLError(Exception):
    pass


class Client:
    def __init__(self, host='127.0.0.1', port=31416, timeout=3.0,
                 company='icon-protools-bridge', app='huibridge'):
        self.host, self.port, self.timeout = host, port, timeout
        self.session_id = ''
        self.company, self.app = company, app

    def _call(self, command, body):
        req_header = _field(2, 0, CMD[command]) + _field(3, 0, PTSL_VERSION)
        if self.session_id:
            req_header += _field(4, 2, self.session_id.encode())
        msg = _field(1, 2, req_header) + _field(2, 2, json.dumps(body).encode())
        grpc = b'\x00' + struct.pack('>I', len(msg)) + msg

        sock = socket.create_connection((self.host, self.port), timeout=self.timeout)
        try:
            headers = b''.join(_hpack_literal(k, v) for k, v in [
                (':method', 'POST'), (':scheme', 'http'), (':path', '/ptsl.PTSL/SendGrpcRequest'),
                (':authority', '%s:%d' % (self.host, self.port)),
                ('content-type', 'application/grpc'), ('te', 'trailers')])
            sock.sendall(b'PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n' + _frame(4, 0, 0, b'') +
                         _frame(1, 0x4, 1, headers) + _frame(0, 0x1, 1, grpc))
            buf, data, done = b'', b'', False
            import time as _t
            deadline = _t.time() + self.timeout                    # общий срок на запрос: PT может держать поток открытым
            while not done:
                if _t.time() > deadline:
                    raise PTSLError('таймаут ответа PTSL')
                chunk = sock.recv(65536)
                if not chunk: break
                buf += chunk
                while len(buf) >= 9:
                    ln = int.from_bytes(buf[0:3], 'big'); ft, fl = buf[3], buf[4]
                    sid = int.from_bytes(buf[5:9], 'big') & 0x7FFFFFFF
                    if len(buf) < 9 + ln: break
                    payload = buf[9:9+ln]; buf = buf[9+ln:]
                    if ft == 4 and not fl & 1:                     # SETTINGS -> ACK
                        sock.sendall(_frame(4, 1, 0, b''))
                    elif ft == 6 and not fl & 1:                   # PING -> PONG
                        sock.sendall(_frame(6, 1, 0, payload))
                    elif ft == 0 and sid == 1:                     # DATA
                        if fl & 0x8:                               # PADDED
                            pad = payload[0]; payload = payload[1:len(payload)-pad]
                        data += payload
                        if ln:                                     # вернуть окно, чтобы большие ответы не встали
                            sock.sendall(_frame(8, 0, 0, struct.pack('>I', ln)) + _frame(8, 0, 1, struct.pack('>I', ln)))
                        if fl & 1: done = True
                    elif ft == 1 and sid == 1 and fl & 1:          # HEADERS с END_STREAM (трейлеры)
                        done = True
                    elif ft == 3 and sid == 1:                     # RST_STREAM
                        raise PTSLError('RST_STREAM')
                    elif ft == 7:                                  # GOAWAY
                        done = True
        finally:
            sock.close()
        if len(data) < 5:
            raise PTSLError('пустой ответ gRPC')
        n = struct.unpack('>I', data[1:5])[0]
        resp = _parse(data[5:5+n])
        err = resp.get(3, b'').decode()
        if err:
            raise PTSLError(err)
        body = resp.get(2, b'').decode()
        return json.loads(body) if body else {}

    def connect(self):
        r = self._call('RegisterConnection', {'company_name': self.company, 'application_name': self.app})
        self.session_id = r.get('session_id', '')
        return self.session_id

    def tracks(self):
        """Все дорожки в порядке сессии: [{name, index, type, format, hidden, selected}]"""
        r = self._call('GetTrackList', {'page_limit': 2000,
                                        'track_filter_list': [{'filter': 'All', 'is_inverted': False}]})
        out = []
        for t in r.get('track_list', []):
            a = t.get('track_attributes', {})
            out.append({'name': t.get('name', ''), 'index': t.get('index', 0), 'type': t.get('type', ''),
                        'format': t.get('format', ''),
                        'hidden': a.get('is_hidden', 'None') not in ('None', 'TAState_None', ''),
                        'inactive': a.get('is_inactive', 'None') not in ('None', 'TAState_None', ''),
                        'selected': a.get('is_selected', 'None') not in ('None', 'TAState_None', '')})
        return out


    def select(self, names):
        return self._call('SelectTracksByName', {'track_names': list(names), 'selection_mode': 'SM_Replace'})


if __name__ == '__main__':
    c = Client()
    print('session', c.connect())
    for t in c.tracks():
        print(t)
