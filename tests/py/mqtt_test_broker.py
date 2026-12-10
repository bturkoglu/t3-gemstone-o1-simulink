"""Small MQTT 3.1.1 broker for the o1-simulink MQTT tests. Standard library only, Python 3.6 or later.

    python3 mqtt_test_broker.py [--port N | --port-range A-B] [--bind ADDR] [--log FILE]
                                [--user U --password P] [--no-puback] [--heartbeat TOPIC SECONDS]

A test tool, not a broker for real use: one thread, no persistence, no TLS, no QoS 2, no will messages. Written from
the OASIS MQTT Version 3.1.1 specification (29 October 2014). It checks every packet a client sends against that
specification and closes the client on any violation (log line ERROR), so the tests also check the client's packets.

The log (stdout or --log FILE) starts with "PORT <n>" and then has one line per event:
    CONNECT id=.. keepalive=.. clean=.. user=..      CONNACK id=.. rc=..        TAKEOVER id=..
    SUBSCRIBE id=.. pid=.. filter=.. qos=.. granted=..                          UNSUBSCRIBE id=.. filter=..
    PUBLISH id=.. topic=.. qos=.. dup=.. retain=.. pid=.. len=.. payload=<hex of the first 256 bytes>
    PUBACK id=.. pid=..     PINGREQ id=..     DISCONNECT id=..     CLOSED id=.. reason=..     ERROR id=.. <reason>
--port-range binds the first free port of the range. --no-puback: QoS 1 messages from clients are forwarded but not
acknowledged. --heartbeat: publishes a little-endian double 1, 2, 3, ... (QoS 0) to TOPIC every SECONDS.

Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
"""
import argparse
import selectors
import socket
import struct
import sys
import time


class ProtocolError(Exception):
    pass


class Reader:
    def __init__(self, data):
        self.d, self.i = data, 0

    def take(self, n):
        if self.i + n > len(self.d):
            raise ProtocolError('packet too short')
        b = self.d[self.i:self.i + n]
        self.i += n
        return b

    def u8(self):
        return self.take(1)[0]

    def u16(self):
        return struct.unpack('>H', self.take(2))[0]

    def binary(self):
        return self.take(self.u16())

    def string(self):  # 1.5.3: UTF-8, no U+0000
        b = self.binary()
        try:
            s = b.decode('utf-8')
        except UnicodeDecodeError:
            raise ProtocolError('string is not UTF-8')
        if '\x00' in s:
            raise ProtocolError('string holds U+0000')
        return s

    def left(self):
        return len(self.d) - self.i

    def rest(self):
        return self.take(self.left())


def topic_valid(s, is_filter):  # 4.7.1, 4.7.3
    if not s or '\x00' in s:
        return False
    if not is_filter:
        return '+' not in s and '#' not in s
    levels = s.split('/')
    for i, level in enumerate(levels):
        if '#' in level and (level != '#' or i != len(levels) - 1):
            return False
        if '+' in level and level != '+':
            return False
    return True


def matches(flt, topic):  # 4.7.1.2, 4.7.1.3, 4.7.2
    if topic.startswith('$') and flt[:1] in ('+', '#'):
        return False
    fl, tl = flt.split('/'), topic.split('/')
    for i, level in enumerate(fl):
        if level == '#':
            return True
        if i >= len(tl) or (level != '+' and level != tl[i]):
            return False
    return len(fl) == len(tl)


def packet(b0, body):  # fixed header with Remaining Length (2.2.3)
    n, enc = len(body), bytearray()
    while True:
        d, n = n % 128, n // 128
        enc.append(d | 128 if n else d)
        if not n:
            break
    return bytes([b0]) + bytes(enc) + body


def mqtt_str(s):
    b = s.encode('utf-8')
    return struct.pack('>H', len(b)) + b


