# Working on Kura

Keep the Elixir backend in `backend/`. Keep both Flutter entries in `app/`. The fixture library starts at `lib/main.dart`. The standalone KURA-01 reader lab at `lib/lab.dart` must work without the backend. Use synthetic fixtures and keep licensed files and device data outside Git.

- Use Phoenix for HTTP endpoints and Ash for domain actions and authorization.
- Verify purchases with WooCommerce before granting access to paid content. Never trust a purchase claim from the Flutter client alone.
- Check reader access before serving private files from Cloudflare R2. Keep provider credentials on the server and out of Git.
- Keep setup and test commands current in the README. Use the DevCore wrappers from the repository root.
- Only construct VerifiedEvent after server-side verification. Never accept an actor or account status from request parameters.

## Before changing the backend

Read the [product](docs/KURA-PRODUCT-SPEC-v0.3.0.md) and [technical](docs/KURA-TECH-SPEC-v0.3.0.md) specifications for the assigned slice. The [bootstrap guide](docs/KURA-BACKEND-BOOTSTRAP-v0.3.0.md) describes the proposed implementation. These drafts do not authorize scaffolding, deployment, or publication.

- Keep Phoenix focused on HTTP. Put business rules, authorization and schema definitions in Ash. Use one AshPostgres repository and supervise Oban once against that repository.
- Follow the phase order in the README. Check installed generator help and record the resolved toolchain and lockfile. Inspect partial output before retrying a failed phase.
- Review installer migrations and Ash snapshots before generating changes. Commit migrations with their snapshots. Never migrate unfinished scaffolding or rewrite deployed migrations.
- Verify the assigned slice against section 12 of the bootstrap guide. Keep real integrations disabled in tests. Use synthetic fixtures and keep customer data, licensed files and internal security findings out of this public repository.

## Cloudflare R2 development

Use the Kura project MCP connection `cloudflare_voelgoed_reader` for the Voelgoed-Reader account. Verify the account and private `kura-dev` bucket before any storage operation. Keep public access disabled and use only synthetic fixtures.

MCP uses Cloudflare OAuth. Kura signs downloads with separate S3 credentials scoped to object reads in `kura-dev`. Keep those credentials in the private development file below. Never log signed URLs or include them in evidence.

## Local development variables

Use `~/.config/kura/.env` to save and retrieve Kura development variables and locally generated secrets. Read only the variables needed for the task. Keep the file private (mode `0600`) and outside Git.

- Never store live passwords, production credentials, or user login details in this file. Leave PostgreSQL credentials under DevCore management.
- Preserve existing values unless rotation is explicitly authorized. Leave unknown provider settings empty.
- Never print secret values in chat, logs, or command output. Verify settings by name and presence only.

## Local PostgreSQL

Always use DevCore for local PostgreSQL work. Never start a separate PostgreSQL stack or copy credentials between worktrees.

- Check `.devcore/project.conf` and `.devcore/render-map.tsv` first. Follow the [first-time setup](README.md#local-postgresql) only when provisioning this workstation. Keep Redis disabled and leave database creation privileges unchanged.
- In a fresh worktree, run `devcore-project render` from the repository root to generate its ignored environment files. Run `devcore-project doctor` before database work.
- Use `devcore-project run dev -- <command>` for development and `devcore-project run test -- <command>` for tests, including test migrations. Never run tests against DEV.
- Worktrees share the same DEV and TEST databases. Coordinate migrations and concurrent tests with other agents. Get explicit approval for the target and operation before dropping, resetting, or truncating data.
- If doctor fails, stop database commands and diagnose the reported profile. Verify the host, port, database and role before any destructive operation. Never fall back to DEV when TEST is unavailable.
