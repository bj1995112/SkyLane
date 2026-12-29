#!/usr/bin/env python3
"""Release signing-certificate fingerprint pin check.

The expected SHA-256 fingerprint of the release signing
certificate is pinned in tool/release-cert.sha256 (a public
value -- fingerprints are not secret; the keystore and its
passwords are). CI runs this after `apksigner verify
--print-certs` on every release-signed build and fails hard
when:

- the pin file is missing, still UNSET, or malformed
  (fail-closed: a release-signed APK must never ship before
  the pin is filled in), or
- the APK signer digest differs from the pin (wrong/swapped
  keystore secret, debug downgrade, ...), or
- the keystore fingerprint extracted in the signing step
  differs from the pin / APK digest.

Debug-signed builds (PR / trial / no secrets yet) skip the
check with a loud warning instead of failing, so day-to-day
builds keep working until signing is set up.

Usage:
    python3 tool/check_signing_pin.py \
        --signing-mode release-signed \
        --apksigner-output build/apksigner.txt \
        [--keystore-fingerprint AA:BB:...] \
        [--pin-file tool/release-cert.sha256]
"""

import argparse
import os
import re
import sys

PIN_PLACEHOLDER = "UNSET"


def normalize_fingerprint(value):
    """'AA:BB:...' / 'aabb...' -> lowercase hex, or None."""
    if not value:
        return None
    compact = re.sub(r"[:\s-]", "", value.strip()).lower()
    if re.fullmatch(r"[0-9a-f]{64}", compact):
        return compact
    return None


def read_pin(path):
    """Return (fingerprint_or_None, state) where state is one of
    'ok', 'unset', 'missing', 'malformed'."""
    if not os.path.exists(path):
        return None, "missing"
    values = []
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if line and not line.startswith("#"):
                values.append(line)
    if not values or values == [PIN_PLACEHOLDER]:
        return None, "unset"
    if len(values) != 1:
        return None, "malformed"
    pin = normalize_fingerprint(values[0])
    if pin is None:
        return None, "malformed"
    return pin, "ok"


def parse_apksigner_digest(text):
    """Signer #1 certificate SHA-256 digest from apksigner
    --print-certs output (lowercase hex), or None."""
    match = re.search(
        r"Signer #1 certificate SHA-256 digest:\s*([0-9a-fA-F]{64})",
        text)
    return match.group(1).lower() if match else None


def parse_keytool_fingerprint(text):
    """SHA256 fingerprint from `keytool -list -v` output."""
    match = re.search(r"SHA256:\s*([0-9A-Fa-f:]{95})", text)
    return normalize_fingerprint(match.group(1)) if match else None


def check(signing_mode, pin, pin_state, apk_digest,
          keystore_fingerprint=None):
    """Return (ok, messages). Pure, for unit tests."""
    if signing_mode != "release-signed":
        return True, [
            f"signing mode is {signing_mode}: certificate pin "
            "check skipped (debug-signed build, not releasable)"]
    if pin_state != "ok" or pin is None:
        return False, [
            f"release certificate pin is {pin_state} "
            "(tool/release-cert.sha256): fill in the SHA-256 "
            "fingerprint of the release keystore certificate "
            "before any release-signed build; refusing to ship "
            "an unpinned signature"]
    if apk_digest is None:
        return False, [
            "could not parse signer SHA-256 digest from "
            "apksigner output; refusing release-signed build"]
    messages = []
    if apk_digest != pin:
        return False, [
            f"APK signer certificate SHA-256 {apk_digest} does "
            f"not match pinned release certificate {pin}; "
            "wrong keystore secret or signature downgrade, "
            "refusing to ship"]
    messages.append(
        f"APK signer certificate matches pinned fingerprint {pin}")
    if keystore_fingerprint:
        normalized = normalize_fingerprint(keystore_fingerprint)
        if normalized is None:
            return False, messages + [
                "keystore fingerprint from signing step is "
                "malformed; refusing release-signed build"]
        if normalized != pin:
            return False, messages + [
                f"keystore certificate SHA-256 {normalized} "
                f"does not match pinned {pin}; the configured "
                "keystore secret is not the pinned release key"]
        messages.append("keystore certificate matches pin")
    return True, messages


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--signing-mode", required=True)
    parser.add_argument("--apksigner-output", default=None,
                        help="file with apksigner --print-certs output")
    parser.add_argument("--apk-digest", default=None,
                        help="signer SHA-256 digest directly")
    parser.add_argument("--keystore-fingerprint", default=None)
    parser.add_argument("--pin-file",
                        default="tool/release-cert.sha256")
    args = parser.parse_args(argv)

    pin, pin_state = read_pin(args.pin_file)
    apk_digest = normalize_fingerprint(args.apk_digest or "")
    if apk_digest is None and args.apksigner_output:
        try:
            with open(args.apksigner_output, encoding="utf-8",
                      errors="replace") as fh:
                apk_digest = parse_apksigner_digest(fh.read())
        except OSError as exc:
            print(f"::error::cannot read apksigner output: {exc}",
                  file=sys.stderr)
            return 1
    ok, messages = check(args.signing_mode, pin, pin_state,
                         apk_digest, args.keystore_fingerprint)
    for message in messages:
        if ok:
            print(message)
        else:
            print(f"::error::{message}", file=sys.stderr)
    if ok and pin:
        output = os.environ.get("GITHUB_OUTPUT")
        if output:
            with open(output, "a", encoding="utf-8") as fh:
                fh.write(f"cert_fingerprint={pin}\n")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
