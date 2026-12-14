#!/usr/bin/env bash
set -euo pipefail

# The hosted service is the only target permitted for rollback.
[[ ${GITHUB_ACTIONS:-} == true && ${RUNNER_ENVIRONMENT:-} == github-hosted &&
   ${MIX_ENV:-} == test && ${PGHOST:-} == 127.0.0.1 && ${PGPORT:-} == 55433 &&
   ${PGDATABASE:-} == kura_test && ${PGUSER:-} == kura_test && -z ${DATABASE_URL:-} ]] ||
  { echo "Refusing non-isolated TEST profile" >&2; exit 1; }

sql() { psql -XAtq -v ON_ERROR_STOP=1 -h 127.0.0.1 -p 55433 -U kura_test -d kura_test "$@"; }

if [[ $1 == provision ]]; then
  POSTGRES_PASSWORD=$(openssl rand -hex 32)
  export POSTGRES_PASSWORD
  echo "::add-mask::$POSTGRES_PASSWORD"
  POSTGRES_CONTAINER=$(docker run --rm -d -e POSTGRES_PASSWORD -p 127.0.0.1:55433:5432 postgres:18.6)
  echo "POSTGRES_CONTAINER=$POSTGRES_CONTAINER" >> "$GITHUB_ENV"
  for _ in {1..60}; do
    if docker exec "$POSTGRES_CONTAINER" pg_isready -h 127.0.0.1 -U postgres; then break; fi
    sleep 1
  done
  password=$(openssl rand -hex 32)
  marker=$(openssl rand -hex 24)
  echo "::add-mask::$password"
  echo "::add-mask::$marker"
  docker exec -i "$POSTGRES_CONTAINER" psql -X -v ON_ERROR_STOP=1 -U postgres -d postgres <<SQL
CREATE ROLE kura_test LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD '$password';
CREATE DATABASE kura_test OWNER kura_test;
ALTER DATABASE kura_test SET kura.ci_job TO '$marker';
SQL
  printf 'PGPASSWORD=%s\nKURA_JOB=%s\n' "$password" "$marker" >> "$GITHUB_ENV"
  exit 0
fi

[[ ${KURA_JOB:-} =~ ^[a-f0-9]{48}$ ]]
proof=$(sql <<'SQL'
SELECT current_setting('kura.ci_job', true)
FROM pg_roles r JOIN pg_database d ON d.datdba = r.oid
WHERE d.datname = current_database() AND current_database() = 'kura_test'
  AND r.rolname = current_user AND current_user = 'kura_test'
  AND current_setting('server_version_num') = '180006' AND inet_server_port() = 5432
  AND NOT (rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls);
SQL
)
[[ $proof == "$KURA_JOB" ]] || { echo "Job database proof failed" >&2; exit 1; }
[[ $(sql -c "SELECT count(*) FROM pg_tables WHERE schemaname='public'") == 0 ]]
[[ $1 == empty ]] && exit 0
[[ $1 == lifecycle ]]

schema() {
  [[ $(sql -c "SELECT obj_description('oban_jobs'::regclass,'pg_class') WHERE
    'users'::regclass IS NOT NULL AND 'tokens'::regclass IS NOT NULL
    AND EXISTS (SELECT 1 FROM pg_extension WHERE extname='citext')") == 14 ]] || exit 1
  docker exec "$POSTGRES_CONTAINER" pg_dump -U kura_test -d kura_test --schema-only |
    sed -E '/^\\(un)?restrict /d'
}
# Run the upgrade with synthetic readers in the SQL sandbox before the normal
# empty migration lifecycle. The sandbox discards its rows and DDL together.
mix ecto.migrate --no-compile --to 20261213200148
mix test --no-compile --only store_upgrade --trace test/sync_apply_test.exs
time mix ash.migrate
schema > "$RUNNER_TEMP/initial.sql"
time mix ecto.rollback --all --no-compile
[[ $(sql -c "SELECT count(*) FROM schema_migrations") == 0 ]]
[[ $(sql -c "SELECT count(*) FROM pg_tables WHERE schemaname='public' AND tablename <> 'schema_migrations'") == 0 ]]
time mix ash.migrate
schema > "$RUNNER_TEMP/reapplied.sql"
diff -u "$RUNNER_TEMP/initial.sql" "$RUNNER_TEMP/reapplied.sql"
