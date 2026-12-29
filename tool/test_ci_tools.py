#!/usr/bin/env python3
"""Unit tests for tool/version_check.py and tool/apk_report.py.

Run from the tool/ directory (imports are sibling modules):
    cd tool && python3 -m unittest test_ci_tools test_singbox_upstream
"""

import os
import tempfile
import unittest
import zipfile

import apk_report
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


if __name__ == "__main__":
    unittest.main()
