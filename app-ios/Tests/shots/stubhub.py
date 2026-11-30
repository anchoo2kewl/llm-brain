"""A fake hub on loopback for the screenshot job: one node and the sessions in terminals.json. Made-up data only."""
import datetime
import http.server
import json
import pathlib
import sys

TIMES = ("updated", "state_since", "needs_owner_since")  # minutes before now in terminals.json


def terminals():
    now = datetime.datetime.now(datetime.timezone.utc)
    rows = json.loads((pathlib.Path(__file__).parent / "terminals.json").read_text())
    for row in rows:
        for key in TIMES:
            if key in row:
                row[key] = (now - datetime.timedelta(minutes=row[key])).strftime("%Y-%m-%dT%H:%M:%SZ")
    return json.dumps(rows).encode()


ROUTES = {"/api/cluster/nodes": lambda: b'{"self": {"node": "studio"}, "nodes": []}', "/api/terminals": terminals}


class Hub(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        route = ROUTES.get(self.path.split("?")[0])
        body = route() if route else None
        self.send_response(200 if body else 404)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(body or b"{}")


http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Hub).serve_forever()
