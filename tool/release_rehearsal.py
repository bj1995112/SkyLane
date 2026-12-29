#!/usr/bin/env python3
"""Local release rehearsal (dry run, no network, no secrets).

Walks the tag-release checklist that can be verified locally
and reports the blockers that cannot: version single-source,
proposed tag, certificate pin state, and the workflow's
fail-closed assertions. It never reads the keystore, never
touches GitHub, and cannot verify the signing Secrets --
those live only in the repository settings and are checked
by CI itself (tag builds hard-fail when they are missing).

Usage:
    python3 tool/release_rehearsal.py [--tag vX.Y.Z] [--root DIR]

Exit code 0 only when every local check passes AND the
certificate pin is filled in; otherwise the blockers are
listed and the exit code is 1.
"""

import argparse
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check_signing_pin  # noqa: E402
import version_check  # noqa: E402

WORKFLOW_NEEDLES = (
    # tag release requires all four signing secrets
    "tag 发布必须配置 ANDROID_KEYSTORE_BASE64",
    # certificate fingerprint pin hard assertion
    "tool/check_signing_pin.py",
    # release job re-asserts signing mode + tag + checksum
    "tag 发布签名模式为",
    "versionCode ${VERSION_CODE}",
)


def rehearse(root, tag=None):
    """Return (ready, lines). Pure apart from file reads."""
    lines = []
    blockers = []

    try:
        name, code, errors = version_check.check(root, tag=tag)
    except (OSError, ValueError) as exc:
        return False, [f"[BLOCKED] version check: {exc}"]
    proposed = tag or f"v{name}"
    if errors:
        blockers.extend(errors)
        lines.extend(f"[BLOCKED] {e}" for e in errors)
    else:
        lines.append(
            f"[ok] version {name}+{code} single-source in sync; "
            f"tag {proposed} matches pubspec")

    pin, state = check_signing_pin.read_pin(
        os.path.join(root, "tool", "release-cert.sha256"))
    if state == "ok":
        lines.append(f"[ok] release certificate pinned: {pin}")
    else:
        blockers.append(f"certificate pin {state}")
        lines.append(
            f"[BLOCKED] release certificate pin is {state} "
            "(tool/release-cert.sha256); fill in the keystore "
            "certificate SHA-256 fingerprint first -- CI "
            "hard-fails release-signed builds until then")

    workflow = os.path.join(
        root, ".github", "workflows", "build-apk.yml")
    try:
        with open(workflow, encoding="utf-8") as fh:
            text = fh.read()
    except OSError as exc:
        blockers.append("workflow unreadable")
        lines.append(f"[BLOCKED] cannot read workflow: {exc}")
        text = ""
    missing = [n for n in WORKFLOW_NEEDLES if n not in text]
    if missing:
        blockers.append("workflow assertions missing")
        lines.append(
            "[BLOCKED] workflow missing fail-closed assertions: "
            + "; ".join(missing))
    elif text:
        lines.append(
            "[ok] workflow fail-closed assertions present "
            "(secrets required on tag, cert pin, release "
            "re-checks)")

    lines.append(
        "[manual] GitHub signing Secrets "
        "(ANDROID_KEYSTORE_BASE64 / _PASSWORD / ANDROID_KEY_ALIAS "
        "/ ANDROID_KEY_PASSWORD) cannot be verified locally; "
        "set them in repo Settings, then run workflow_dispatch "
        "once and confirm the artifact name contains "
        "release-signed before tagging")
    lines.append(
        f"[manual] release sequence: push main green -> "
        f"git tag {proposed} -> push tag -> CI publishes "
        f"SkyLane-{proposed}-arm64-release.apk + .sha256; "
        "then edit the Release notes' Chinese summary")
    return not blockers, lines


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tag", default=None)
    parser.add_argument("--root", default=".")
    args = parser.parse_args(argv)
    ready, lines = rehearse(args.root, tag=args.tag)
    for line in lines:
        print(line)
    print("READY" if ready else
          "NOT READY: resolve the [BLOCKED] items above "
          "(manual items still apply)")
    return 0 if ready else 1


if __name__ == "__main__":
    sys.exit(main())
