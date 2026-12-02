"""A fake hub on loopback for the Android screenshot job. Made-up data only. Each request is logged to stderr.

/terminals/{id}/ws is a minimal websocket server (RFC 6455, standard library only), as the hub's: binary frames are
terminal bytes both ways and text frames are JSON control. Terminals 1 and 3 send a few thousand lines of made-up
output with ANSI colours, then echo what comes. Terminal 2 acts as tmux with the mouse on: the alternate screen, and
a wheel report moves its lines. The log has "ws open", "ws input", "ws resize" and "ws wheel" lines for run.sh.
POST /api/terminals/{id}/send adds the text to the transcript 6 s later.
GET /stub/clear-history/{id} sends ESC[3J (clear the history) to each open socket of that terminal.
"""
import base64
import hashlib
import http.server
import json
import os
import re
import struct
import sys
import threading

TERMINALS = [
    {"id": 1, "title": "Fix the login redirect", "cli": "Claude Code", "provider": "claude", "status": "live",
     "state": "waiting", "ask": "Should I also update the tests for the **new** redirect rule?", "ask_kind": "question",
     "ask_input": "choice", "choices": [
         {"key": "1", "keys": ["1"], "label": "Yes, update them", "detail": "Adds two test cases for the new rule."},
         {"key": "2", "keys": ["2"], "label": "No"},
         {"key": "3", "keys": ["3"], "label": "Type something.", "text": True}],
     "needs_owner": True, "session_id": 501, "host": "box-a", "hub": "box-a", "cwd": "~/projects/web-app",
     "branch": "fix/login", "profile_label": "Personal", "model_label": "Opus 5.5"},
    {"id": 2, "title": "Database migration", "cli": "Codex", "provider": "codex", "status": "live", "state": "working",
     "session_id": 502, "host": "box-a", "hub": "box-a", "cwd": "~/projects/api", "model": "gpt-6"},
    # A shell has no transcript: the app must open it in Terminal.
    {"id": 3, "title": "", "cli": "shell", "provider": "shell", "status": "live", "state": "idle",
     "host": "box-b", "hub": "box-a", "cwd": "~"},
]

MESSAGES = [
    {"id": 1, "role": "user", "kind": "text", "text": "Fix the redirect after login. It goes to the old start page."},
    {"id": 2, "role": "assistant", "kind": "text",
     "text": "I will look at the **redirect rule** first.\n\n- read `routes.go`\n- change the default target"},
    {"id": 3, "role": "assistant", "kind": "tool_use", "tool_name": "Bash", "tool_use_id": "toolu_demo_1",
     "tool_input": "{\"command\": \"go test ./routes/...\"}"},
    {"id": 4, "role": "user", "kind": "tool_result", "tool_use_id": "toolu_demo_1", "text": "ok  demo/routes  0.02s"},
    {"id": 5, "role": "assistant", "kind": "text", "text": "The tests pass. The redirect now goes to `/home`."},
]

PAGE = """<!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">
<title>{title}</title><style>body{{background:#111827;color:#e5e7eb;font:16px sans-serif;margin:16px}}
a{{display:block;padding:16px;margin:12px 0;background:#1f2937;color:#93c5fd;border-radius:8px}}</style></head>
<body><h1>{title}</h1>{body}</body></html>"""


def workspace():
    links = "".join(f'<a href="/terminals/{t["id"]}">Open {t["title"]}</a>' for t in TERMINALS)
    return PAGE.format(title="Stub workspace", body="<p>Made-up sessions on a fake hub.</p>" + links)


STATIC = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "..", "hub", "internal", "web", "static")
STATIC_FILES = {"xterm/xterm.js", "xterm/xterm.css", "xterm/addon-fit.js", "xterm/addon-web-links.js", "termpane.js",
                "term.js"}


def terminal(tid):
    """The hub's terminal page in short: the hub's own xterm.js, termpane.js and term.js on the stub's websocket.
    An app build with the web view terminal (before the native one) shows this page."""
    return f"""<!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Terminal {tid}</title><link rel="stylesheet" href="/static/xterm/xterm.css">
<style>body{{background:#0d121c;color:#e5e7eb;font:15px sans-serif;margin:0}}
.term{{height:60vh;overflow:hidden;background:#0d1117;padding:6px}} .term .xterm,.termpane-x{{height:100%}}</style></head><body>
<main id="main" class="wrapw"><div id="term" class="term" data-term="{tid}" data-status="live" data-host="box-a"></div>
<div class="termmsg" id="termmsg"></div><span id="termstatus"></span>
<div class="keys" id="termkeys"><div class="keyrow"><button type="button" data-key="esc">Esc</button>
<button type="button" data-key="tab">Tab</button><button type="button" data-key="ctrlc">Interrupt</button></div>
<form id="termline" class="line"><input id="termin" placeholder="Type, then send"><button type="submit">Send</button></form></div></main>
<script src="/static/xterm/xterm.js" defer></script><script src="/static/xterm/addon-fit.js" defer></script>
<script src="/static/termpane.js" defer></script><script src="/static/term.js" defer></script></body></html>"""


