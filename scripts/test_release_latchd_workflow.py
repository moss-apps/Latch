"""Release workflow regression tests; no tags, pushes, or network access."""

import ast
from pathlib import Path
import re
import unittest

WORKFLOW = Path(__file__).resolve().parents[1] / ".github" / "workflows" / "release-latchd.yml"


def glob_match(pattern, value):
    """Match GitHub Actions tag filter globs used by this workflow."""
    regex = "".join(
        ".*" if char == "*" else "." if char == "?" else re.escape(char)
        for char in pattern
    )
    return re.fullmatch(regex, value) is not None


class ReleaseLatchdWorkflowTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.workflow = WORKFLOW.read_text()

    def trigger_patterns(self):
        match = re.search(r"^\s{4}tags:\s*(\[[^\]]*\])\s*$", self.workflow, re.M)
        self.assertIsNotNone(match, "workflow push tag filter is missing")
        return ast.literal_eval(match.group(1))

    def prerelease_needle(self):
        match = re.search(
            r"^\s*prerelease:\s*\$\{\{\s*contains\(github\.ref_name,\s*'([^']*)'\)\s*\}\}\s*$",
            self.workflow,
            re.M,
        )
        self.assertIsNotNone(match, "workflow prerelease expression is missing")
        return match.group(1)

    def test_trigger_covers_current_and_1x_release_tags(self):
        patterns = self.trigger_patterns()
        for tag in ("0.20.0-beta.1", "1.0.0-rc.1", "1.0.0"):
            with self.subTest(tag=tag):
                self.assertTrue(
                    any(glob_match(pattern, tag) for pattern in patterns),
                    f"{tag!r} should trigger the desktop release workflow",
                )

    def test_trigger_ignores_non_release_tags(self):
        patterns = self.trigger_patterns()
        for tag in ("v1.0.0", "Latch-0.16.0-beta.1", "latchd-v1.0.0", "release-1.0.0"):
            with self.subTest(tag=tag):
                self.assertFalse(
                    any(glob_match(pattern, tag) for pattern in patterns),
                    f"{tag!r} should not trigger the desktop release workflow",
                )

    def test_prerelease_classification(self):
        needle = self.prerelease_needle()
        for tag in ("0.20.0-beta.1", "1.0.0-rc.1", "1.2.3-alpha.1"):
            with self.subTest(tag=tag):
                self.assertTrue(needle in tag, f"{tag!r} should be a prerelease")
        for tag in ("1.0.0", "0.20.0"):
            with self.subTest(tag=tag):
                self.assertFalse(needle in tag, f"{tag!r} should not be a prerelease")

    def test_rc_is_prerelease_and_stable_is_not(self):
        needle = self.prerelease_needle()
        self.assertTrue(needle in "1.0.0-rc.1")
        self.assertFalse(needle in "1.0.0")


if __name__ == "__main__":
    unittest.main()
