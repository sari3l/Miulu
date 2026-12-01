#!/usr/bin/env python3
"""Serve an assembled site like GitHub Pages: unknown paths fall back to /404.html.

Usage: python3 script/serve_site.py [site-dir] [port]
"""
import functools
import http.server
import os
import sys

root = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else ".build/site")
port = int(sys.argv[2] if len(sys.argv) > 2 else 4173)


class PagesHandler(http.server.SimpleHTTPRequestHandler):
    extensions_map = {**http.server.SimpleHTTPRequestHandler.extensions_map, ".mjs": "text/javascript"}

    def send_error(self, code, message=None, explain=None):
        fallback = os.path.join(root, "404.html")
        if code == 404 and os.path.exists(fallback):
            with open(fallback, "rb") as page:
                body = page.read()
            self.send_response(404)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(body)
            return
        super().send_error(code, message, explain)


handler = functools.partial(PagesHandler, directory=root)
with http.server.ThreadingHTTPServer(("127.0.0.1", port), handler) as server:
    print(f"Serving {root} at http://127.0.0.1:{port}", flush=True)
    server.serve_forever()
