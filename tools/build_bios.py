#!/usr/bin/env python3
"""
Pack and minify LunaBIOS Stage 0 (src/bios/stage0.lua) into dist/blade/startup.lua,
enforcing the CC:CE Computer Module BIOS_CAPACITY = 4096 bytes limit (including cmos.cfg reserve).
"""

import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "src", "bios", "stage0.lua")
OUT_DIR = os.path.join(ROOT, "dist", "blade")
OUT = os.path.join(OUT_DIR, "startup.lua")

BIOS_CAPACITY = 4096
CMOS_RESERVE = 256
MAX_STARTUP_BYTES = BIOS_CAPACITY - CMOS_RESERVE


def minify_lua(src: str) -> str:
    """Safe Lua minifier that preserves string literals and removes comments/redundant whitespace."""
    tokens = []
    i = 0
    n = len(src)

    while i < n:
        ch = src[i]

        # Long bracket string [[...]] or [=[...]=]
        if ch == "[" and (i + 1 < n and src[i + 1] in ("[", "=")):
            eq = 0
            j = i + 1
            while j < n and src[j] == "=":
                eq += 1
                j += 1
            if j < n and src[j] == "[":
                end_seq = "]" + ("=" * eq) + "]"
                end_pos = src.find(end_seq, j + 1)
                if end_pos == -1:
                    end_pos = n
                else:
                    end_pos += len(end_seq)
                tokens.append(("STR", src[i:end_pos]))
                i = end_pos
                continue

        # Comments (--[[...]] or --...)
        if ch == "-" and i + 1 < n and src[i + 1] == "-":
            if i + 2 < n and src[i + 2] == "[":
                eq = 0
                j = i + 3
                while j < n and src[j] == "=":
                    eq += 1
                    j += 1
                if j < n and src[j] == "[":
                    end_seq = "]" + ("=" * eq) + "]"
                    end_pos = src.find(end_seq, j + 1)
                    i = n if end_pos == -1 else end_pos + len(end_seq)
                    tokens.append(("WS", "\n"))
                    continue
            nl = src.find("\n", i + 2)
            i = n if nl == -1 else nl
            continue

        # Quoted string
        if ch in ('"', "'"):
            quote = ch
            j = i + 1
            while j < n:
                if src[j] == "\\":
                    j += 2
                    continue
                if src[j] == quote:
                    j += 1
                    break
                j += 1
            tokens.append(("STR", src[i:j]))
            i = j
            continue

        # Whitespace
        if ch in (" ", "\t", "\r", "\n"):
            has_nl = False
            j = i
            while j < n and src[j] in (" ", "\t", "\r", "\n"):
                if src[j] == "\n":
                    has_nl = True
                j += 1
            tokens.append(("WS", "\n" if has_nl else " "))
            i = j
            continue

        # Identifier / number
        if ch.isalnum() or ch == "_":
            j = i + 1
            while j < n and (src[j].isalnum() or src[j] == "_"):
                j += 1
            tokens.append(("ID", src[i:j]))
            i = j
            continue

        # Multi-char operators
        two = src[i : i + 2]
        if two in ("..", "==", "~=", "<=", ">=", "::"):
            tokens.append(("OP", two))
            i += 2
            continue

        tokens.append(("OP", ch))
        i += 1

    # Reconstruct with minimal whitespace
    out = []
    prev_kind = None
    pending_ws = None

    for kind, val in tokens:
        if kind == "WS":
            if pending_ws is None or val == "\n":
                pending_ws = val
            continue

        if prev_kind is not None:
            need_space = False
            if prev_kind == "ID" and kind == "ID":
                need_space = True
            elif prev_kind == "ID" and kind == "STR" and val.startswith("[["):
                need_space = False
            elif prev_kind == "OP" and kind == "OP" and pending_ws == "\n":
                # Preserve newline only if needed? In Lua, newlines are almost always optional
                need_space = False

            if need_space:
                out.append(" ")

        out.append(val)
        prev_kind = kind
        pending_ws = None

    return "".join(out).strip() + "\n"


def main() -> int:
    with open(SRC, "r", encoding="utf-8") as f:
        raw = f.read()

    minified = minify_lua(raw)
    os.makedirs(OUT_DIR, exist_ok=True)
    with open(OUT, "w", encoding="utf-8") as f:
        f.write(minified)

    raw_len = len(raw.encode("utf-8"))
    min_len = len(minified.encode("utf-8"))
    print(f"Stage 0 source:   {raw_len} bytes")
    print(f"Stage 0 minified: {min_len} bytes (limit: {MAX_STARTUP_BYTES} bytes, total blade: {BIOS_CAPACITY} bytes)")

    if min_len > MAX_STARTUP_BYTES:
        print(f"ERROR: Minified startup.lua exceeds {MAX_STARTUP_BYTES} bytes by {min_len - MAX_STARTUP_BYTES} bytes!", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
