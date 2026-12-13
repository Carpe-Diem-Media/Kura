"""Exercise the actual cache scripts and the final workflow shell condition."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

import yaml

ROOT = Path(__file__).resolve().parents[1]
CI = ROOT / "tools/ci"


class CacheTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        workspace = Path(temp.name)
        self.backend = workspace / "backend"
        (workspace / "tools").symlink_to(ROOT / "tools")
        self.backend.mkdir()
        (self.backend / "mix.exs").touch()
        self.source = self.backend / "deps/pkg/source"
        self.source.parent.mkdir(parents=True)
        self.source.write_text("locked")
        self.source.chmod(0o664)
        self.link = self.source.with_name("link")
        self.link.symlink_to("source")
        self.build = self.backend / "_build/test/lib"
        (self.build / "pkg").mkdir(parents=True)
        (self.build / "pkg/example.beam").touch()
        self.manifest = self.backend / "_build/ci-dependency-cache.json"
        subprocess.run(["python3", CI / "cache_manifest.py", "write"], cwd=self.backend, check=True)
        self.assertEqual(self.source.stat().st_mode & 0o777, 0o644)
        mix = workspace / "mix"
        mix.write_text("""#!/bin/bash
state=clean
if [[ -e _build/test/lib/pkg ]]; then state=cached; fi
echo "$state $*" >> calls
if [[ $1 == deps.loadpaths && ($FAIL == always || $FAIL == "$state") ]]; then exit 1; fi
""")
        mix.chmod(0o755)
        self.env = dict(os.environ, PATH=f"{workspace}:{os.environ['PATH']}",
                        GITHUB_WORKSPACE=str(workspace), GITHUB_STEP_SUMMARY=os.devnull)

    def prepare(self, hit="true", outcome="success", fail="", expected=0):
        result = subprocess.run(["bash", CI / "prepare_cached_dependencies.sh"], cwd=self.backend,
                                env=dict(self.env, CACHE_HIT=hit, CACHE_RESTORE_OUTCOME=outcome,
                                         FAIL=fail), capture_output=True, text=True)
        self.assertEqual(result.returncode, expected, result.stderr)
        return (self.backend / "calls").read_text().splitlines()

    cached = ["cached deps.get --check-locked", "cached deps.loadpaths"]
    clean = ["clean deps.get --check-locked", "clean deps.loadpaths"]

    def test_exact_hit(self):
        self.assertEqual(self.prepare(), self.cached)

    def test_partial_key(self):
        self.assertEqual(self.prepare(hit="false"), self.clean)

    def test_missing(self):
        self.manifest.unlink()
        self.assertEqual(self.prepare(hit=""), self.clean)

    def test_failed_restore(self):
        self.assertEqual(self.prepare(outcome="failure"), self.clean)

    def test_content(self):
        self.source.write_text("damaged")
        self.assertEqual(self.prepare(), self.clean)

    def test_missing_file(self):
        self.source.unlink()
        self.assertEqual(self.prepare(), self.clean)

    def test_unexpected_file(self):
        self.source.with_name("extra").touch()
        self.assertEqual(self.prepare(), self.clean)

    def test_bad_manifest(self):
        self.manifest.write_text("{")
        self.assertEqual(self.prepare(), self.clean)

    def test_modes(self):
        self.source.chmod(0o755)
        self.assertEqual(self.prepare(), self.clean)

    def test_link(self):
        self.link.unlink()
        self.link.symlink_to("other")
        self.assertEqual(self.prepare(), self.clean)

    def test_symlink_root_never_touches_target(self):
        outside = self.backend.parent / "outside"
        (self.backend / "deps").rename(outside)
        (self.backend / "deps").symlink_to(outside)
        self.assertEqual(self.prepare(), self.clean)
        self.assertEqual((outside / "pkg/source").read_text(), "locked")

    def test_application_excluded(self):
        (self.build / "kura").mkdir()
        self.assertEqual(self.prepare(), self.clean)

    def test_retry(self):
        self.assertEqual(self.prepare(fail="cached"), self.cached + self.clean)

    def test_retry_failure(self):
        self.assertEqual(self.prepare(fail="always", expected=1), self.cached + self.clean)

    def test_cold_failure_is_final(self):
        self.assertEqual(self.prepare(hit="", fail="always", expected=1), self.clean)


def workflow(name):
    return yaml.load((ROOT / ".github/workflows" / name).read_text(), Loader=yaml.BaseLoader)


class WorkflowTests(unittest.TestCase):
    def test_gate(self):
        jobs = workflow("kura-integrity.yml")["jobs"]
        gate = jobs["integrity"]
        self.assertEqual(gate["needs"], ["backend", "security", "flutter"])
        self.assertEqual(gate["if"], "always()")
        self.assertEqual(gate["name"], "Kura Integrity")
        sha = "a" * 40
        env = dict(GITHUB_STEP_SUMMARY=os.devnull, GITHUB_SHA=sha, BACKEND_SHA=sha,
                   FLUTTER_SHA=sha, FLUTTER="success", SECURITY_SHA=sha, BACKEND="success", SECURITY="success")
        self.assertEqual(gate["steps"][-1]["if"], "cancelled()")
        self.assertEqual(gate["steps"][-1]["run"], "exit 1")
        for field in ["BACKEND", "SECURITY", "FLUTTER"]:
            for status in ["success", "failure", "cancelled", "skipped", ""]:
                for proof in [sha, "", "b" * 40]:
                    result = subprocess.run(["bash", "-ec", gate["steps"][0]["run"]],
                                            env={**env, field: status, field + "_SHA": proof})
                    self.assertEqual(result.returncode == 0, status == "success" and proof == sha)

    def test_trust_and_events(self):
        integrity = workflow("kura-integrity.yml")
        self.assertEqual(set(integrity["on"]), {"pull_request", "workflow_call"})
        self.assertIn("pull_request.number", integrity["concurrency"]["group"])
        self.assertEqual(integrity["concurrency"]["cancel-in-progress"], "true")
        warm = workflow("backend-cache.yml")
        self.assertEqual(warm["on"]["push"]["branches"], ["main"])
        self.assertEqual(set(warm["on"]), {"push", "workflow_dispatch"})
        self.assertEqual(warm["jobs"]["warm"]["if"], "github.ref == 'refs/heads/main'")
        writers = [p.name for p in (ROOT / ".github").rglob("*.yml")
                   if "actions/cache/save@" in p.read_text()]
        self.assertEqual(writers, ["backend-cache.yml"])
        self.assertEqual(set(workflow("nightly-hardening.yml")["on"]), {"schedule"})

    def test_refuse_wrong_profile_or_job(self):
        with tempfile.TemporaryDirectory() as directory:
            sql = Path(directory) / "psql"
            sql.write_text("#!/bin/sh\necho wrong-marker\n")
            sql.chmod(0o755)
            env = dict(PATH=directory + ":/usr/bin", GITHUB_ACTIONS="true",
                       RUNNER_ENVIRONMENT="github-hosted", MIX_ENV="test", PGHOST="127.0.0.1",
                       PGPORT="55433", PGDATABASE="kura_test", PGUSER="kura_test", KURA_JOB="a"*48)
            for change in [{}, {"PGPORT": "55432"}, {"PGUSER": "postgres"}, {"DATABASE_URL": "set"}]:
                result = subprocess.run(["bash", CI / "database.sh", "empty"],
                                        env={**env, **change}, capture_output=True)
                self.assertNotEqual(result.returncode, 0)
