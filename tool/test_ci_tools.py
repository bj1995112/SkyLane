#!/usr/bin/env python3
"""Unit tests for tool/version_check.py, tool/apk_report.py and
the CI workflow hard assertions (build-apk.yml / kernel-upstream.yml
must keep their fail-closed checks; workflows can only be uploaded
via the browser, so a local test is the regression guard).

Run from the tool/ directory (imports are sibling modules):
    cd tool && python3 -m unittest test_ci_tools test_singbox_upstream
"""

import os
import tempfile
import unittest
import zipfile

import apk_report
import check_signing_pin
import release_rehearsal
import version_check


class VersionCheckTest(unittest.TestCase):
    def test_parse_pubspec(self):
        self.assertEqual(
            version_check.parse_pubspec_version(
                "name: skylane\nversion: 0.2.1+7\n"),
            ("0.2.1", 7))

    def test_parse_pubspec_rejects_missing_build_number(self):
        with self.assertRaises(ValueError):
            version_check.parse_pubspec_version("version: 0.2.1\n")

    def test_parse_app_config(self):
        text = ("static const String version = '0.2.1';\n"
                "static const int buildNumber = 7;\n")
        self.assertEqual(version_check.parse_app_config(text), ("0.2.1", 7))

    def _tree(self, pubspec_version, cfg_version, cfg_build):
        root = tempfile.mkdtemp()
        with open(os.path.join(root, "pubspec.yaml"), "w") as fh:
            fh.write(f"name: skylane\nversion: {pubspec_version}\n")
        os.makedirs(os.path.join(root, "lib", "app"))
        with open(os.path.join(root, "lib", "app", "app_config.dart"),
                  "w") as fh:
            fh.write(f"static const String version = '{cfg_version}';\n"
                     f"static const int buildNumber = {cfg_build};\n")
        return root

    def test_check_ok_and_tag_ok(self):
        root = self._tree("0.2.1+7", "0.2.1", 7)
        name, code, errors = version_check.check(root, tag="v0.2.1")
        self.assertEqual((name, code, errors), ("0.2.1", 7, []))

    def test_check_prerelease_tag_ok(self):
        root = self._tree("0.2.1+7", "0.2.1", 7)
        _, _, errors = version_check.check(root, tag="v0.2.1-beta.1")
        self.assertEqual(errors, [])

    def test_check_drift_and_bad_tag(self):
        root = self._tree("0.2.1+7", "0.2.0", 6)
        _, _, errors = version_check.check(root, tag="v0.3.0")
        self.assertEqual(len(errors), 2)


class ApkReportTest(unittest.TestCase):
    def test_categorize(self):
        self.assertEqual(apk_report.categorize("lib/arm64-v8a/libbox.so"),
                         "native libs (lib/)")
        self.assertEqual(apk_report.categorize("classes2.dex"),
                         "dex (classes*.dex)")
        self.assertEqual(
            apk_report.categorize(
                "assets/flutter_assets/assets/rulesets/geosite-cn.srs"),
            "bundled rule-sets (assets/rulesets/)")
        self.assertEqual(apk_report.categorize("AndroidManifest.xml"),
                         "manifest & meta")

    def test_report_on_synthetic_apk(self):
        with tempfile.NamedTemporaryFile(suffix=".apk",
                                         delete=False) as fh:
            path = fh.name
        with zipfile.ZipFile(path, "w") as zf:
            zf.writestr("lib/arm64-v8a/libflutter.so", b"x" * 4096)
            zf.writestr("classes.dex", b"y" * 1024)
            zf.writestr("AndroidManifest.xml", b"z" * 16)
        text = apk_report.report(path, top=2)
        self.assertIn("entries: 3", text)
        self.assertIn("SHA-256:", text)
        self.assertIn("lib/arm64-v8a/libflutter.so", text)
        os.unlink(path)


