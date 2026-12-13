#!/usr/bin/env bash
# KURA-BOOT-001 v0.3.0 — LOCAL scaffold only; never deploys or migrates.
# Run from the Kura repository root. Review docs before each phase.
set -euo pipefail
phase=${1:-help}
case "$phase" in
  help|-h|--help)
    printf '%s\n' 'Usage: bash kura-bootstrap-v0.3.0.sh foundation|library|integration' \
      'foundation: KURA-02A; library: KURA-02B; integration: KURA-03 only.' \
      'Each phase is one-shot; inspect partial changes before manual recovery.'
    exit 0 ;;
  foundation|library|integration) ;;
  *) echo "Unknown phase: $phase" >&2; exit 2 ;;
esac
command -v mix >/dev/null || { echo 'Install a supported Elixir/OTP toolchain first.' >&2; exit 1; }
[ "$(git rev-parse --show-toplevel 2>/dev/null)" = "$(pwd -P)" ] || { echo 'Run from repository root.' >&2; exit 1; }

# ---- KURA-02A: Official installers; no example or password strategy. ----
if [ "$phase" = foundation ]; then
  [ ! -e backend ] || { echo 'backend exists; refusing to overwrite.' >&2; exit 1; }
  elixir --version
  mix local.hex --force
  mix local.rebar --force
  # Verified published Phoenix version. Inspect the resolved archive version.
  mix archive.install hex phx_new 1.8.18 --force
  mix archive.install hex igniter_new --force
  mix igniter.new backend --with phx.new \
    --with-args="--app kura --module Kura --database postgres --no-html --no-assets --no-live --no-mailer --no-dashboard --no-gettext --no-agents-md" \
    --install ash,ash_postgres,ash_phoenix --no-git
  cd backend
  # Auth installer creates Accounts.User and Accounts.Token; do not regenerate them.
  # No --auth-strategy flag: intentionally no password, magic link or social login.
  mix igniter.install ash_authentication --accounts Kura.Accounts \
    --user Kura.Accounts.User --token Kura.Accounts.Token
  mix igniter.install ash_state_machine
  mix igniter.install ash_oban
  # The HTTP client is a candidate shared by the WP and storage adapters.
  mix igniter.install req
  mix ash.gen.domain Kura.Library
  mix ash.gen.domain Kura.Integrations
  mix deps.get
  mix deps.tree
  printf '\n%s\n' 'STOP: review installer changes, dependency compatibility, User identity, Token, policies, Repo, config and migrations. No DB changes were requested by this script; inspect installer prompts and any generated migration before use.'
  exit 0
fi

[ -f backend/mix.exs ] || { echo 'Run foundation first.' >&2; exit 1; }
cd backend
# ---- One-shot resource helpers. No generic default actions. ----
resource() {
  local module=$1 extensions=$2; shift 2
  mix ash.gen.resource "$module" --extend "$extensions" \
    --uuid-v7-primary-key id --timestamps "$@"
}
# Stop if the previously generated resource files exist; never use --conflicts replace.
absent() { for path in "$@"; do [ ! -e "$path" ] || { echo "Already exists: $path; inspect and recover manually." >&2; exit 1; }; done; }

if [ "$phase" = library ]; then
  # Do not run before the Accounts installer output is reviewed and compile-ready.
  absent lib/kura/library/publication.ex lib/kura/library/publication_scope.ex \
    lib/kura/library/publication_file.ex lib/kura/library/entitlement.ex \
    lib/kura/library/entitlement_change.ex
  resource Kura.Library.Publication postgres \
    -a title:string:required -a author:string -a description:string \
    -a cover_url:string -a language:string:required -a published_at:utc_datetime_usec -a archived_at:utc_datetime_usec
  resource Kura.Library.PublicationScope postgres \
    -a key:string:required -a format:atom:required \
    -r belongs_to:publication:Kura.Library.Publication:required
  resource Kura.Library.PublicationFile postgres \
    -a version:integer:required -a object_key:string:required -a mime_type:string:required \
    -a size_bytes:integer:required -a sha256:string -a verified_at:utc_datetime_usec \
    -a available_at:utc_datetime_usec -a retired_at:utc_datetime_usec -a retirement_reason:string \
    -r belongs_to:scope:Kura.Library.PublicationScope:required
  resource Kura.Library.Entitlement postgres \
    -a source_site:string:required -a source_kind:atom:required -a source_ref:string:required \
    -a wp_order_id:integer -a wp_order_item_id:integer -a granted_at:utc_datetime_usec:required \
    -a revoked_at:utc_datetime_usec -a revocation_reason:string -a operator_block:boolean:required \
    -r belongs_to:user:Kura.Accounts.User:required -r belongs_to:scope:Kura.Library.PublicationScope:required
  resource Kura.Library.EntitlementChange postgres \
    -a kind:atom:required -a actor_kind:atom:required -a actor_ref:string:required \
    -a reason:string:required -a old_status:atom -a new_status:atom:required -a correlation_ref:string:required \
    -r belongs_to:entitlement:Kura.Library.Entitlement:required \
    -r belongs_to:old_user:Kura.Accounts.User -r belongs_to:new_user:Kura.Accounts.User:required
  printf '\n%s\n' 'STOP: add state_machine blocks, allowed atom values, defaults, identities, database constraints, bigint migration_types, explicit actions and fail-closed policies per the bootstrap spec. No codegen/migration yet.'
  exit 0
fi

# ---- KURA-03: WooCommerce integration. Run after core library acceptance. ----
absent lib/kura/integrations/product_mapping.ex lib/kura/integrations/integration_event.ex lib/kura/integrations/order_sync.ex
resource Kura.Integrations.ProductMapping postgres \
  -a source_site:string:required -a wp_product_id:integer:required -a wp_variation_id:integer:required \
  -r belongs_to:scope:Kura.Library.PublicationScope:required
resource Kura.Integrations.OrderSync postgres \
  -a source_site:string:required -a wp_order_id:integer:required \
  -a last_snapshot_hash:string -a last_synced_at:utc_datetime_usec
resource Kura.Integrations.IntegrationEvent postgres \
  -a source_site:string:required -a external_event_id:string:required -a event_type:string:required \
  -a wp_order_id:integer:required -a payload_hash:string:required -a attempt_count:integer:required \
  -a last_error_code:string -a processed_at:utc_datetime_usec \
  -r belongs_to:replay_of:Kura.Integrations.IntegrationEvent
printf '\n%s\n' 'STOP: complete integration actions, identity constraints, state machines, Oban triggers, actor policies and transactional tests. No codegen/migration yet.'