HISTORY_LINES = 3000
COLOURS = ["32", "33", "36", "35", "31", "34", "90", "37"]


def history():
    """Made-up output: a few thousand coloured lines, then a marker that run.sh looks for."""
    out = ["\x1b[1;34mStub hub terminal\x1b[0m: made-up output\r\n"]
    for n in range(1, HISTORY_LINES + 1):
        c = COLOURS[n % len(COLOURS)]
        out.append(f"\x1b[{c}mline {n:04d}\x1b[0m: $ go test ./routes/... \x1b[2mok demo/routes 0.{n % 97:02d}s\x1b[0m\r\n")
    out.append("STUB READY \x1b[32m3000 lines\x1b[0m\r\n$ ")
    return "".join(out).encode()


def tmux_top(offset, rows):
    return max(0, HISTORY_LINES - rows - offset)


def tmux_line(n):
    return f"\x1b[{COLOURS[n % len(COLOURS)]}mpane line {n:04d}\x1b[0m\x1b[K"


def tmux_first(offset, rows):
    """Row 1 with tmux's copy-mode place mark."""
    return f"\x1b[1;1H{tmux_line(tmux_top(offset, rows))}  \x1b[30;43m[{offset}/{HISTORY_LINES - rows}]\x1b[0m"


def tmux_screen(offset, rows):
    """A full screen in the alternate buffer, as tmux draws it after a resize."""
    top = tmux_top(offset, rows)
    lines = [tmux_line(n) for n in range(top, top + rows)]
    return ("\x1b[H\x1b[2J" + "\r\n".join(lines) + tmux_first(offset, rows)).encode()


def tmux_scroll(old, new, rows):
    """What tmux 3.5 sends in copy mode for a wheel report: one line at a time, inserted (older) or deleted
    (newer), and the place mark again; not a full screen."""
    out, step = [], 1 if new > old else -1
    for offset in range(old + step, new + step, step):
        top = tmux_top(offset, rows)
        if step > 0:
            out.append(f"\x1b[H\x1b[1L{tmux_first(offset, rows)}\x1b[2;1H{tmux_line(top + 1)}")
        else:
            out.append(f"\x1b[H\x1b[1M\x1b[{rows};1H{tmux_line(top + rows - 1)}{tmux_first(offset, rows)}")
    return "".join(out).encode()


def ws_frame(opcode, data):
    head = bytes([0x80 | opcode])
    n = len(data)
    if n < 126:
        head += bytes([n])
    elif n < 65536:
        head += bytes([126]) + struct.pack(">H", n)
    else:
        head += bytes([127]) + struct.pack(">Q", n)
    return head + data


def ws_read(rfile):
    """One frame from the client (always masked): (opcode, payload), or None at the end."""
    head = rfile.read(2)
    if len(head) < 2:
        return None
    opcode, n = head[0] & 0x0F, head[1] & 0x7F
    if n == 126:
        n = struct.unpack(">H", rfile.read(2))[0]
    elif n == 127:
        n = struct.unpack(">Q", rfile.read(8))[0]
    mask = rfile.read(4) if head[1] & 0x80 else b"\0\0\0\0"
    data = rfile.read(n)
    return opcode, bytes(b ^ mask[i % 4] for i, b in enumerate(data))


def messages(query):
    m = re.search(r"(?:^|&)after=(\d+)", query)
    after = int(m.group(1)) if m else 0
    rows = [m for m in MESSAGES if m["id"] > after]
    return {"live": True, "last_id": MESSAGES[-1]["id"], "messages": rows}


SOCKETS = {}  # terminal id -> the send functions of its open sockets
SOCKETS_LOCK = threading.Lock()


