#!/usr/bin/env python3
"""Self-hosts the Flutter web engine's fallback fonts so the app never contacts Google at runtime.

The engine loads Roboto and, for glyphs the bundled Google Sans lacks (CJK, Thai, emoji,
symbols, rarer scripts), Noto fonts from `fontFallbackBaseUrl`, which defaults to
https://fonts.gstatic.com/s/. web/flutter_bootstrap.js points it at `fallback-fonts/` on our
own origin instead, and this script fills that folder after `flutter build web`:

  1. reads every font path ("<family>/v<N>/<file>.woff2|ttf") from the built engine
     (build/web/main.dart.js; the wasm build embeds the same engine and list);
  2. downloads the missing ones once into a cache (build/fallback_fonts_cache, survives
     rebuilds; `flutter clean` drops it);
  3. copies them to build/web/fallback-fonts/<path>.

The paths carry the font version, so they are cached as immutable (web/_headers). The fonts are
SIL OFL 1.1 (Noto, Roboto: Google). Only public font files are downloaded, at build time.

    python3 tool/fallback_fonts.py [--web build/web] [--cache build/fallback_fonts_cache]

Standard library only.
"""

import argparse
import concurrent.futures
import os
import re
import shutil
import sys
import urllib.request

SOURCE = "https://fonts.gstatic.com/s/"
PATH_RE = re.compile(r'"([a-z0-9]+/v[0-9]+/[A-Za-z0-9_\-]+(?:\.[0-9]+)?\.(?:woff2|ttf))"')


def font_paths(main_js):
    with open(main_js, encoding="utf-8") as f:
        return sorted(set(PATH_RE.findall(f.read())))


def fetch(path, cache):
    dest = os.path.join(cache, path)
    if os.path.exists(dest) and os.path.getsize(dest) > 0:
        return path, False
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    req = urllib.request.Request(SOURCE + path, headers={"User-Agent": "liso-web-build"})
    with urllib.request.urlopen(req, timeout=60) as res:
        data = res.read()
    if not data:
        raise RuntimeError(f"empty response for {path}")
    tmp = dest + ".part"
    with open(tmp, "wb") as f:
        f.write(data)
    os.replace(tmp, dest)
    return path, True


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--web", default="build/web")
    ap.add_argument("--cache", default="build/fallback_fonts_cache")
    args = ap.parse_args()

    main_js = os.path.join(args.web, "main.dart.js")
    if not os.path.exists(main_js):
        sys.exit(f"{main_js} not found: run flutter build web first")
    paths = font_paths(main_js)
    if not any(p.startswith("roboto/") for p in paths) or len(paths) < 50:
        sys.exit(f"found only {len(paths)} fallback font paths in {main_js}: engine format changed?")

    with concurrent.futures.ThreadPoolExecutor(max_workers=16) as pool:
        downloaded = sum(new for _, new in pool.map(lambda p: fetch(p, args.cache), paths))

    out = os.path.join(args.web, "fallback-fonts")
    shutil.rmtree(out, ignore_errors=True)
    total = 0
    for p in paths:
        dest = os.path.join(out, p)
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        shutil.copyfile(os.path.join(args.cache, p), dest)
        total += os.path.getsize(dest)
    print(f"fallback fonts: {len(paths)} files ({downloaded} downloaded), "
          f"{total / 1048576:.1f} MiB in {out}")


if __name__ == "__main__":
    main()
