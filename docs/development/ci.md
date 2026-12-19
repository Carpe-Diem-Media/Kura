# Kura CI

Every pull request runs backend verification, a fresh Hex audit and Flutter checks in parallel on GitHub-hosted Ubuntu 24.04. GitHub tests the merge revision. Compare the head, checkout and tree in the summary. A new run cancels older runs for that PR. Feature pushes have no separate test run.

The **Kura Integrity** job always evaluates all three results. Each job must succeed and report the tested SHA. After confirming the actual GitHub check name and observing a successful run, require that check on main, require an up-to-date branch and retain independent Master Gate review. Recheck the merge revision after base changes. CI grants no merge authority.

Flutter CI checks out Flutter 3.50.3 at `493b58a7f990b9f69491a0116208c713946ece77` and verifies the lockfile, formatting, analysis and tests. Run [Android builds](../../app/README.md) locally. Device evidence is separate.

## Local checks

Use the versions in [the tool file](../../.tool-versions), Hex 2.6.0, PostgreSQL 18.6 and the [DevCore setup](../../README.md#local-postgresql). From the root run the following commands. The CI tests need Python 3 and PyYAML (Ubuntu package `python3-yaml`).

```bash
devcore-project doctor
devcore-project run test -- bash -c 'cd backend && mix check.static'
devcore-project run test -- bash -c 'cd backend && mix check'
/usr/bin/python3 -B -m unittest discover -s tests
python3 tools/ci/hex_security_audit.py
```

`check.static` resolves the lock, rejects unused entries, compiles with warnings as errors, checks formatting and checks Ash code generation. Use it for quick feedback. `check` includes those checks, applies migrations to the existing TEST database and runs all ExUnit tests. Neither command creates a database. Stop if doctor fails.

## Disposable migrations and nightly verification

Every PR runs `MIX_ENV=test mix check.deep` on an empty job database. The hosted job starts PostgreSQL 18.6 on loopback port 55433 with random credentials. Only provisioning uses the administrator. The application connects as database owner `kura_test` with no superuser, database creation, role creation, replication or RLS bypass privileges. The guard checks the endpoint, version, role, ownership and a random database marker. A missing marker or unexpected profile stops execution. Never set these markers locally.

The deep check runs static checks, migrates, verifies users, tokens, citext and Oban 14, rolls back all migrations, checks for remaining migration records and tables, reapplies and compares schema dumps before ExUnit. The historical rollback retains citext. Only random pg_dump restrict keys are filtered. The job removes the container. A scheduled run targets 02:00 Africa/Johannesburg on main and reuses the workflow with cache restore disabled. GitHub can delay scheduled starts.

## Cache and audit

Only the main cache workflow saves dependencies, on input changes or manual dispatch on main. PRs targeting main can restore an exact match. [GitHub cache scopes](https://docs.github.com/en/actions/reference/workflows-and-actions/dependency-caching) restrict PR writes to the merge ref. Review changes to main workflows and cache inputs. A manifest detects damage and cannot authenticate a writer.

The key combines schema version, OS, architecture, image name and revision, Mix environment and a hash of the tool file, Mix project and lock, config, setup action (including Hex pin), writer workflow, preparation script and manifest code. Unknown images build cold. Only dependency sources, test dependency libraries and the manifest are saved. The writer removes Kura's build directory. It normalizes file modes without following links, then records hashes, modes and link targets. Mix checks dependency load paths before compiling the candidate.

Misses, partial restores and rejected inventories rebuild cleanly. Only failed preparation on a verified hit gets one clean retry. Inspect the job summary and first failing command. For an immutable bad entry, review a bump to the key prefix in the setup action and warm main again. Keep secrets and local environment files outside the cache.

The audit uses fresh Mix and Hex homes, resolves every locked Hex package and records Hex 2.6.0 SARIF in the security log. Unsupported locks, resolution errors, malformed reports, retirements, advisories and suppressions fail the job. Fix the dependency graph or registry access and rerun.

## Timing

On the next normal PR targeting main, record the restore key, manifest result, dependency preparation time, wall time and summed job durations. Compare with [the first cold run](https://github.com/Carpe-Diem-Media/Kura/actions/runs/49081190770) only if the inputs match. [The main warmer](https://github.com/Carpe-Diem-Media/Kura/actions/runs/49082124080) saved the first cache. A save alone does not prove reuse.

Use Actions run and job timestamps for creation to first job, setup, tool installation, restore, provisioning, security, gate and total wall time. Sum job durations for runner time. The queue estimate includes dispatch overhead. See the summary for cache validation, locked fetch and dependency compilation, and the backend log for candidate compilation, migrations and ExUnit. Compare several runs with matching images, tools, lock and checks. Keep cold, verified-hit and recovery samples separate. Consider native ExUnit partitions only if tests dominate elapsed time.

Cache inventory, recovery, isolated PostgreSQL and fresh audit patterns come from [NewYou c63b5ff](https://github.com/Carpe-Diem-Media/NewYou/tree/c63b5ff6ae8def508ae759bf0bb08a9aa1147c58), including its cache and audit regression tests. Kura uses one full test job.

## Main branch and iOS verification

The active GitHub ruleset **Kura Integrity on main** requires a pull request, resolved review conversations, an up-to-date branch and the exact `Kura Integrity` check from GitHub Actions. Check the effective policy with `gh api repos/Carpe-Diem-Media/Kura/rules/branches/main` and confirm the required gate with `gh pr checks NUMBER --required`. Master Gate review and owner merge approval remain separate.

App changes also run an unsigned iOS profile build on a GitHub-hosted macOS runner. The workflow records the Xcode version and compiles the integrated entry using the pinned Flutter revision without credentials or distribution. Check the result alongside Kura Integrity. A successful compile leaves signing, physical-device and store acceptance outstanding.
