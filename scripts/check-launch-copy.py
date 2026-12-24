#!/usr/bin/env python3
"""Writes each field's real character count into launch-copy.md and fails if one is over its limit.

A field is a "Count: N / LIMIT" line followed by a ```text block.
"""
import pathlib
import re
import sys

path = pathlib.Path(sys.argv[1])
over, fields = [], 0


def count(match):
    global fields
    fields += 1
    limit, body = int(match[1]), match[2]
    if len(body) > limit:
        over.append(f"{len(body)} > {limit}: {body.splitlines()[0][:50]}")
    return f"Count: {len(body)} / {limit}\n\n```text\n{body}\n```"


text = path.read_text(encoding="utf-8")
new = re.sub(r"Count: \d+ / (\d+)\n\n```text\n(.*?)\n```", count, text, flags=re.S)
if fields != text.count("```text"):
    sys.exit("launch-copy.md: a text block has no Count line")
path.write_text(new, encoding="utf-8")
if over:
    sys.exit("Over limit:\n" + "\n".join(over))
print(f"launch copy: {fields} fields within limits")
