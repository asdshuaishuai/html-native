#!/usr/bin/env python3
"""IPv6 local HTTP server for M3 hx e2e (::1)."""
import socket, sys
from http.server import HTTPServer
from server import H

class S6(HTTPServer):
    address_family = socket.AF_INET6

if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 18081
    S6(("::1", port), H).serve_forever()
