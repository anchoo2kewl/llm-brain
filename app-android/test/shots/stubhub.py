"""A fake hub on loopback for the Android screenshot job. Made-up data only. Each request is logged to stderr."""
import http.server
import json
import re
import sys

TERMINALS = [
    {"id": 1, "title": "Fix the login redirect", "cli": "Claude Code", "provider": "claude", "status": "live",
     "session_id": 501, "host": "studio", "hub": "studio"},
    {"id": 2, "title": "Database migration", "cli": "Codex", "provider": "codex", "status": "live",
     "session_id": 502, "host": "studio", "hub": "studio"},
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
    return PAGE.format(title="Stub workspace", body="<p>Two made-up sessions on a fake hub.</p>" + links)


def terminal(tid):
    return PAGE.format(title=f"Terminal {tid}", body='<div id="term">$ go test ./routes/...<br>ok  demo/routes</div>')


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
            body = {"self": {"node": "studio"}, "nodes": []}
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
