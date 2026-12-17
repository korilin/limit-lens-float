#!/usr/bin/env python3
"""Read VERSION or check whether a pushed commit should be released."""
import re
import subprocess
import sys
from pathlib import Path


def parse(raw):
    value = raw.strip()
    if not re.fullmatch(r"(?:0|[1-9][0-9]{0,3})(?:\.(?:0|[1-9][0-9]?)){2}", value):
        raise SystemExit("VERSION 必须为 major.minor.patch，例如 1.3.1")
    return tuple(map(int, value.split(".")))


def previous_version(before):
    if before == "0" * 40:
        return None
    if not re.fullmatch("[0-9a-f]{40}", before):
        raise SystemExit("无效的提交 ID")
    files = subprocess.check_output(["git", "ls-tree", "--name-only", before, "VERSION"], text=True)
    if files.strip():
        return parse(subprocess.check_output(["git", "show", before + ":VERSION"], text=True))
    # Migration from the hard-coded version in the original build script.
    script = subprocess.check_output(["git", "show", before + ":scripts/build.sh"], text=True)
    return parse(re.search(r"CFBundleShortVersionString</key><string>([0-9.]+)</string>", script)[1])


if __name__ == "__main__":
    current = parse(Path("VERSION").read_text())
    if len(sys.argv) > 1:
        previous = previous_version(sys.argv[1])
        if previous and current < previous:
            raise SystemExit("版本号不能回退")
        if not previous or previous == current:
            sys.exit(0)
    print(".".join(map(str, current)))
