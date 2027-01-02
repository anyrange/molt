"""GitHub Contents fixture. All files must be requested at the resolved commit."""
import json
import ssl
import re
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        version = Path("/fixture/version").read_text().strip()
        sha = version * 40
        if self.headers.get("Authorization") != "Bearer test":
            return self.send_error(401)
        path = re.sub(r"^/repos/org/app-[0-9]+/", "/repos/org/shop/", self.path)
        # A repository that somebody adds on the page, which always has the same.
        if path == "/repos/org/extra/commits/main":
            body = sha
        elif path == f"/repos/org/extra/contents/prod?ref={sha}":
            body = json.dumps([{"name": "app.yaml", "type": "file", "sha": "e" * 40}])
        elif path == f"/repos/org/extra/contents/prod/app.yaml?ref={sha}":
            body = "apiVersion: v1\nkind: ConfigMap\nmetadata: {name: extra}\ndata: {mode: extra}"
        elif path == "/repos/org/shop/commits/main":
            # As GitHub does it: only the hash, and nothing at all if the client has it already.
            assert self.headers.get("Accept") == "application/vnd.github.sha"
            if self.headers.get("If-None-Match") == f'"{sha}"':
                self.send_response(304)
                self.end_headers()
                return
            body = sha
        elif path in (f"/repos/org/shop/git/commits/{sha}", f"/repos/org/extra/git/commits/{sha}"):
            body = json.dumps({"author": {"name": "Robin", "date": "2027-01-01T00:00:10Z"}, "message": f"commit {version}\n\nmore"})
        elif path == f"/repos/org/shop/contents/prod?ref={sha}":
            body = json.dumps([{"name": "app.yaml", "type": "file", "sha": sha}])
        elif path == f"/repos/org/shop/contents/prod/app.yaml?ref={sha}":
            body = Path("/fixture/" + version).read_text().replace("APPNAME", self.path.split("/")[3])
        else:
            return self.send_error(404)
        self.send_response(200)
        self.send_header("ETag", f'"{sha}"')
        self.send_header("Content-Length", str(len(body.encode())))
        self.end_headers()
        self.wfile.write(body.encode())


server = HTTPServer(("", 443), Handler)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain("/fixture/server.crt", "/fixture/server.key")
server.socket = context.wrap_socket(server.socket, server_side=True)
server.serve_forever()