class Hub(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"  # a websocket upgrade answers HTTP/1.1 101

    def do_GET(self):
        path, _, query = self.path.partition("?")
        if m := re.fullmatch(r"/terminals/(\d+)/ws", path):
            try:
                self.socket(int(m.group(1)), query)
            except (OSError, ValueError) as e:
                self.log_message("ws error %s", e)
            return
        kind, body = "application/json", None
        if path == "/api/cluster/nodes":
            body = {"self": {"node": "box-a"}, "nodes": []}
        elif path == "/api/terminals":
            body = TERMINALS
        elif m := re.fullmatch(r"/stub/clear-history/(\d+)", path):
            with SOCKETS_LOCK:
                senders = list(SOCKETS.get(int(m.group(1)), []))
            for send in senders:
                send(b"\x1b[3J")
            self.log_message("clear history %s sent=%d", m.group(1), len(senders))
            body = {"sent": len(senders)}
        elif re.fullmatch(r"/api/sessions/\d+/messages", path):
            body = messages(query)
        elif path == "/workspace":
            kind, body = "text/html; charset=utf-8", workspace()
        elif m := re.fullmatch(r"/terminals/(\d+)", path):
            kind, body = "text/html; charset=utf-8", terminal(m.group(1))
        elif re.fullmatch(r"/terminals/\d+/status", path):
            body = {"status": "live", "error": "", "host_live": True}
        elif path.startswith("/static/") and path[len("/static/"):] in STATIC_FILES:
            name = path[len("/static/"):]
            kind = "text/css" if name.endswith(".css") else "text/javascript"
            with open(os.path.join(STATIC, name), encoding="utf-8") as f:
                body = f.read()
        data = (body if isinstance(body, str) else json.dumps(body)).encode() if body is not None else b"{}"
        self.send_response(200 if body is not None else 404)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        """POST /api/terminals/{id}/send: the text shows in the transcript 6 s later, as an agent that reads it late."""
        data = self.rfile.read(int(self.headers.get("Content-Length", "0") or 0))
        m = re.fullmatch(r"/api/terminals/(\d+)/send", self.path)
        if not m:
            self.send_error(404)
            return
        body = json.loads(data or b"{}")
        text = body.get("text", "")
        if body.get("keys") and not text:
            self.log_message("keys %s %s", m.group(1), ",".join(body["keys"]))  # an answer button
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", "2")
            self.end_headers()
            self.wfile.write(b"{}")
            return
        self.log_message("send %s %r", m.group(1), text)

        def later():
            with SOCKETS_LOCK:
                MESSAGES.append({"id": MESSAGES[-1]["id"] + 1, "role": "user", "kind": "text", "text": text})

        threading.Timer(6, later).start()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", "2")
        self.end_headers()
        self.wfile.write(b"{}")

    def socket(self, tid, query):
        key = self.headers.get("Sec-WebSocket-Key", "")
        if self.headers.get("Upgrade", "").lower() != "websocket" or not key:
            self.send_error(400)
            return
        accept = base64.b64encode(hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest())
        self.send_response(101)
        self.send_header("Upgrade", "websocket")
        self.send_header("Connection", "Upgrade")
        self.send_header("Sec-WebSocket-Accept", accept.decode())
        self.end_headers()
        self.close_connection = True
        size = dict(p.split("=", 1) for p in query.split("&") if "=" in p)
        rows = int(size.get("rows", "40"))
        self.log_message("ws open %d cols=%s rows=%s origin=%s", tid, size.get("cols"), rows, self.headers.get("Origin"))

        write_lock = threading.Lock()

        def send(data, opcode=2):
            with write_lock:  # the clear-history hook writes from another thread
                for i in range(0, max(len(data), 1), 4096):
                    self.wfile.write(ws_frame(opcode, data[i:i + 4096]))
                self.wfile.flush()

        with SOCKETS_LOCK:
            SOCKETS.setdefault(tid, []).append(send)
        try:
            self.serve_socket(tid, rows, send)
        finally:
            with SOCKETS_LOCK:
                SOCKETS[tid].remove(send)

    def serve_socket(self, tid, rows, send):
        tmux, offset = tid == 2, 0

        if tmux:
            send(b"\x1b[?1049h\x1b[?1000h\x1b[?1006h" + tmux_screen(offset, rows))
        else:
            send(history())
        while True:
            frame = ws_read(self.rfile)
            if frame is None:
                break
            opcode, data = frame
            if opcode == 8:
                send(data[:2], 8)
                break
            if opcode == 9:
                send(data, 10)
            elif opcode == 1:
                self.log_message("ws resize %d %s", tid, data.decode("utf-8", "replace"))
                control = json.loads(data)
                if control.get("t") == "resize":
                    rows = int(control["rows"])
                    offset = min(offset, HISTORY_LINES - rows)  # more rows: less history above the screen
                    if tmux:
                        send(tmux_screen(offset, rows))
            elif opcode == 2:
                wheel = re.findall(rb"\x1b\[<(64|65);\d+;\d+M", data)
                if tmux and wheel:
                    start = offset
                    for button in wheel:
                        offset = min(max(0, offset + (5 if button == b"64" else -5)), HISTORY_LINES - rows)
                    self.log_message("ws wheel %d offset=%d", tid, offset)
                    if offset != start:
                        send(tmux_scroll(start, offset, rows))
                else:
                    self.log_message("ws input %d %r", tid, data)
                    send(data.replace(b"\r", b"\r\n"))
        self.log_message("ws closed %d", tid)

    def log_message(self, fmt, *args):
        print("stubhub: " + fmt % args, file=sys.stderr, flush=True)


server = http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Hub)
server.daemon_threads = True
server.serve_forever()
