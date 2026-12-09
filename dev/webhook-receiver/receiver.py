#!/usr/bin/env python3
"""A webhook receiver that records what the bank would have been told.

It answers 200 to every delivery and appends the body to /data/deliveries.jsonl, so a
test can assert on what actually arrived rather than on what the worker said it sent.
"""
import json
import ssl
from http.server import BaseHTTPRequestHandler, HTTPServer

RECORD = "/data/deliveries.jsonl"


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(length).decode("utf-8", "replace")

        entry = {
            "path": self.path,
            "headers": {k.lower(): v for k, v in self.headers.items()},
            "body": body,
        }
        with open(RECORD, "a", encoding="utf-8") as handle:
            handle.write(json.dumps(entry) + "\n")

        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(b'{"ok":true}')

    def log_message(self, fmt, *args):
        print("%s - %s" % (self.address_string(), fmt % args), flush=True)


if __name__ == "__main__":
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain("/certs/cert.pem", "/certs/key.pem")

    server = HTTPServer(("0.0.0.0", 8443), Handler)
    server.socket = context.wrap_socket(server.socket, server_side=True)
    print("webhook receiver listening on https://0.0.0.0:8443", flush=True)
    server.serve_forever()
