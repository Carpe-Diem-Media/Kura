"""Security boundary tests for the fresh, unsuppressed Hex audit."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from tools.ci import hex_security_audit as audit

ROOT = Path(__file__).resolve().parents[1] / "backend"


def report(results=None, rules=None):
    return {
        "version": "2.1.0",
        "runs": [{
            "tool": {"driver": {
                "name": "mix hex.audit",
                "version": audit.HEX_VERSION,
                "rules": [] if rules is None else rules,
            }},
            "results": [] if results is None else results,
        }],
    }


def finding(advisory="EEF-CVE-2026-117656", suppressions=None):
    result = {
        "ruleId": advisory,
        "ruleIndex": 0,
        "message": {"text": "security finding"},
    }
    if suppressions is not None:
        result["suppressions"] = suppressions
    return result


class AuditEvidenceTests(unittest.TestCase):
    def test_clean_unsuppressed_report_passes(self):
        self.assertIn("CLEAN", audit.disposition(report(), 0))

    def test_every_advisory_or_retirement_finding_fails(self):
        evidence = report(
            results=[finding()],
            rules=[{"id": "EEF-CVE-2026-117656"}],
        )
        with self.assertRaisesRegex(audit.AuditError, "EEF-CVE-2026-117656"):
            audit.disposition(evidence, 1)

    def test_suppressed_findings_are_never_accepted(self):
        evidence = report(results=[finding(suppressions=[{"kind": "external"}])])
        with self.assertRaisesRegex(audit.AuditError, "suppression"):
            audit.disposition(evidence, 1)

    def test_status_must_match_report(self):
        for evidence, status in [
            (report(), 1),
            (report(results=[finding()]), 0),
            ({}, 0),
            ({"version": "2.1.0", "runs": []}, 0),
        ]:
            with self.subTest(status=status), self.assertRaises(audit.AuditError):
                audit.disposition(evidence, status)

    def test_runner_uses_a_fresh_home_and_locked_resolution(self):
        calls = []

        def run(command, **kwargs):
            calls.append((command, kwargs))
            if "hex.audit" in command:
                (Path(kwargs["cwd"]) / "audit.sarif").write_text(json.dumps(report()))
            return type("Result", (), {"returncode": 0})()

        with patch.object(audit.subprocess, "run", side_effect=run):
            self.assertIn("CLEAN", audit.execute(ROOT))

        self.assertEqual([call[0][1] for call in calls], ["local.hex", "deps.get", "hex.audit"])
        self.assertIn("--check-locked", calls[1][0])
        self.assertTrue(all(call[1]["cwd"] != str(ROOT) for call in calls))
        self.assertTrue(all(call[1]["env"]["HEX_HOME"] != str(Path.home() / ".hex") for call in calls))
        self.assertNotIn("HEX_IGNORE_ADVISORIES", calls[-1][1]["env"])
        self.assertEqual(calls[-1][1]["env"]["MIX_ENV"], "prod")

    def test_runner_fails_for_any_findings(self):
        calls = []

        def run(command, **kwargs):
            calls.append(command)
            if "hex.audit" in command:
                (Path(kwargs["cwd"]) / "audit.sarif").write_text(
                    json.dumps(report(results=[finding()], rules=[{"id": "EEF-CVE-2026-117656"}]))
                )
                return type("Result", (), {"returncode": 1})()
            return type("Result", (), {"returncode": 0})()

        with patch.object(audit.subprocess, "run", side_effect=run):
            with self.assertRaisesRegex(audit.AuditError, "EEF-CVE-2026-117656"):
                audit.execute(ROOT)

    def test_missing_or_malformed_report_fails(self):
        with patch.object(
            audit.subprocess,
            "run",
            return_value=type("Result", (), {"returncode": 0})(),
        ):
            with self.assertRaisesRegex(audit.AuditError, "evidence"):
                audit.execute(ROOT)

        def malformed(command, **kwargs):
            if "hex.audit" in command:
                (Path(kwargs["cwd"]) / "audit.sarif").write_text("not JSON")
            return type("Result", (), {"returncode": 0})()

        with patch.object(audit.subprocess, "run", side_effect=malformed):
            with self.assertRaises(json.JSONDecodeError):
                audit.execute(ROOT)

    def test_runner_fails_if_lock_changes_during_resolution(self):
        def run(command, **kwargs):
            if command[1] == "deps.get":
                lock = Path(kwargs["cwd"]) / "mix.lock"
                lock.write_text(lock.read_text() + "\n")
            if "hex.audit" in command:
                (Path(kwargs["cwd"]) / "audit.sarif").write_text(json.dumps(report()))
            return type("Result", (), {"returncode": 0})()

        with patch.object(audit.subprocess, "run", side_effect=run):
            with self.assertRaisesRegex(audit.AuditError, "lock changed"):
                audit.execute(ROOT)


    def test_only_complete_hex_entries_are_supported(self):
        lock = (ROOT / "mix.lock").read_text()
        deps = audit.locked_dependencies(lock)
        self.assertEqual(len(deps.splitlines()), len(lock.splitlines()) - 2)
        for invalid in ["%{\n}", lock.replace(":hex,", ":git,", 1),
                        lock.replace('], "hexpm",', '], "other",', 1),
                        lock.replace("}", "", 1)[:100]]:
            with self.assertRaises(audit.AuditError):
                audit.locked_dependencies(invalid)
