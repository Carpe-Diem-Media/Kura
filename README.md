# Kura

Kura is the Elixir API for a Flutter publication reader. Phoenix serves HTTP, Ash owns the domain actions and policies, and AshPostgres stores data in PostgreSQL. Only the health endpoints are public. WordPress identity exchange, purchases and private file delivery are deferred.

The [standalone Flutter reader lab](app/README.md) runs without this API.

## Prerequisites

Kura requires Elixir 1.18 or later in the 1.x series. The foundation was built with Elixir and Mix 1.19.3, Erlang/OTP 28.1.1, Hex 2.6.0, Rebar3 3.28.0 and PostgreSQL 18.6. Use PostgreSQL 18 for the UUID checks. The original generators were phx_new 1.8.18 and igniter_new 0.5.35. Existing checkouts only need the build tools, a C compiler for native dependencies and DevCore. [mix.lock](backend/mix.lock) pins the dependency set.

## Project documents

- [Product specification](docs/KURA-PRODUCT-SPEC-v0.3.0.md) describes the reader experience and access rules.
- [Technical specification](docs/KURA-TECH-SPEC-v0.3.0.md) covers architecture, integration boundaries and delivery order.
- [Backend bootstrap guide](docs/KURA-BACKEND-BOOTSTRAP-v0.3.0.md) lists generator steps, migration checks and acceptance criteria for each phase.
- [Agent instructions](AGENTS.md) cover local credentials, database safety and verification.

## Local PostgreSQL

Run these commands from the repository root on a workstation with DevCore installed and its PostgreSQL services running.

### First setup on a workstation

Run `devcore-project doctor` first. If Kura has not been provisioned, review `devcore-project plan` against the table below, then run `devcore-project activate`. Activation provisions both databases and renders the local files. Run doctor again to confirm both connections.

### New worktree on a provisioned workstation

The [T3 worktree action](t3.json) runs these commands on creation when enabled. If the action is skipped, run them manually. Each checkout needs its own ignored environment files. Generate them from DevCore's existing credentials.

```bash
devcore-project render
devcore-project doctor
```

| Profile | Local endpoint | Database and role | Open a SQL session |
| --- | --- | --- | --- |
| DEV | `127.0.0.1:55432` | `kura_dev` | `devcore-project run dev -- psql` |
| TEST | `127.0.0.1:55433` | `kura_test` | `devcore-project run test -- psql` |

Run doctor before database work. DevCore sets `MIX_ENV` and the PostgreSQL connection variables through `.env.dev.local` or `.env.test.local`. Never commit or copy those files. Worktrees share both databases, so coordinate migrations and concurrent tests. Use TEST for every automated test.

## Application settings

Development reads literal unquoted `KEY=value` lines from `~/.config/kura/.env` (directory mode 0700, file mode 0600). See [.env.example](.env.example). Process variables take precedence. Only `SECRET_KEY_BASE`, `TOKEN_SIGNING_SECRET` and `WORDPRESS_SITE_ID` are read. Missing development keys use ephemeral random values. An unset site denies account changes. Never source the file or put DevCore passwords in it.

Tests use synthetic settings. Production requires injected `DATABASE_URL`, `PHX_HOST` and both secrets. No customer sign-in strategy or integration is enabled.

## Run the backend

From the root, after DevCore setup and a successful doctor check, run the following commands.

```bash
devcore-project run dev -- bash -c 'cd backend && mix deps.get --check-locked && mix compile --warnings-as-errors'
devcore-project run dev -- bash -c 'cd backend && mix ash.migrate'
devcore-project run dev -- bash -c 'cd backend && mix phx.server'
```

Open `http://127.0.0.1:4015/health/live` or `/health/ready`. Override the port with `PORT`. Readiness returns 503 if the repository cannot query PostgreSQL.

## Verify and change the schema

```bash
devcore-project run test -- bash -c 'cd backend && mix check.static'
devcore-project run test -- bash -c 'cd backend && mix check'
```

DevCore provisions both databases. [Kura CI](docs/development/ci.md) runs the full migration lifecycle on a disposable hosted database and audits the locked packages separately. For schema changes, run `mix ash.codegen change_name --dry-run` then `mix ash.codegen change_name` in the same DEV wrapper. Review migrations and snapshots together before applying them. Never reset a shared database.

## Bootstrap history

The [script](docs/kura-bootstrap-v0.3.0.sh) generates each phase once. Do not rerun foundation in this checkout. Install generator archives separately before a fresh bootstrap. Igniter handles dependency installation and accepts the reviewed installer prompts with `--yes`. Req has no dedicated installer task.

KURA-02A can proceed alongside KURA-01. Complete both before the library phase. Reserve integration for KURA-03 after library and R2 verification.

## Authentication dependency review

MG-03 ([CVE-2026-117656](https://osv.dev/vulnerability/EEF-CVE-2026-117656)) is resolved by AshAuthentication 5.0.0-rc.22 and Assent 0.4.0. The Apple callback fix shipped in Assent 0.3.2. No exception is needed. Authentication strategies remain disabled. Run `python3 tools/ci/hex_security_audit.py` from the root again before activating authentication in KURA-03.
