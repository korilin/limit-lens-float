#!/usr/bin/env python3
"""List commits since the previous published stable release on this history."""
import os
import re
import subprocess
import sys


def output(*args):
    return subprocess.check_output(args, text=True).strip()


def version(tag):
    return tuple(map(int, tag[1:].split(".")))


def previous_release(repo, target, head):
    tags = output(
        "gh", "api", "--paginate", f"repos/{repo}/releases?per_page=100",
        "--jq", ".[] | select(.draft == false and .prerelease == false) | .tag_name",
    ).splitlines()
    stable = [tag for tag in tags if re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", tag)]
    for tag in sorted(stable, key=version, reverse=True):
        if version(tag) >= version(target):
            continue
        status = subprocess.run(["git", "merge-base", "--is-ancestor", "refs/tags/" + tag, head])
        if status.returncode == 0:
            return tag
        if status.returncode != 1:
            status.check_returncode()
    return None


if __name__ == "__main__":
    repo = os.environ["GITHUB_REPOSITORY"]
    target = "v" + sys.argv[1]
    head = output("git", "rev-parse", "--verify", sys.argv[2] + "^{commit}")
    previous = previous_release(repo, target, head)
    span = f"refs/tags/{previous}..{head}" if previous else head
    commits = output("git", "log", "--topo-order", "--format=%H%x09%s", span)
    if not commits:
        raise SystemExit("发布范围内没有提交")
    for line in commits.splitlines():
        sha, title = line.split("\t", 1)
        title = re.sub(r"([\\`*_\[\]<>])", r"\\\1", title)
        print(f"- [`{sha[:7]}`](https://github.com/{repo}/commit/{sha}) {title}")
