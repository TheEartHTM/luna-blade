#!/usr/bin/env python3
"""
Local HTTP Repository Server for Luna OS 'dust -L'
Serves repo_dist/core/ at http://127.0.0.1:8787
"""

import argparse
import functools
import http.server
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_DIR = os.path.join(ROOT, "repo_dist")


class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, fmt, *args):
        sys.stdout.write(f"[repo] {self.address_string()} - {fmt % args}\n")
        sys.stdout.flush()


def main() -> int:
    parser = argparse.ArgumentParser(description="Luna OS local dust repository server")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8787)
    parser.add_argument("--dir", default=DEFAULT_DIR)
    args = parser.parse_args()

    if not os.path.isdir(args.dir):
        print(f"Repo directory missing: {args.dir}. Run tools/repo_build.py first.", file=sys.stderr)
        return 1

    handler = functools.partial(QuietHandler, directory=args.dir)
    server = http.server.ThreadingHTTPServer((args.host, args.port), handler)
    print(f"Luna dust repo serving {args.dir} on http://{args.host}:{args.port}")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
