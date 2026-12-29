#!/usr/bin/env python3
"""Version single-source check.

pubspec.yaml `version: X.Y.Z+N` is the only version fact source:
APK versionName/versionCode, the release tag (vX.Y.Z) and the
in-app update comparison all derive from it. The Dart side still
hard-codes AppConfig.version/buildNumber, so CI runs this script
to fail the build when the two drift apart, and (on tag pushes)
when the tag does not match pubspec.

Usage:
    python3 tool/version_check.py [--tag vX.Y.Z] [--root DIR]

Prints version_name / version_code and, when GITHUB_OUTPUT is set,
appends them there for later workflow steps.
"""

import argparse
import os
import re
import sys


def parse_pubspec_version(text):
    match = re.search(r"^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)\s*$",
                      text, re.MULTILINE)
    if not match:
        raise ValueError("pubspec.yaml: no 'version: X.Y.Z+N' line found")
    return match.group(1), int(match.group(2))


def parse_app_config(text):
    version = re.search(r"static const String version = '([^']+)'", text)
    build = re.search(r"static const int buildNumber = ([0-9]+)", text)
    if not version or not build:
        raise ValueError(
            "lib/app/app_config.dart: AppConfig.version/buildNumber "
            "not found (renamed? update tool/version_check.py)")
    return version.group(1), int(build.group(1))


def check(root, tag=None):
    with open(os.path.join(root, "pubspec.yaml"), encoding="utf-8") as fh:
        name, code = parse_pubspec_version(fh.read())
    config_path = os.path.join(root, "lib", "app", "app_config.dart")
    with open(config_path, encoding="utf-8") as fh:
        cfg_name, cfg_code = parse_app_config(fh.read())
    errors = []
    if (name, code) != (cfg_name, cfg_code):
        errors.append(
            f"version drift: pubspec.yaml is {name}+{code} but "
            f"AppConfig is {cfg_name}+{cfg_code}; pubspec.yaml is the "
            "single source, sync lib/app/app_config.dart to it")
    if tag:
        expected = f"v{name}"
        # Pre-release tags (vX.Y.Z-beta.1) must still start with the
        # pubspec version; they publish as GitHub prereleases and the
        # in-app updater (releases/latest) will not offer them.
        if tag != expected and not tag.startswith(expected + "-"):
            errors.append(
                f"tag {tag} does not match pubspec version {name} "
                f"(expected {expected} or {expected}-<suffix>); "
                "bump pubspec.yaml first, then tag")
    return name, code, errors


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tag", default=None,
                        help="release tag to validate, e.g. v0.1.0")
    parser.add_argument("--root", default=".",
                        help="repository root (default: cwd)")
    args = parser.parse_args(argv)
    try:
        name, code, errors = check(args.root, args.tag)
    except (OSError, ValueError) as exc:
        print(f"::error::{exc}", file=sys.stderr)
        return 1
    if errors:
        for error in errors:
            print(f"::error::{error}", file=sys.stderr)
        return 1
    print(f"version_name={name}")
    print(f"version_code={code}")
    output = os.environ.get("GITHUB_OUTPUT")
    if output:
        with open(output, "a", encoding="utf-8") as fh:
            fh.write(f"version_name={name}\nversion_code={code}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
