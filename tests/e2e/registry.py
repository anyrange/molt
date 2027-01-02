"""A registry with logins that can be told to fail. It passes reads on to a plain registry.

:443 works like GHCR: each request needs a token, and a token for `private/` needs the password.
:5443 wants the password itself. :9000/<mode> sets what goes wrong: ok, error, drop or nodigest.
"""
import base64, http.client, http.server, json, ssl, threading, urllib.parse

LOGIN = "Basic " + base64.b64encode(b"user:secret").decode()
mode = "ok"


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def reply(self, status, headers=(), body=b""):
        self.send_response(status)
        for name, value in headers:
            self.send_header(name, value)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def do_GET(self):
        global mode
        port = self.server.server_address[1]
        url = urllib.parse.urlparse(self.path)
        login = self.headers.get("Authorization")
        if port == 9000:
            mode = url.path[1:]
            return self.reply(200)
        if mode == "drop":
            self.close_connection = True
            return self.connection.close()
        if mode == "error":
            return self.reply(503)
        if url.path == "/token":
            scope = urllib.parse.parse_qs(url.query).get("scope", [""])[0]
            if login not in (None, LOGIN) or (":private/" in scope and login != LOGIN):
                return self.reply(401)
            return self.reply(200, body=json.dumps({"token": scope}).encode())
        repo = url.path.removeprefix("/v2/").rsplit("/", 2)[0]
        if port == 5443 and login != LOGIN:
            return self.reply(401, [("WWW-Authenticate", 'Basic realm="test"')])
        scope = f"repository:{repo}:pull"
        if port == 443 and login != f"Bearer {scope}":
            host = self.headers["Host"]
            challenge = f'Bearer realm="https://{host}/token",service="{host}",scope="{scope}"'
            return self.reply(401, [("WWW-Authenticate", challenge)])
        upstream = http.client.HTTPConnection("plain", 5000)
        accept = ", ".join(self.headers.get_all("Accept", []))
        # Only two tags at a time, as some registries give fewer than they are asked for.
        upstream.request(self.command, self.path.replace("n=1000", "n=2"), headers={"Accept": accept} if accept else {})
        answer = upstream.getresponse()
        keep = {"content-type", "link", "docker-content-digest"} - ({"docker-content-digest"} if mode == "nodigest" else set())
        headers = [(k, v) for k, v in answer.getheaders() if k.lower() in keep]
        if self.command == "HEAD":
            self.send_response(answer.status)
            for name, value in headers + [("Content-Length", answer.getheader("Content-Length", "0"))]:
                self.send_header(name, value)
            return self.end_headers()
        self.reply(answer.status, headers, answer.read())

    do_HEAD = do_GET

    def do_POST(self):
        """containerd asks for a token this way first, then falls back to GET, as with GHCR."""
        self.rfile.read(int(self.headers.get("Content-Length", 0)))
        self.reply(405)


tls = ssl.create_default_context(ssl.Purpose.CLIENT_AUTH)
tls.load_cert_chain("/certs/server.crt", "/certs/server.key")
for port in (443, 5443, 9000):
    server = http.server.ThreadingHTTPServer(("", port), Handler)
    if port != 9000:
        server.socket = tls.wrap_socket(server.socket, server_side=True, do_handshake_on_connect=False)
    threading.Thread(target=server.serve_forever).start()
