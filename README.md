# Kura

Kura is the planned Elixir backend for a Flutter reader app.

Phoenix will expose the API to Flutter. Ash will define the domain resources, actions, and access policies. AshPostgres will persist application data in PostgreSQL. WooCommerce will handle purchases, and Cloudflare R2 will store reader content.

The repository contains design drafts, a bootstrap script and local database configuration. The Phoenix application has not been generated. There is no server or application test suite to run yet.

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

Each checkout needs its own ignored environment files. Generate them from DevCore's existing credentials.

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

Keep development settings in `~/.config/kura/.env` with directory permissions `0700` and file permissions `0600`. This file is shared across worktrees. The application does not load it yet. DevCore manages database passwords separately.

| Purpose | Planned development variables |
| --- | --- |
| Phoenix | `SECRET_KEY_BASE` |
| WordPress order verification | `WORDPRESS_BASE_URL`, `WORDPRESS_SITE_ID`, `WORDPRESS_ORDER_READ_TOKEN` |
| WooCommerce notifications | `WOOCOMMERCE_WEBHOOK_SECRET` |
| Private R2 development bucket | `R2_ENDPOINT`, `R2_BUCKET`, `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY` |

Use separate secrets for order reads and webhook signatures. Use read-only R2 credentials for downloads. Leave unknown provider values empty. Keep live passwords and production credentials out of this file.

## Backend bootstrap

To inspect the [bootstrap script](docs/kura-bootstrap-v0.3.0.sh) without generating files, run the help command.

```bash
bash docs/kura-bootstrap-v0.3.0.sh --help
```

KURA-01 checks reader and content protection feasibility. Only start `foundation` (KURA-02A) in parallel with separate authorization. Complete both prerequisites before `library` (KURA-02B). Reserve `integration` (KURA-03) for after library and R2 verification.

Run only the authorized phase from the repository root. Each phase generates files once. Review the output and complete the checks in the bootstrap guide before proceeding. The script does not apply migrations or deploy the application.
