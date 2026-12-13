# Kura

Kura is the planned Elixir backend for a Flutter reader app.

Phoenix will expose the API to Flutter. Ash will define the domain resources, actions, and access policies. AshPostgres will persist application data in PostgreSQL. WooCommerce will handle purchases, and Cloudflare R2 will store reader content.

This repository currently contains project documentation only. There is no application to run yet.

## Local PostgreSQL

On a workstation with DevCore, run `devcore-project activate` once from the repository root. Run `devcore-project doctor` before database work.

- `devcore-project run dev -- psql` connects to `kura_dev` on port 55432.
- `devcore-project run test -- psql` connects to `kura_test` on port 55433.

Each profile sets `MIX_ENV` and the PostgreSQL connection variables. Use the test profile for all automated tests. Keep the generated environment files local.
