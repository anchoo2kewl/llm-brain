"""A fake hub on loopback for the screenshot job: one node, the sessions in terminals.json, and a terminal websocket
that acts as tmux with the mouse on (a wheel report moves its made-up text 5 lines). Made-up data only."""
import base64
import datetime
import hashlib
import http.server
import json
import pathlib
import re
import struct
import sys
import urllib.parse

TIMES = ("updated", "state_since", "needs_owner_since")  # minutes before now in terminals.json


def terminals():
    now = datetime.datetime.now(datetime.timezone.utc)
    rows = json.loads((pathlib.Path(__file__).parent / "terminals.json").read_text())
    for row in rows:
        for key in TIMES:
            if key in row:
                row[key] = (now - datetime.timedelta(minutes=row[key])).strftime("%Y-%m-%dT%H:%M:%SZ")
    return json.dumps(rows).encode()


ROUTES = {"/api/cluster/nodes": lambda: b'{"self": {"node": "studio"}, "nodes": []}', "/api/terminals": terminals,
          "/terminals/41/status": lambda: b'{"status": "live", "host_live": true}'}
HISTORY = [f"\x1b[3{1 + i % 6}m{i:4d}\x1b[0m made-up output {i}" for i in range(1, 501)]


def send(out, payload, opcode=2):
    """One unmasked websocket frame."""
    n = len(payload)
    size = bytes([n]) if n < 126 else bytes([126]) + struct.pack(">H", n) if n < 65536 else bytes([127]) + struct.pack(">Q", n)
    out.write(bytes([0x80 | opcode]) + size + payload)
    out.flush()


def receive(stream):
    """One masked frame from the client: (opcode, payload). ValueError when the connection closed."""
    first, second = stream.read(2)
    n = second & 0x7F
    if n == 126:
        n = struct.unpack(">H", stream.read(2))[0]
    elif n == 127:
        n = struct.unpack(">Q", stream.read(8))[0]
    mask = stream.read(4) if second & 0x80 else b"\0\0\0\0"
    return first & 0x0F, bytes(c ^ mask[i % 4] for i, c in enumerate(stream.read(n)))


class Hub(http.server.BaseHTTPRequestHandler):
    def terminal(self, rows):
        key = self.headers["Sec-WebSocket-Key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        accept = base64.b64encode(hashlib.sha1(key.encode()).digest()).decode()
        self.wfile.write(("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                          f"Sec-WebSocket-Accept: {accept}\r\n\r\n").encode())
        top = len(HISTORY) - rows

        def draw():
            send(self.wfile, ("\x1b[H\x1b[2J" + "\r\n".join(HISTORY[top:top + rows])).encode())

        send(self.wfile, b"\x1b[?1049h\x1b[?1000h\x1b[?1006h")  # as tmux: the other screen, and the mouse on
        draw()
        while True:
            try:
                opcode, data = receive(self.rfile)
            except (ValueError, OSError):
                return
            if opcode == 8:
                return
            if opcode == 9:
                send(self.wfile, data, 10)
            elif opcode == 1:
                rows = json.loads(data).get("rows", rows)
                top = min(top, len(HISTORY) - rows)
                draw()
            elif opcode == 2:
                for wheel in re.finditer(rb"\x1b\[<(6[45]);\d+;\d+M", data):
                    top += -5 if wheel.group(1) == b"64" else 5
                    top = max(0, min(len(HISTORY) - rows, top))
                draw()

    def do_GET(self):
        url = urllib.parse.urlsplit(self.path)
        if url.path == "/terminals/41/ws":
            return self.terminal(int(urllib.parse.parse_qs(url.query).get("rows", ["40"])[0]))
        route = ROUTES.get(url.path)
        body = route() if route else None
        self.send_response(200 if body else 404)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(body or b"{}")


http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Hub).serve_forever()
