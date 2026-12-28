#!/usr/bin/env python3
"""Unit tests for tool/singbox_upstream.py (python3 -m unittest)."""

import unittest

from singbox_upstream import Version, classify


def rel(tag, draft=False):
    return {"tag_name": tag, "draft": draft, "prerelease": "-" in tag}


class VersionTest(unittest.TestCase):
    def test_ordering(self):
        ordered = [
            "v1.15.0-alpha.1", "v1.15.0-beta.6", "v1.15.0-beta.10",
            "v1.15.0-rc.1", "v1.15.0", "v1.15.1", "v1.16.0-beta.1",
        ]
        versions = [Version(t) for t in ordered]
        self.assertEqual(versions, sorted(versions, key=Version.sort_key))

    def test_unparsable(self):
        with self.assertRaises(ValueError):
            Version("nightly")


class ClassifyTest(unittest.TestCase):
    def test_beta_pin_follows_same_line_beta(self):
        result = classify("v1.15.0-beta.6", [rel("v1.15.0-beta.7")])
        self.assertEqual(result["action"], "minor")
        self.assertEqual(result["target"], "v1.15.0-beta.7")

    def test_beta_pin_follows_same_line_stable_and_patch(self):
        result = classify(
            "v1.15.0-beta.6", [rel("v1.15.0"), rel("v1.15.2"), rel("v1.15.1")]
        )
        self.assertEqual((result["action"], result["target"]), ("minor", "v1.15.2"))

    def test_new_line_is_major_notify_only(self):
        result = classify("v1.15.0-beta.6", [rel("v1.16.0-beta.1")])
        self.assertEqual((result["action"], result["target"]),
                         ("major", "v1.16.0-beta.1"))

    def test_same_line_wins_over_new_line(self):
        # Bump the small one now; the new line is reported next round.
        result = classify(
            "v1.15.0-beta.6", [rel("v1.15.0"), rel("v1.16.0-beta.1")]
        )
        self.assertEqual((result["action"], result["target"]), ("minor", "v1.15.0"))

    def test_stable_pin_ignores_same_line_prerelease(self):
        result = classify("v1.15.0", [rel("v1.15.1-beta.1")])
        self.assertEqual(result["action"], "none")

    def test_stable_pin_follows_patch(self):
        result = classify("v1.15.0", [rel("v1.15.1")])
        self.assertEqual((result["action"], result["target"]), ("minor", "v1.15.1"))

    def test_nothing_newer(self):
        result = classify("v1.15.0-beta.6", [rel("v1.15.0-beta.6"),
                                              rel("v1.14.11")])
        self.assertEqual(result["action"], "none")

    def test_drafts_and_garbage_ignored(self):
        result = classify(
            "v1.15.0-beta.6",
            [rel("v1.15.9", draft=True), {"tag_name": "weird", "draft": False}],
        )
        self.assertEqual(result["action"], "none")


if __name__ == "__main__":
    unittest.main()
