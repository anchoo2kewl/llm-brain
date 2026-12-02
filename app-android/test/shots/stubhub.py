"""A fake hub on loopback for the Android screenshot job. Made-up data only. Each request is logged to stderr."""
import http.server
import json
import re
import sys

TERMINALS = [
    {"id": 1, "title": "Fix the login redirect", "cli": "Claude Code", "provider": "claude", "status": "live",
     "state": "waiting", "ask": "Should I also update the tests for the **new** redirect rule?", "ask_kind": "question",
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


def terminal(tid):
    """A terminal page with the hub's chrome around #term. The app must hide the parts marked in red."""
    lines = "<br>".join(f"line {n}: $ go test ./routes/..." for n in range(1, 61))
    chrome = "background:#b91c1c;color:#fff;padding:16px;margin:0"
    return f"""<!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Terminal {tid}</title><style>body{{background:#0d121c;color:#e5e7eb;font:15px sans-serif;margin:0}}
.term{{height:60vh;overflow:hidden;font:13px monospace;background:#0d1117;padding:6px}}
.tabbar{{position:fixed;left:0;right:0;bottom:0}} .keys button{{padding:6px 10px}}</style></head><body>
<a class="skip" href="#main">Skip to content</a><header class="bar" style="{chrome}">HUB HEADER: must be hidden</header>
<main id="main" class="wrapw"><div class="top termtop" style="{chrome}">TERMTOP: must be hidden</div>
<div class="row actions termbar" style="{chrome}">TERMBAR: must be hidden</div>
<div id="term" class="term">{lines}</div><div class="termmsg" id="termmsg"></div>
<div class="keys" id="termkeys"><div class="keyrow"><button>Esc</button><button>Tab</button><button>Interrupt</button></div>
<form id="termline" class="line"><input id="termin" placeholder="Type, then send"><button type="submit">Send</button></form></div>
<p class="mut small" style="{chrome}">NOTE: must be hidden</p></main>
<nav class="tabbar" style="{chrome}">TAB BAR: must be hidden</nav></body></html>"""


def messages(query):
    m = re.search(r"(?:^|&)after=(\d+)", query)
    after = int(m.group(1)) if m else 0
    rows = [m for m in MESSAGES if m["id"] > after]
    return {"live": True, "last_id": MESSAGES[-1]["id"], "messages": rows}


class Hub(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        path, _, query = self.path.partition("?")
        kind, body = "application/json", None
        if path == "/api/cluster/nodes":
            body = {"self": {"node": "box-a"}, "nodes": []}
        elif path == "/api/terminals":
            body = TERMINALS
        elif re.fullmatch(r"/api/sessions/\d+/messages", path):
            body = messages(query)
        elif path == "/workspace":
            kind, body = "text/html; charset=utf-8", workspace()
        elif m := re.fullmatch(r"/terminals/(\d+)", path):
            kind, body = "text/html; charset=utf-8", terminal(m.group(1))
        data = (body if isinstance(body, str) else json.dumps(body)).encode() if body is not None else b"{}"
        self.send_response(200 if body is not None else 404)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, fmt, *args):
        print("stubhub: " + fmt % args, file=sys.stderr, flush=True)


http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Hub).serve_forever()
