#!/usr/bin/env python3
"""APK composition report for CI.

Reads the built APK as a zip and prints a Markdown summary: total
size, SHA-256, per-category sizes (native libs, dex, bundled
rule-sets, resources, assets, other) and the largest entries.
CI appends it to the Step Summary and uploads it with the symbols
artifact, so size regressions are visible without downloading
the APK.

Usage:
    python3 tool/apk_report.py <apk> [--out report.md] [--top N]
"""

import argparse
import hashlib
import sys
import zipfile

CATEGORIES = [
    ("native libs (lib/)", lambda n: n.startswith("lib/")),
    ("dex (classes*.dex)",
     lambda n: n.startswith("classes") and n.endswith(".dex")),
    ("bundled rule-sets (assets/rulesets/)",
     lambda n: "assets/rulesets/" in n or n.startswith("assets/rulesets/")),
    ("flutter assets (assets/)", lambda n: n.startswith("assets/")),
    ("resources (res/ + resources.arsc)",
     lambda n: n.startswith("res/") or n == "resources.arsc"),
    ("manifest & meta", lambda n: True),
]


def categorize(name):
    # Flutter puts assets under assets/flutter_assets/ in the APK.
    if "flutter_assets/assets/rulesets/" in name:
        return "bundled rule-sets (assets/rulesets/)"
    for label, matches in CATEGORIES:
        if matches(name):
            return label
    return "manifest & meta"


def report(apk_path, top=25):
    digest = hashlib.sha256()
    with open(apk_path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            digest.update(chunk)
    with zipfile.ZipFile(apk_path) as zf:
        entries = [(i.filename, i.file_size, i.compress_size)
                   for i in zf.infolist() if not i.is_dir()]
    total_raw = sum(e[1] for e in entries)
    total_zip = sum(e[2] for e in entries)
    by_category = {}
    for name, raw, comp in entries:
        bucket = by_category.setdefault(categorize(name), [0, 0, 0])
        bucket[0] += 1
        bucket[1] += raw
        bucket[2] += comp

    def mib(n):
        return f"{n / (1 << 20):.2f} MiB"

    lines = [
        "## APK composition",
        "",
        f"- entries: {len(entries)}",
        f"- uncompressed: {mib(total_raw)} ({total_raw} bytes)",
        f"- compressed (in-APK): {mib(total_zip)} ({total_zip} bytes)",
        f"- SHA-256: `{digest.hexdigest()}`",
        "",
        "| category | files | uncompressed | compressed |",
        "| --- | ---: | ---: | ---: |",
    ]
    for label, _ in CATEGORIES:
        if label not in by_category:
            continue
        count, raw, comp = by_category[label]
        lines.append(f"| {label} | {count} | {mib(raw)} | {mib(comp)} |")
    lines += ["", f"### Largest {top} entries (compressed)", "",
              "| entry | uncompressed | compressed |",
              "| --- | ---: | ---: |"]
    for name, raw, comp in sorted(entries, key=lambda e: -e[2])[:top]:
        lines.append(f"| `{name}` | {mib(raw)} | {mib(comp)} |")
    return "\n".join(lines) + "\n"


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apk")
    parser.add_argument("--out", default=None,
                        help="also write the report to this file")
    parser.add_argument("--top", type=int, default=25)
    args = parser.parse_args(argv)
    try:
        text = report(args.apk, args.top)
    except (OSError, zipfile.BadZipFile) as exc:
        print(f"::error::cannot read APK {args.apk}: {exc}",
              file=sys.stderr)
        return 1
    sys.stdout.write(text)
    if args.out:
        with open(args.out, "w", encoding="utf-8") as fh:
            fh.write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
