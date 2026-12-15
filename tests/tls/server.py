"""Tiny HTTPS + HTTP test server for the addon's non-blocking HTTP client.

Usage: python3 server.py <https_port> <http_port>
Paths:
  GET  /json     -> JSON with Content-Length
  GET  /chunked  -> JSON with Transfer-Encoding: chunked
  POST /echo     -> echoes the request body back as JSON
  GET  /slow     -> waits 30s before answering (timeout test)
"""
import json
import ssl
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = __file__.rsplit("/", 1)[0]


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def _send_json(self, obj, chunked=False):
        data = json.dumps(obj).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        if chunked:
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            for i in range(0, len(data), 7):
                piece = data[i : i + 7]
                self.wfile.write(b"%x\r\n%s\r\n" % (len(piece), piece))
            self.wfile.write(b"0\r\n\r\n")
        else:
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

    def do_GET(self):
        if self.path == "/json":
            self._send_json({"ok": True, "items": list(range(50)), "pad": "x" * 20000})
        elif self.path == "/chunked":
            self._send_json({"ok": True, "chunked": True, "text": "hello world " * 10}, chunked=True)
        elif self.path == "/slow":
            time.sleep(30)
            self._send_json({"ok": True})
        else:
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()

    def do_POST(self):
        n = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(n).decode()
        self._send_json({"echo": json.loads(body), "ua": self.headers.get("User-Agent")})


def serve(server):
    server.serve_forever()


if __name__ == "__main__":
    https_port, http_port = int(sys.argv[1]), int(sys.argv[2])
    https = ThreadingHTTPServer(("127.0.0.1", https_port), Handler)
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(f"{HERE}/server.pem", f"{HERE}/server.key")
    https.socket = ctx.wrap_socket(https.socket, server_side=True)
    plain = ThreadingHTTPServer(("127.0.0.1", http_port), Handler)
    threading.Thread(target=serve, args=(plain,), daemon=True).start()
    print("ready", flush=True)
    serve(https)
