#!/usr/bin/env python3
"""Synthetic website of the publish_page flow: serves public/ of the newest commit on the synthetic remote, read only.

After a push the app asks the site for what it sent; the real site would serve the pushed commit the same way.
Usage: publish_site.py <bare repository> <port>. Listens on 127.0.0.1 only; stops when killed, or by itself after 15 minutes."""
import signal
import subprocess
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import unquote, urlsplit


class Site(BaseHTTPRequestHandler):
    def do_GET(self):
        path = unquote(urlsplit(self.path).path).lstrip("/")
        found = subprocess.run(["git", "-C", sys.argv[1], "cat-file", "blob", f"main:public/{path}"], capture_output=True)
        self.send_response(200 if found.returncode == 0 else 404)
        self.send_header("Content-Type", "text/html" if path.endswith(".html") else "application/octet-stream")
        self.send_header("Content-Length", str(len(found.stdout)))
        self.end_headers()
        self.wfile.write(found.stdout)

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    signal.alarm(900)
    HTTPServer(("127.0.0.1", int(sys.argv[2])), Site).serve_forever()
