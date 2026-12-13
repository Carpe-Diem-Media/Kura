"""A probe exit code alone cannot establish that a publication is damaged."""
import subprocess
import unittest
from unittest.mock import patch

from backend.priv import validate_publication as validator


class ProbeFailureTest(unittest.TestCase):
    @patch("subprocess.run")
    def test_failed_or_inconclusive_probe_is_retryable(self, run):
        for status, error in [(1, b"I/O error"), (-9, b""), (0, b"")]:
            with self.subTest(status=status):
                run.return_value = subprocess.CompletedProcess([], status, b"", error)
                with self.assertRaises(SystemExit) as failure:
                    validator.validate("mp3", "fixture.mp3")
                self.assertEqual(failure.exception.code, 75)

    @patch("subprocess.run")
    def test_confirmed_invalid_input_is_distinct(self, run):
        run.return_value = subprocess.CompletedProcess(
            [], 1, b"", b"fixture.mp3: Invalid data found when processing input\n"
        )
        with self.assertRaisesRegex(ValueError, "invalid media"):
            validator.validate("mp3", "fixture.mp3")