class Client:
    def __init__(self, sock, addr):
        self.sock, self.addr = sock, addr
        self.rbuf, self.wbuf = bytearray(), bytearray()
        self.id, self.connected, self.keepalive = None, False, 0
        self.last_rx = self.opened = time.monotonic()
        self.subs = {}
        self.next_pid = 1
        self.closing = False

    def name(self):
        return self.id if self.id is not None else '%s:%d' % self.addr[:2]


class Broker:
    def __init__(self, args, out):
        self.args, self.out = args, out
        self.sel = selectors.DefaultSelector()
        self.clients = []
        self.retained = {}
        self.anon = 0

    def log(self, line):
        self.out.write(line + '\n')
        self.out.flush()

    def listen(self):
        if self.args.port is not None:
            ports = [self.args.port]
        else:
            a, b = (int(x) for x in self.args.port_range.split('-'))
            ports = range(a, b + 1)
        for p in ports:
            s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            try:
                s.bind((self.args.bind, p))
            except OSError:
                s.close()
                continue
            s.listen(16)
            s.setblocking(False)
            self.sel.register(s, selectors.EVENT_READ, None)
            self.log('PORT %d' % p)
            return
        sys.exit('no free port in %s' % (self.args.port_range or self.args.port))

    def send(self, c, data):
        c.wbuf += data
        self.flush(c)

    def flush(self, c):
        try:
            while c.wbuf:
                n = c.sock.send(c.wbuf)
                del c.wbuf[:n]
        except (BlockingIOError, InterruptedError):
            pass
        except OSError as e:
            self.close(c, 'send failed: %s' % e)
            return
        if c in self.clients:
            ev = selectors.EVENT_READ | (selectors.EVENT_WRITE if c.wbuf else 0)
            self.sel.modify(c.sock, ev, c)
        if c.closing and not c.wbuf:
            self.close(c, 'closed by the broker')

    def close(self, c, reason):
        if c not in self.clients:
            return
        self.clients.remove(c)
        self.sel.unregister(c.sock)
        c.sock.close()
        self.log('CLOSED id=%s reason=%s' % (c.name(), reason))

    def publish_to(self, c, topic, payload, qos, retain):  # 3.3
        flags = (qos << 1) | (1 if retain else 0)
        body = mqtt_str(topic)
        if qos:
            body += struct.pack('>H', c.next_pid)
            c.next_pid = c.next_pid % 65535 + 1
        self.send(c, packet(0x30 | flags, body + payload))

    def route(self, topic, payload, qos):
        for c in list(self.clients):
            if not c.connected:
                continue
            granted = [g for f, g in c.subs.items() if matches(f, topic)]
            if granted:  # one copy at the highest QoS of the matching subscriptions (3.3.5)
                self.publish_to(c, topic, payload, min(qos, max(granted)), False)

    def handle(self, c, b0, body):
        t, flags = b0 >> 4, b0 & 15
        c.last_rx = time.monotonic()
        if not c.connected and t != 1:
            raise ProtocolError('first packet is type %d, not CONNECT' % t)
        if t in (4, 12, 14) and flags != 0 or t in (8, 10) and flags != 2:
            raise ProtocolError('reserved flags %d of packet type %d' % (flags, t))  # 2.2.2
        r = Reader(body)
        if t == 1:
            self.on_connect(c, flags, r)
        elif t == 3:
            self.on_publish(c, flags, r)
        elif t == 4:
            self.log('PUBACK id=%s pid=%d' % (c.name(), r.u16()))
            if r.left():
                raise ProtocolError('PUBACK longer than 2 bytes')
        elif t == 8:
            self.on_subscribe(c, r)
        elif t == 10:
            pid, filters = r.u16(), []
            while r.left():
                filters.append(r.string())
            if not filters:
                raise ProtocolError('UNSUBSCRIBE without a topic filter')
            for f in filters:
                c.subs.pop(f, None)
                self.log('UNSUBSCRIBE id=%s filter=%s' % (c.name(), f))
            self.send(c, packet(0xB0, struct.pack('>H', pid)))
        elif t == 12:
            if body:
                raise ProtocolError('PINGREQ with a body')
            self.log('PINGREQ id=%s' % c.name())
            self.send(c, packet(0xD0, b''))
        elif t == 14:
            if body:
                raise ProtocolError('DISCONNECT with a body')
            self.log('DISCONNECT id=%s' % c.name())
            self.close(c, 'DISCONNECT')
        else:
            raise ProtocolError('unexpected packet type %d' % t)

    def on_connect(self, c, flags, r):  # 3.1
        if c.connected:
            raise ProtocolError('second CONNECT')
        if flags:
            raise ProtocolError('reserved flags in CONNECT')
        name, level, cf, keepalive = r.string(), r.u8(), r.u8(), r.u16()
        if name != 'MQTT':
            raise ProtocolError('protocol name %r' % name)
        if cf & 0x01:
            raise ProtocolError('reserved connect flag set')
        will, wqos, wretain = cf & 0x04, (cf >> 3) & 3, cf & 0x20
        if wqos == 3 or (not will and (wqos or wretain)):
            raise ProtocolError('will flags')
        if cf & 0x40 and not cf & 0x80:
            raise ProtocolError('password flag without user name flag')
        cid = r.string()
        if will:
            r.string()
            r.binary()
        user = r.string() if cf & 0x80 else None
        password = r.binary() if cf & 0x40 else None
        if r.left():
            raise ProtocolError('bytes after the CONNECT payload')
        clean = 1 if cf & 0x02 else 0
        self.log('CONNECT id=%s keepalive=%d clean=%d user=%s' % (cid, keepalive, clean, user or '-'))
        rc = 0
        if level != 4:
            rc = 1
        elif cid == '' and not clean:
            rc = 2
        elif self.args.user is not None and (user != self.args.user or password != self.args.password.encode()):
            rc = 4
        c.id = cid
        if cid == '':
            self.anon += 1
            c.id = 'anonymous%d' % self.anon
        self.log('CONNACK id=%s rc=%d' % (c.name(), rc))
        self.send(c, packet(0x20, bytes([0, rc])))
        if rc:
            c.closing = True
            self.flush(c)
            return
        for other in list(self.clients):  # 3.1.4-2: the older connection with this client ID goes
            if other is not c and other.connected and other.id == c.id:
                self.log('TAKEOVER id=%s' % c.id)
                self.close(other, 'taken over')
        c.connected, c.keepalive = True, keepalive

    def on_publish(self, c, flags, r):  # 3.3
        dup, qos, retain = (flags >> 3) & 1, (flags >> 1) & 3, flags & 1
        if qos == 3:
            raise ProtocolError('QoS 3')
        if qos == 2:
            raise ProtocolError('QoS 2 (not supported by this test broker)')
        if dup and qos == 0:
            raise ProtocolError('DUP set on a QoS 0 message')  # 3.3.1-2
        topic = r.string()
        if not topic_valid(topic, False):
            raise ProtocolError('invalid topic name %r' % topic)
        pid = r.u16() if qos else 0
        if qos and pid == 0:
            raise ProtocolError('packet identifier 0')
        payload = r.rest()
        self.log('PUBLISH id=%s topic=%s qos=%d dup=%d retain=%d pid=%d len=%d payload=%s' %
                 (c.name(), topic, qos, dup, retain, pid, len(payload), payload[:256].hex()))
        if qos == 1 and not self.args.no_puback:
            self.send(c, packet(0x40, struct.pack('>H', pid)))
        if retain:  # 3.3.1.3: an empty retained message deletes the stored one
            if payload:
                self.retained[topic] = (payload, qos)
            else:
                self.retained.pop(topic, None)
        self.route(topic, payload, qos)

    def on_subscribe(self, c, r):  # 3.8, 3.9
        pid, codes = r.u16(), []
        if pid == 0:
            raise ProtocolError('packet identifier 0')
        while r.left():
            f, q = r.string(), r.u8()
            if q & 0xFC or not topic_valid(f, True):
                raise ProtocolError('invalid subscription %r QoS byte %d' % (f, q))
            g = min(q, 1)
            c.subs[f] = g
            codes.append((f, g))
            self.log('SUBSCRIBE id=%s pid=%d filter=%s qos=%d granted=%d' % (c.name(), pid, f, q, g))
        if not codes:
            raise ProtocolError('SUBSCRIBE without a topic filter')  # 3.8.3-3
        self.send(c, packet(0x90, struct.pack('>H', pid) + bytes(g for _, g in codes)))
        for f, g in codes:
            for topic, (payload, qos) in sorted(self.retained.items()):
                if matches(f, topic):
                    self.publish_to(c, topic, payload, min(qos, g), True)

    def on_readable(self, c):
        try:
            data = c.sock.recv(65536)
        except (BlockingIOError, InterruptedError):
            return
        except OSError as e:
            self.close(c, 'recv failed: %s' % e)
            return
        if not data:
            self.close(c, 'end of stream without DISCONNECT')
            return
        c.rbuf += data
        try:
            while c in self.clients and not c.closing:
                if len(c.rbuf) < 2:
                    return
                rem, mult, i = 0, 1, 1
                while True:
                    if i >= len(c.rbuf):
                        return
                    b = c.rbuf[i]
                    rem += (b & 127) * mult
                    mult *= 128
                    i += 1
                    if not b & 128:
                        break
                    if i > 4:
                        raise ProtocolError('Remaining Length longer than 4 bytes')
                if len(c.rbuf) < i + rem:
                    return
                b0, body = c.rbuf[0], bytes(c.rbuf[i:i + rem])
                del c.rbuf[:i + rem]
                self.handle(c, b0, body)
        except ProtocolError as e:
            self.log('ERROR id=%s %s' % (c.name(), e))
            self.close(c, 'protocol error')

    def run(self):
        self.listen()
        hb_next, hb_n = time.monotonic(), 0
        while True:
            for key, mask in self.sel.select(timeout=0.01):
                if key.data is None:
                    try:
                        sock, addr = key.fileobj.accept()
                    except (BlockingIOError, InterruptedError):
                        continue
                    sock.setblocking(False)
                    sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                    c = Client(sock, addr)
                    self.clients.append(c)
                    self.sel.register(sock, selectors.EVENT_READ, c)
                    continue
                c = key.data
                if mask & selectors.EVENT_READ and c in self.clients:
                    self.on_readable(c)
                if mask & selectors.EVENT_WRITE and c in self.clients:
                    self.flush(c)
            now = time.monotonic()
            for c in list(self.clients):  # 3.1.2.10: 1.5 x keep-alive without a packet ends the connection
                if c.connected and c.keepalive and now - c.last_rx > 1.5 * c.keepalive:
                    self.close(c, 'keep-alive timeout')
                elif not c.connected and now - c.opened > 10:
                    self.close(c, 'no CONNECT within 10 s')
            if self.args.heartbeat and now >= hb_next:
                hb_n += 1
                hb_next = now + float(self.args.heartbeat[1])
                self.route(self.args.heartbeat[0], struct.pack('<d', hb_n), 0)


def main():
    ap = argparse.ArgumentParser(description='Small MQTT 3.1.1 broker for the o1-simulink tests.')
    g = ap.add_mutually_exclusive_group()
    g.add_argument('--port', type=int)
    g.add_argument('--port-range', default='25200-25299')
    ap.add_argument('--bind', default='127.0.0.1')
    ap.add_argument('--log')
    ap.add_argument('--user')
    ap.add_argument('--password', default='')
    ap.add_argument('--no-puback', action='store_true')
    ap.add_argument('--heartbeat', nargs=2, metavar=('TOPIC', 'SECONDS'))
    args = ap.parse_args()
    out = open(args.log, 'a') if args.log else sys.stdout
    Broker(args, out).run()


if __name__ == '__main__':
    main()
