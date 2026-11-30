"""A fake hub on loopback for the screenshot job: one node and the sessions in terminals.json. Made-up data only."""
import http.server
import pathlib
import sys

TERMINALS = (pathlib.Path(__file__).parent / "terminals.json").read_bytes()
ROUTES = {"/api/cluster/nodes": b'{"self": {"node": "studio"}, "nodes": []}', "/api/terminals": TERMINALS}


class Hub(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = ROUTES.get(self.path.split("?")[0])
        self.send_response(200 if body else 404)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(body or b"{}")


http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Hub).serve_forever()