class WorkflowAssertionsTest(unittest.TestCase):
    def _read(self, name):
        root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        with open(os.path.join(root, ".github", "workflows", name)) as fh:
            return fh.read()

    def test_build_apk_hard_assertions_present(self):
        text = self._read("build-apk.yml")
        for needle in (
            # lockfiles are hard gates, not warnings
            "pubspec.lock 不在仓库中，拒绝浮动解析依赖",
            "tool/rulesets.lock.json 不存在",
            "flutter pub get --enforce-lockfile",
            # APK verification assertions
            "application-debuggable",
            "sdkVersion:'24'",
            "CN=Android Debug",
            "allowBackup",
            "QUERY_ALL_PACKAGES",
            "ACCESS_BACKGROUND_LOCATION",
            "assets/flutter_assets/assets/rulesets/",
            # certificate fingerprint pin hard assertion
            "tool/check_signing_pin.py",
            "CERT_FINGERPRINT",
            "缺少已钉死的签名证书指纹",
            # release assertions the in-app updater relies on
            "versionCode ${VERSION_CODE}",
            ".sha256",
            "release-signed",
        ):
            self.assertIn(needle, text)
        # No soft-warning fallbacks for the two lockfiles.
        self.assertNotIn("::warning::pubspec.lock", text)
        self.assertNotIn("::warning::tool/rulesets.lock.json", text)

    def test_kernel_upstream_assertions_present(self):
        text = self._read("kernel-upstream.yml")
        self.assertIn('action in ("none", "minor", "major")', text)
        self.assertIn("bump 改动文件异常", text)


class SigningPinTest(unittest.TestCase):
    PIN = "ab" * 32

    def test_normalize_and_parse(self):
        colon = ":".join(["AB"] * 32)
        self.assertEqual(
            check_signing_pin.normalize_fingerprint(colon), self.PIN)
        self.assertIsNone(
            check_signing_pin.normalize_fingerprint("xyz"))
        self.assertEqual(
            check_signing_pin.parse_apksigner_digest(
                "Signer #1 certificate SHA-256 digest: "
                + self.PIN.upper()),
            self.PIN)
        self.assertEqual(
            check_signing_pin.parse_keytool_fingerprint(
                "SHA256: " + colon),
            self.PIN)

    def test_read_pin_states(self):
        with tempfile.TemporaryDirectory() as root:
            path = os.path.join(root, "pin")
            self.assertEqual(check_signing_pin.read_pin(path),
                             (None, "missing"))
            with open(path, "w") as fh:
                fh.write("# comment\nUNSET\n")
            self.assertEqual(check_signing_pin.read_pin(path),
                             (None, "unset"))
            with open(path, "w") as fh:
                fh.write("not-a-fingerprint\n")
            self.assertEqual(check_signing_pin.read_pin(path),
                             (None, "malformed"))
            with open(path, "w") as fh:
                fh.write(":".join(["AB"] * 32) + "\n")
            self.assertEqual(check_signing_pin.read_pin(path),
                             (self.PIN, "ok"))

    def test_check_fail_closed(self):
        # debug-signed skips, release-signed never does
        ok, _ = check_signing_pin.check(
            "debug-signed", None, "unset", None)
        self.assertTrue(ok)
        for pin, state, digest, ks in (
            (None, "unset", self.PIN, None),
            (None, "missing", self.PIN, None),
            (self.PIN, "ok", None, None),
            (self.PIN, "ok", "cd" * 32, None),
            (self.PIN, "ok", self.PIN, "cd" * 32),
        ):
            ok, _ = check_signing_pin.check(
                "release-signed", pin, state, digest, ks)
            self.assertFalse(ok, (pin, state, digest, ks))
        ok, _ = check_signing_pin.check(
            "release-signed", self.PIN, "ok", self.PIN, self.PIN)
        self.assertTrue(ok)


class ReleaseRehearsalTest(unittest.TestCase):
    def test_repo_rehearsal_reports_pin_blocker(self):
        root = os.path.dirname(
            os.path.dirname(os.path.abspath(__file__)))
        ready, lines = release_rehearsal.rehearse(root)
        text = "\n".join(lines)
        self.assertIn("version", text)
        self.assertIn("Secrets", text)
        pin, state = check_signing_pin.read_pin(
            os.path.join(root, "tool", "release-cert.sha256"))
        if state != "ok":
            self.assertFalse(ready)
            self.assertIn("[BLOCKED] release certificate pin", text)


if __name__ == "__main__":
    unittest.main()
