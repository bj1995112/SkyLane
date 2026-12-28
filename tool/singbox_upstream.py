#!/usr/bin/env python3
"""Classify sing-box upstream releases for SkyLane's kernel policy.

Policy (agreed 2026-12-29):
  * Same release line (same major.minor, e.g. 1.15.x / 1.15.0-beta.N):
    a newer patch / prerelease / stable is a *minor* update and may be
    bumped automatically, but only after a trial build succeeds.
  * A newer release line (e.g. 1.16.x): *major* -- notify only, a human
    adapts the libbox API surface first (1.15 rewrote the bindings).
  * Prereleases are only followed while the pinned version is itself a
    prerelease of that line; a stable pin only follows stable releases,
    so a beta of the next line never sneaks in as an auto-bump (it is
    reported as major instead).

Input: current version string + a GitHub releases JSON array (as returned
by `gh api repos/SagerNet/sing-box/releases`). Output: JSON object with
action in {none, minor, major}, target tag (or null) and a reason.
Used by .github/workflows/kernel-upstream.yml; unit tests in
tool/test_singbox_upstream.py.
"""

import argparse
import functools
import json
import re
import sys

_VERSION_RE = re.compile(
    r"^v?(\d+)\.(\d+)\.(\d+)(?:-([a-zA-Z]+)(?:\.(\d+))?)?$"
)

# Prerelease ordering within one x.y.z; stable outranks every prerelease.
_PRE_RANK = {"alpha": 0, "beta": 1, "rc": 2}


@functools.total_ordering
class Version:
    def __init__(self, tag):
        match = _VERSION_RE.match(tag.strip())
        if not match:
            raise ValueError(f"unparsable version: {tag!r}")
        self.tag = tag if tag.startswith("v") else f"v{tag}"
        self.major, self.minor, self.patch = (int(match.group(i)) for i in (1, 2, 3))
        self.pre_label = match.group(4).lower() if match.group(4) else None
        self.pre_num = int(match.group(5)) if match.group(5) else 0

    @property
    def is_prerelease(self):
        return self.pre_label is not None

    @property
    def line(self):
        return (self.major, self.minor)

    def sort_key(self):
        if self.pre_label is None:
            pre = (len(_PRE_RANK), 0)
        else:
            pre = (_PRE_RANK.get(self.pre_label, -1), self.pre_num)
        return (self.major, self.minor, self.patch, pre)

    def __lt__(self, other):
        return self.sort_key() < other.sort_key()

    def __eq__(self, other):
        return isinstance(other, Version) and self.sort_key() == other.sort_key()

    def __repr__(self):
        return f"Version({self.tag})"


def classify(current_tag, releases):
    """Return {action, target, reason} for the pinned version."""
    current = Version(current_tag)
    candidates = []
    for release in releases:
        if release.get("draft"):
            continue
        tag = release.get("tag_name") or ""
        try:
            version = Version(tag)
        except ValueError:
            continue
        if version <= current:
            continue
        candidates.append(version)
    if not candidates:
        return {"action": "none", "target": None,
                "reason": f"no release newer than {current.tag}"}

    same_line = [v for v in candidates if v.line == current.line]
    # A stable pin must not auto-follow prereleases of its own line.
    if not current.is_prerelease:
        same_line = [v for v in same_line if not v.is_prerelease]
    newer_line = [v for v in candidates if v.line > current.line]

    if same_line:
        target = max(same_line, key=Version.sort_key)
        return {
            "action": "minor",
            "target": target.tag,
            "reason": (
                f"{target.tag} is a same-line ({current.major}.{current.minor}.x) "
                f"update over {current.tag}; trial-build then auto-bump"
            ),
        }
    if newer_line:
        target = max(newer_line, key=Version.sort_key)
        return {
            "action": "major",
            "target": target.tag,
            "reason": (
                f"{target.tag} starts a new release line; libbox API may "
                "have changed, manual adaptation required"
            ),
        }
    return {"action": "none", "target": None,
            "reason": "only prereleases newer than the stable pin"}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--current", required=True, help="pinned SING_BOX_VERSION")
    parser.add_argument(
        "--releases-file",
        help="GitHub releases JSON file (default: read stdin)",
    )
    args = parser.parse_args(argv)
    if args.releases_file:
        with open(args.releases_file, encoding="utf-8") as handle:
            releases = json.load(handle)
    else:
        releases = json.load(sys.stdin)
    print(json.dumps(classify(args.current, releases), ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
