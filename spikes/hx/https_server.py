#!/usr/bin/env python3
"""Tiny local HTTPS server for M3 hx e2e (self-signed cert; tests use --tls-insecure)."""
import ssl, sys
from http.server import HTTPServer
from server import H

if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 18443
    cert = sys.argv[2] if len(sys.argv) > 2 else "spikes/hx/out/https/cert.pem"
    key = sys.argv[3] if len(sys.argv) > 3 else "spikes/hx/out/https/key.pem"
    httpd = HTTPServer(("127.0.0.1", port), H)
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(cert, key)
    httpd.socket = ctx.wrap_socket(httpd.socket, server_side=True)
    httpd.serve_forever()
