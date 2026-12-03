#!/usr/bin/env python3
"""Serves a Flutter web build locally with the same headers as production.

Reads `_headers` from the served folder (Cloudflare Workers static-assets syntax, see
web/_headers): CSP, COOP/COEP (cross-origin isolation for OPFS SQLite and multithreaded
skwasm) and Cache-Control. For local development it also lets the page reach a sync server on
localhost over plain http/ws, and drops HSTS and upgrade-insecure-requests.

    python3 tool/serve_web.py [--port 8686] [--dir build/web]

Binds to 127.0.0.1 and ::1 only. Standard library only.
"""

import argparse
import fnmatch
import functools
import http.server
import os
import socket
import sys
import threading

LOCAL_CONNECT = "http://localhost:* ws://localhost:* http://127.0.0.1:* ws://127.0.0.1:*"


def parse_headers_file(path):
    """Returns [(pattern, [(name, value | None)])]; value None means "! name" (detach)."""
    rules = []
    if not os.path.exists(path):
        return rules
    current = None
    with open(path, encoding="utf-8") as f:
        for raw in f:
            line = raw.rstrip("\n")
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            if not line[0].isspace():
                current = (line.strip(), [])
                rules.append(current)
                continue
            if current is None:
                continue
            entry = line.strip()
            if entry.startswith("!"):
                current[1].append((entry[1:].strip(), None))
            elif ":" in entry:
                name, value = entry.split(":", 1)
                current[1].append((name.strip(), value.strip()))
    return rules


def localize(name, value):
    """Adjusts production headers for http://localhost."""
    lower = name.lower()
    if lower == "strict-transport-security":
        return None
    if lower == "content-security-policy":
        parts = []
        for d in (p.strip() for p in value.split(";")):
            if not d or d == "upgrade-insecure-requests":
                continue
            if d.startswith("connect-src"):
                d = f"{d} {LOCAL_CONNECT}"
            parts.append(d)
        return "; ".join(parts)
    return value


def headers_for(rules, url_path):
    out = {}
    for pattern, entries in rules:
        if not fnmatch.fnmatchcase(url_path, pattern):
            continue
        for name, value in entries:
            key = name.lower()
            if value is None:
                out.pop(key, None)
            elif key in out:
                out[key] = (out[key][0], f"{out[key][1]}, {value}")
            else:
                out[key] = (name, value)
    result = []
    for name, value in out.values():
        value = localize(name, value)
        if value is not None:
            result.append((name, value))
    return result


class Handler(http.server.SimpleHTTPRequestHandler):
    extensions_map = {
        **http.server.SimpleHTTPRequestHandler.extensions_map,
        ".wasm": "application/wasm",
        ".mjs": "text/javascript",
        ".js": "text/javascript",
        ".json": "application/json",
        ".symbols": "text/plain",
    }

    def __init__(self, *args, rules, **kwargs):
        self._rules = rules
        super().__init__(*args, **kwargs)

    def send_head(self):
        # Single-page fallback: unknown extension-less paths serve index.html.
        path = self.translate_path(self.path)
        if not os.path.exists(path) and "." not in os.path.basename(self.path.split("?")[0]):
            self.path = "/index.html"
        return super().send_head()

    def end_headers(self):
        url_path = self.path.split("?", 1)[0].split("#", 1)[0]
        for name, value in headers_for(self._rules, url_path):
            self.send_header(name, value)
        super().end_headers()

    def log_message(self, fmt, *args):
        sys.stderr.write("%s %s\n" % (self.log_date_time_string(), fmt % args))


class V6Server(http.server.ThreadingHTTPServer):
    address_family = socket.AF_INET6


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--port", type=int, default=8686)
    ap.add_argument("--dir", default=os.path.join(os.path.dirname(__file__), "..", "build", "web"))
    args = ap.parse_args()
    root = os.path.abspath(args.dir)
    if not os.path.exists(os.path.join(root, "index.html")):
        sys.exit(f"{root}/index.html not found: run `flutter build web --wasm ...` first")
    rules = parse_headers_file(os.path.join(root, "_headers"))
    handler = functools.partial(Handler, directory=root, rules=rules)
    servers = [http.server.ThreadingHTTPServer(("127.0.0.1", args.port), handler)]
    try:
        servers.append(V6Server(("::1", args.port), handler))
    except OSError:
        pass
    for s in servers[1:]:
        threading.Thread(target=s.serve_forever, daemon=True).start()
    print(f"Serving {root} at http://localhost:{args.port} ({len(rules)} header rules)", flush=True)
    try:
        servers[0].serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
