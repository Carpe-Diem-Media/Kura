# Kura — Backend Bootstrap Specification

| Field | Value |
|---|---|
| Document | KURA-BOOT-001 |
| Version | 0.3.0 |
| Date | 2026-12-13 |
| Repository | Carpe-Diem-Media/Kura |
| Authority | KURA-PROD-001 and KURA-TECH-001 v0.3.0; this document details their backend implementation |
| Status | Proposed implementation baseline; documentation-verified, runtime not executed |
| Companion script | `kura-bootstrap-v0.3.0.sh` |

## 1. Mandate and scope

One API-only Phoenix application (`:kura`, `Kura`, `KuraWeb`), one AshPostgres repository (`Kura.Repo`), one PostgreSQL database, one supervised Oban instance, one WordPress plugin, Flutter and private R2. Ash resources/actions/policies are the business and persistence authority. Phoenix is HTTP transport. WordPress is commerce authority; Kura owns reader authentication and effective access. No umbrella, parallel Ecto schemas, generic repository wrapper, enterprise workflow engine, event sourcing, AshJsonApi, GraphQL, Redis, external queue, custom admin dashboard, Oban Pro, or custom DRM. Use native capabilities before custom code.

Do not skip KURA-01 laboratory (reader and protection feasibility). KURA-02A may scaffold in parallel if separately authorized; it does not authorize publishing any files or building speculative features. No production credentials, real customer data, licensed fixtures, or internal security findings in a public repo. No Git mutation or deployment is implied by this document.

## 2. Dependency and installation decisions

Hex package listing observed 2026-12-13; listed releases are not a solved compatibility set. Keep the compatible release candidates already in the repository lockfile for AshAuthentication and Req. Record Elixir/OTP versions, PostgreSQL major, generator archive versions and `mix.lock`. Several documentation pages lag the newest Hex listing. Check `mix help` and dependency metadata of the installed versions before execution, especially AshAuthentication. Do not upgrade merely to hit a number.

| Package | Observed or locked release | Use |
|---|---|---|
| phoenix | 1.8.18 | API, plugs, JSON, health, supervision |
| ash | 3.41.0 | Domains/resources/actions/policies/types |
| ash_postgres | 2.16.0 | Persistence, transactions, generated migrations |
| igniter | 0.9.0 | Installer and code generation; development/test tool, not a production API |
| igniter_new | 0.5.35 | Generator archive observed; resolve compatible current archive |
| ash_authentication | 5.0.0-rc.22 (locked) | Native Login OTP and signed revocable bearer tokens |
| ash_state_machine | 0.3.1 | Declared lifecycle transitions; native guards and transactions remain essential |
| ash_phoenix | 2.3.26 | Framework integration helpers when useful; no forms or LiveView UI required |
| ash_oban | 0.10.3 | Durable background resource actions; installs Oban |
| oban | 2.24.2 | PostgreSQL jobs/retries, one queue system |
| req | 0.8.0-rc.0 (locked) | Bounded outgoing HTTPS for WordPress and potentially R2 signing/requests |
| Ecto SQL/Postgrex, Bandit, JSON encoder, telemetry | installer-resolved | Keep native Phoenix/Ash dependencies; avoid duplicate clients or repos |

R2: evaluate maintained SigV4 presigner (e.g. ExAws S3 with required dependencies or supported Req-compatible signer) at KURA-02C; prove the actual SDK supports presigned GET/PUT, content restrictions, range/resume and R2 endpoint. Do not assume an HTTP signing helper produces presigned URLs. One implementation, no handwritten SigV4. Offline signature library selected separately after KURA-01; no handrolled crypto. Use native JSON transport and the locked OTP strategy; no WordPress password or session synchronization. Configure isolated test/dev email delivery for local proof. No AshPaperTrail by default: a narrow entitlement audit resource meets the actual need.

## 3. Domain/resource map

The original baseline includes eleven persistent Ash resources and Oban’s own tables. KURA-03A-R adds Login. MappingRevision preserves full approvals, including withdrawals that leave no active mapping rows. Optional refresh persistence requires separate approval.

| Domain | Resource | Table | Phase |
|---|---|---|---|
| Kura.Accounts | User | users | 02A scaffold; 02B complete |
| Kura.Accounts | Token | tokens | 02A installer; 03 auth acceptance |
| Kura.Accounts | Login | logins | 03A-R native OTP |
| Kura.Library | Publication | publications | 02B |
| Kura.Library | PublicationScope | publication_scopes | 02B |
| Kura.Library | PublicationFile | publication_files | 02B |
| Kura.Library | Entitlement | entitlements | 02B |
| Kura.Library | EntitlementChange | entitlement_changes | 02B |
| Kura.Integrations | ProductMapping | product_mappings | 03 |
| Kura.Integrations | MappingRevision | mapping_revisions | 03 |
| Kura.Integrations | OrderSync | order_syncs | 03 |
| Kura.Integrations | IntegrationEvent | integration_events | 03 |

Relationships: User 1:N Entitlement; Publication 1:N Scope; Scope 1:N File versions, grants, product mappings; Entitlement 1:N changes. OrderSync has unique external order identity; event and entitlement commercial references retain source site/order IDs. They need not FK to an order replica. Token schema is owned by AshAuthentication, not by our UUID convention. OrderSync is a coordination record, not a workflow. Scope is an immutable rights identity, not a separate catalogue subsystem. An EPUB and MP3 sold separately have distinct scopes; a bundle has multiple mappings. One file per scope version initially; separate audio tracks or multi-asset editions require demonstrated requirement and a future spec revision.

## 4. Exact schema requirements

Notation: `!` = required/non-null; `?` = nullable. `uuid` = PostgreSQL native UUID, app-generated UUIDv7 for custom resources; `bigint` = signed 64-bit PostgreSQL integer (reject source IDs outside 1..2^63-1); `time` = `:utc_datetime_usec`; `text` = Ash string, PostgreSQL text; `enum` = Ash atom with constrained values or Ash.Type.Enum; use check constraints for critical stored values. All custom tables include `id uuid!`, `inserted_at time!`, `updated_at time!` (audit append-only despite timestamp convention). Required FKs restrict deletion, no automatic ownership/history cascades. Keep framework Token/Oban primary keys, indexes, columns and cleanup as generated. `source_site` is a configured immutable namespace, not a client-selected URL; one store initially. No generic exposed writes.

| Resource | Fields beyond common columns |
|---|---|
| User | Existing UUID; optional paired source_site text? and wp_user_id bigint?, imported email ci_string?, display_name text?, store_disabled boolean!, last_security_revision bigint!, status active/disabled!, disabled_at time? |
| Login | unique email ci_string!, unique user_id uuid? until verified; native AshAuthentication OTP strategy |
| Token | Framework-generated token metadata (JTI, subject, purpose, expiry and any framework-required fields); verify actual generated columns/indexes; no raw token storage or hand-maintained duplicate schema. |
| Publication | title text!, author text?, description text?, cover_url text?, language text! (default af), status draft/published/archived!, published_at time?, archived_at time? |
| PublicationScope | publication_id uuid!, key text!, format epub/pdf/mp3!; immutable publication/key/format; no status unless a later requirement warrants one |
| PublicationFile | scope_id uuid!, version integer! (>0), object_key text!, mime_type text!, size_bytes bigint! (>0), sha256 text? (required for verified/available/retired; exactly 64 lower-case hex), status pending/verified/available/rejected/retired!, verified_at time?, available_at time?, retired_at time?, retirement_reason text? |
| Entitlement | user_id uuid!, scope_id uuid!, source_site text!, source_kind purchase/manual/free!, source_ref text!, wp_order_id bigint?, wp_order_item_id bigint?, status active/revoked!, granted_at time!, revoked_at time?, revocation_reason text?, operator_block boolean! default false |
| EntitlementChange | entitlement_id uuid!, kind grant/revoke/restore/correct_owner!, actor_kind integration/operator/system!, actor_ref text!, reason text!, correlation_ref text!, old_user_id uuid?, new_user_id uuid!, old_status active/revoked?, new_status active/revoked! |
| ProductMapping | source_site text!, wp_product_id bigint!, wp_variation_id bigint! default 0, scope_id uuid!, status active/inactive!, withdrawal_confirmed boolean! default false |
| MappingRevision | source_site text!, wp_product_id bigint!, wp_variation_id bigint!, revision bigint!, scope_ids uuid[]!, operator text!, reason text!, inserted_at timestamp! |
| OrderSync | source_site text!, wp_order_id bigint!, last_snapshot_hash text?, corrected_hash text?, withheld_items bigint[]! default [], last_synced_at time? |
| IntegrationEvent | source_site text!, external_event_id uuid!, event_type text!, wp_order_id bigint?, wp_user_id bigint?, payload_hash text!, status received/retryable/applied/rejected/exhausted!, attempt_count integer! default 0, last_error_code text?, processed_at time?, replay_of_id uuid? self FK, approved_by text?, operator_reason text?, job_id bigint? |

Retain existing User UUIDs and Token. Login has a unique email and nullable unique user_id until verified. Store contact is separate and never authenticates. Enforce paired optional site and WordPress ID, unique when present. Do not issue tokens from unverified email or a client-supplied WordPress ID.

Use `migration_types wp_user_id: :bigint` (and equivalent per resource) in AshPostgres DSL for custom ID/size fields; check actual storage type and round-trip a value > 2^31-1. Ash `:integer` is not a promise of SQL bigint. If needed use `storage_types` in accordance with the installed version. Validate 64-bit bounds in actions and DB. Use enum modules only for format/source/audit kinds if helpful; AshStateMachine can generate status itself (`state_attribute :status`). Do not declare a competing generated enum with different values/defaults. Default non-null status at the correct initial state; DB checks verify allowed status and important conditional fields.

### 4.1 Required identities, indexes, checks

| Table | Unique constraint / identity | Other requirements |
|---|---|---|
| users | optional `(source_site, wp_user_id)` pair, unique when present | positive ID; both fields present or both null; valid status |
| logins | unique email, unique nullable user_id | user FK; link only after OTP verification |
| tokens | framework-generated | retain required subject/purpose/JTI/expiry indexes; test revocation and cleanup |
| publications | PK | nonblank title; status check |
| publication_scopes | `(publication_id, key)` | immutable scope and allowed format; publication FK |
| publication_files | `(object_key)`, `(scope_id, version)`; partial unique `(scope_id) WHERE status = 'available'` | version/size positive, hash/verification time when verified or previously available, terminal timestamps; scope FK |
| entitlements | `(source_site, source_kind, source_ref, scope_id)` | user/scope FKs; index `(user_id,status,scope_id)`; index `(source_site,wp_order_id)`; purchase requires both positive order/item IDs; other source kinds do not pretend to be orders; revoked requires reason/time |
| entitlement_changes | PK | entitlement, old/new user FKs; index `(entitlement_id,inserted_at)`; immutable, no update/destroy actions |
| mapping_revisions | `(source_site,wp_product_id,wp_variation_id,revision)` | Immutable full scope ID array, positive revision, operator, reason and insertion time. |
| product_mappings | `(source_site,wp_product_id,wp_variation_id,scope_id)` | product >0; variation >=0; index lookup by site/product/variation/status |
| order_syncs | `(source_site,wp_order_id)` | positive order ID; lock row initialized without resetting existing metadata |
| integration_events | `(source_site,external_event_id)` | exactly one positive subject matching the event type (order or account), attempts >=0, hash nonblank, status; index `(status,inserted_at)` and `(source_site,wp_order_id)`; replay_of FK; terminal processed time |

Use Ash identities for ordinary uniqueness and `postgres.custom_indexes` for partial current-file uniqueness and query indexes; `postgres.check_constraints` for DB checks, references for deletion behavior. Verify the generated DDL, including SQL representation of enum/status values. No nullable unique key loophole: non-variation is explicit zero. A canonical purchase source reference is `order:<order_id>:item:<item_id>` generated by Kura from trusted facts. DB uniqueness excludes user ID, so the same source/scope cannot be granted to two users. Source site must match verified user's site for purchase grants. Support corrections update existing grant only in an explicit audited action; never delete/recreate to evade uniqueness. Scope immutability is enforced by no update/destroy actions, restricted DB permissions and reviewed migration discipline; FK prevents dangling scope.

## 5. Business logic lives inside Ash, with clean transport boundaries

- Ash domains expose narrow code interfaces and generic actions for cross-resource commands (`read_library`, `authorize_download`, `apply_order_snapshot`, `replace_file`, `correct_owner`). Resources own named CRUD actions with explicit accepted attributes, policies, identities, validations, changes, calculations and transitions. Generic actions orchestrate other actions inside an explicit transaction where needed; no assumptions that all generic actions are automatically transactional. Use custom `Ash.Resource.Change`/`Validation` modules for reusable complex logic and simple pure Elixir helpers for deterministic eligibility decisions. Prefer normal functions over a new abstraction layer. Do not put all logic in a gigantic resource file.
- Phoenix router/controller authenticates raw request, validates shape/size, establishes trusted actor, invokes domain action and renders an allowlisted response. HMAC validation belongs at ingress, not in purchase rules. User/session and service auth plugs are distinct. No `authorize?: false` in controllers, generic public CRUD, client-supplied actor IDs, broad policy bypass or exposing storage keys in JSON.
- `Kura.Integrations.WooCommerce` handles bounded signed HTTP and typed canonical snapshots; `Kura.Storage.R2` handles actual SDK calls. They do not decide access. Ash authorizes an exact file before the storage adapter signs; no user-controlled object path. Secret retrieval via runtime configuration. External side effects are not rolled back by PostgreSQL: uploaded objects are immutable, verify then publish, orphan cleanup separate; no network request inside an unbounded transaction. Oban is the executor, not an alternative business-rule engine.
- Service and operator actors come only from validated service credentials/WordPress capability assertions. Worker actor is created or reloaded server-side; grant only exact scheduled actions and necessary reads. Actor context must never be taken from arbitrary job payload or request. Apply row-level user policies even when a controller has already authenticated. Test non-HTTP Ash calls too.

## 6. Actions and lifecycles

AshStateMachine extension on User, Publication, PublicationFile, Entitlement, ProductMapping, IntegrationEvent. Add the DSL and action definitions together after skeleton generation. Token expiry/revocation is managed by AshAuthentication; no extra state machine there. Scope, OrderSync and EntitlementChange do not have independent workflows. Initial states and allowed transition names are explicit. No generic update accepts status; no wildcard transitions. Always use atomic transition checking or transactionally re-read/lock persisted state for non-atomic work; a stale record must never authorize a transition. State-machine checks do not replace guards, policies or DB constraints.

| Resource | Action / transition | Guard and side effect |
|---|---|---|
| Login | reserve → pending, bind → verified | Reserve a unique mailbox. A valid OTP binds exactly one User. Pending records cannot read a library. |
| Login | release → unbound | Only during an authenticated, paired change. Move the binding and revoke sessions atomically. |
| User | activate → active | Verified native mailbox with no existing owner. Create a new Kura UUID without store rights. |
| User | register_verified → imported or claimed | Verified purchase or claim. An imported UUID cannot sign in until a mailbox binds to it. Preserve existing grants. |
| User | claim_store → linked | A verified claim binds a previously unused pair to an unlinked UUID. A linked pair is final. Reject collisions and reassignment. |
| User | disable: active → disabled | Authorized Kura action; revoke subject tokens, stop online access; preserve grants |
| User | recover or change email: status unchanged | Verify OTP evidence; revoke all old subject tokens. |
| User | reactivate: disabled → active | Verified restoration; never resurrect old tokens |
| User | sync_profile | Canonical contact and store eligibility only. Never change login, reader status or sessions. |
| Publication | create_draft → draft; edit_metadata | Authorized operator; stable ID, title valid |
| Publication | publish: draft → published; republish: archived → published | At least one current verified available file and valid metadata; record time |
| Publication | archive: published → archived | Lock the publication and reject active mappings or unconfirmed withdrawals. Preserve prior sold rights and existing downloads. |
| Scope | create_scope; read | Operator, stable format/rights key; no generic update/delete; maps and grants must reference valid scope |
| File | create_upload → pending | Authorized scope, immutable unique object key/version; expected MIME/size |
| File | verify: pending → verified | Confirm actual R2 bytes/hash/format with bounded verification, trusted metadata; HEAD/ETag alone is insufficient SHA-256 proof |
| File | reject: pending → rejected | Integrity/format failure; terminal; new version for retry |
| File | release: verified → available | Exact valid scope, publish eligibility; one current version |
| File | retire: available → retired | Replacement or explicit approved withdrawal; record reason/time; terminal; stop new URLs |
| File | replace_file (orchestration) | Lock scope, retire old and release verified replacement in same tx; order writes to satisfy partial unique index; rollback leaves old current if failure |
| Entitlement | grant_purchase / grant_manual / grant_free → active | Verified sold scope, immutable source, active/verified owner or explicit reviewed migration; insert grant and audit together; duplicate same evidence is no-op |
| Entitlement | revoke: active → revoked | Source-specific refund/ineligibility or operator reason; operator_block true for manual override; record audit; other grants remain |
| Entitlement | restore: revoked → active | Explicit verified correction on the selected order item, clear its block only by authorized operator; audit; old event cannot restore |
| Entitlement | correct_owner (same state) | Verified approved ownership transfer, matching source site, lock source/grant, audit old/new user and invalidate old effective access; no ordinary reconciliation reassignment |
| EntitlementChange | record_change | Internal only within grant transaction; append-only; no status lifecycle |
| ProductMapping | create_mapping → active; deactivate: active → inactive; reactivate: inactive → active | Only through operator replace_offer. Lock the offer, check the expected revision and lock published parents for the selected scopes. Record the full revision in the same transaction. After local readback, confirm_offer verifies the revision and complete set under the offer lock before confirming inactive rows. Keep submitted scope snapshots immutable. |
| OrderSync | ensure_order, record_applied | Verified worker or scoped correction action. Upsert identity without resetting metadata; lock before canonical read; metadata updates atomically with grants/event. Release a withheld reader item without a prior grant only with an audited reconciliation receipt in the same transaction |
| IntegrationEvent | receive → received | Valid raw HMAC, source/event/typed subject, payload hash; idempotent receipt; conflicting reuse rejected without mutating original |
| IntegrationEvent | apply: received/retryable → applied | Latest authoritative snapshot under per-order serialization; transaction commits grants, audit, order metadata and applied status together |
| IntegrationEvent | record_retry: received/retryable → retryable | Transient error; separate durable failure transaction after failed apply; bounded attempts, sanitized error code |
| IntegrationEvent | reject: received/retryable → rejected; exhaust: received/retryable → exhausted | Permanent validation/mapping exception or final retry failure; terminal; visible support record |
| IntegrationEvent | replay | Explicit approved correction creates new event linked to terminal event; no mutation of terminal event |

Archived publications continue to resolve for prior paid scopes, including delayed delivery of a legitimately sold line; prevent new sale mappings without blocking historical grant recovery. File availability and entitlement are separate: owned title with unavailable file shows support/unavailable, not disappearance. For refunds of one of multiple purchases, effective access remains if any active grant exists. For retired files, local offline access policy remains separately governed; already-issued signed URL is valid until expiry. Rejected/retired file versions and applied/rejected/exhausted events are terminal; account and grant reactivation are explicit nonterminal exceptions.

### 6.1 Representative Ash DSL (illustrative, compile against resolved versions)

```elixir
# lib/kura/library/publication.ex — excerpt, not a complete resource
use Ash.Resource,
  domain: Kura.Library,
  data_layer: AshPostgres.DataLayer,
  extensions: [AshStateMachine],
  authorizers: [Ash.Policy.Authorizer]

state_machine do
  state_attribute :status
  initial_states [:draft]
  default_initial_state :draft
  transitions do
    transition :publish, from: :draft, to: :published
    transition :archive, from: :published, to: :archived
    transition :republish, from: :archived, to: :published
  end
end

actions do
  read :read do
    primary? true
  end
  create :create_draft do
    accept [:title, :author, :description, :cover_url, :language]
  end
  update :archive do
    accept []
    change transition_state(:archived)
    change set_attribute(:archived_at, &DateTime.utc_now/0)
  end
  # Add publish/republish guards and actions before compile/acceptance.
end

# Temporary fail-closed policy until real scoped policies are implemented.
policies do
  policy always() do
    forbid_if always()
  end
end
```

For non-atomic cross-resource transitions explicitly lock and re-read records or use the installed extension's supported `always_atomic?: true` option where appropriate; do not blanket-disable `require_atomic?`. Use a transaction and DB constraint for current-file replacement. `mix ash.codegen` does not generate business tests.

## 7. Native authentication and store claims

KURA-03A-R locks AshAuthentication 5.0.0-rc.22 native OTP on Login. Preserve existing User UUIDs and Token. Login has a unique email and a nullable unique user_id until verification. User has an optional unique site/WordPress ID pair and a separate imported contact. Contact email matching alone cannot authenticate or claim purchases. No password or session synchronization with WordPress.

`POST /v1/auth/otp/request` accepts `{email}` and `/v1/auth/otp/verify` accepts `{email, otp}`, optional `recover: true` for revoke-all, and optional `store_claim`. Codes have six digits, expire after five minutes, permit five attempts and at most three sends per 15 minutes; only the latest code works. Use HTTPS and isolated test/dev email delivery for local proof. An authenticated `/v1/auth/email/request` accepts `{email: new}` and `/v1/auth/email/verify` accepts `{email: new, old_otp, otp}`. Verify both mailboxes and revoke old sessions after the change.

The locked OTP request calls the sender after token generation, inside the caller’s transaction. A sender error propagates through the action. A database rollback cannot recall a message. Commit the send charges and revoke earlier challenges first. Recheck each locked mailbox against its reservation before generating codes in a second transaction. Require a sender acknowledgement because the strategy can return success without invoking the sender if token generation fails. Roll back both new tokens on either send failure. Use the isolated Elastic Email fixture in TEST and follow the README for controlled DEV acceptance.

A claim requires explicit confirmation by a signed-in store user and binds the claim to the intended email. Kura signs a one-time HTTPS `POST /wp-json/kura/v1/redeem` with `{code, email, time}`. Validate signature, freshness, email binding and single use. Under serialized uniqueness checks, attach an unclaimed imported User UUID to a fresh verified Login, or an unlinked native User UUID to an unused store ID. Use the authenticated `/v1/auth/connect` flow in Technical §4.1 after native sign-in. Verify browser confirmation, fresh mailbox proof, cancellation, expiry and replay with the isolated bridge. For the explicit Product §7 exception, check both UUIDs under lock, reject any native ownership history or existing store Login and transact disable, revocation, Login reassociation and fresh session issuance together. Verify rollback and preservation of the original purchase, refund and audit records. Route other conflicts to support. No claim failure grants rights.

Issue a 14-day revocable bearer using the existing Token resource. Keep `store_all_tokens? true` and `require_token_presence_for_authentication? true`; verify signature, expiry, stored matching token, subject, purpose and active user on every request. Use package token APIs, not decoded JWTs or hand-written tokens. Logout revokes the presented token; recovery, email change and Kura disable revoke all subject tokens. Keep bearer in OS secure storage. Offline authorization is independent. No refresh endpoint, production activation or migration execution is authorized here. KURA-05 requires idempotent dry runs, reconciliation and reviewed exceptions preserving purchase identities, refunds and independent grants.

## 8. AshOban and WooCommerce: one queue at each boundary

This changes v0.2's synchronous backend acknowledgement. WordPress Action Scheduler is only responsible for outbound delivery/retry and missed-hook scans; Kura Oban owns accepted event processing, bounded retries and backend reconciliation. Both exist on their respective systems, no external broker. This avoids WP callback worker starvation and long webhook response times.

1. WooCommerce records immutable sold scope IDs per line at purchase/qualification using the approved mapping and CRUD/HPOS-compatible hooks. Queue durable event ID, source, order ID/type; signed raw-body request with bounded size, timestamp, event ID. Fresh timestamp/signature on retry, stable event identity/hash. No API request in checkout. Durable WP scanning repairs missed enqueue gaps.
2. Kura verifies signature/clock/shape/site and upserts the receipt with unique event ID. Same ID/hash returns same receipt; conflicting hash returns 409, never overwrites original. Atomically insert job with receipt in same Repo transaction, or prove a durable pending receipt repair path before returning 202. Duplicate accepted receipt returns 202 or 200 with explicit receipt status; acceptance is not applied ownership. WP stops delivery retries only after durable acceptance; backend errors before receipt remain WP retryable. Provide admin receipt/status visibility. Do not use HTTP 202 as proof of grant.
3. 03C uses one ordinary Oban worker on `:woocommerce` with concurrency 2 and six attempts. The generated AshOban 0.10.3 error action runs on the last attempt. Kura needs a durable, sanitized failure after each rollback. Insert the job with the receipt in the same repository transaction. Oban owns backoff. Lifeline rescues abandoned executions after two minutes. A minute cron invokes the same worker to repair up to 50 pending receipts without a live job. Carry consumed attempts into the replacement and exhaust at six. Never reschedule terminal events. Operators can read IntegrationEvent through the scoped Ash policy. Approved `Receipts.replay/2` records the operator and creates a new linked receipt.
4. Worker acquires/initializes OrderSync unique row then serializes **before fetching** authoritative current order snapshot, not after competing fetches. Bound lock wait, HTTP timeout, transaction duration and concurrency; e.g. lock wait 2 s and outbound HTTP 5 s initial tuning, prove pool availability. Lock event and order in consistent order across workers and support correction paths; never lock unrelated orders. Within transaction validate ownership, source eligibility, refunds and stored sold scope; apply named entitlement actions, audit changes, update snapshot hash and mark applied. If no valid snapshot, no grant/revoke based on failure. Transactions should be short; external read inside order serialization is a deliberately bounded exception. Alternative monotonic source revision only after proof; never timestamp-only ordering.
5. Failed apply rolls back grant changes. Persist sanitized retry state in separate transaction (or worker lifecycle hook) and return retryable failure to Oban. Permanent errors reject; last failure exhausts visibly; reconciliation and replay cannot bypass audit/manual blocks. Repair only recoverable events, not terminal ones. Job cancellation/discard/kill handling must be tested. WordPress and Kura reconciliation use overlapping bounded scans and new receipts, never revoke from a partial page. Track receipt age, apply lag and terminal exceptions, and verify normal purchase visibility target. No blind email claim or reassignment. Full line/order refund revokes that source; ambiguous partial refunds require reviewed policy. Use WooCommerce CRUD for order and refund evidence. New grants require Processing or Completed status, WooCommerce paid confirmation and a verified active owner. Leave payment methods and provider communication to the website.

## 9. Generator workflow and handoff

Run the companion shell script from a fresh local clone. It intentionally stops after generation, never creates/migrates a DB explicitly, deploys, pushes or commits; installers may generate migration files and offer prompts, which must be reviewed. Requires Bash, Git, compatible Elixir/OTP and PostgreSQL available for later tests. No overwriting existing backend. Archive installs affect developer machine; pin recorded versions for reproducibility. The script is syntax-checked only, not run under Mix. Commands use documented flags, but verify locally with `mix help` and recover partial generator changes manually; do not rerun blindly. Staging gates are not bypassed by scaffolding.

```bash
# From the Kura root; use path to downloaded script or copy it into scripts/.
bash /path/to/kura-bootstrap-v0.3.0.sh foundation
# Review installer output; complete Accounts, repo, deny-by-default policies.
# After KURA-02A gate and KURA-01 as planned:
bash /path/to/kura-bootstrap-v0.3.0.sh library
# Complete state machines, resource attributes, enum constraints and business actions.
# At KURA-03 only, after library/R2 proof:
bash /path/to/kura-bootstrap-v0.3.0.sh integration
```

The resource generator emits field/relationship skeletons. It does not create the identities, check/partial indexes, lifecycle DSL, actors, policy semantics or integration logic. The script intentionally adds no state-machine extensions to incomplete resources; add extensions + DSL together before compilation. It intentionally avoids broad default CRUD. Inspect generated module paths and domain registration; code generator may use paths based on configured conventions. Add inverse `has_many` relationships only where needed for actual queries; no parallel context. Use `mix ash.gen.enum` where supported or `use Ash.Type.Enum` directly for format/source kind; generated statuses via AshStateMachine. No custom Igniter generator necessary for a one-time bootstrap.

### 9.1 Repository layout

```text
backend/
  config/{config,dev,test,runtime}.exs
  lib/kura/{application,repo,accounts,library,integrations}.ex
  lib/kura/accounts/{user,token}.ex
  lib/kura/library/{publication,publication_scope,publication_file,entitlement,entitlement_change}.ex
  lib/kura/integrations/{product_mapping,order_sync,integration_event,woocommerce}.ex
  lib/kura/storage/r2.ex
  lib/kura_web/{endpoint,router}.ex
  lib/kura_web/plugs/                 # user bearer and service HMAC auth
  lib/kura_web/controllers/           # auth, library, download, integration, health
  priv/repo/migrations/               # includes framework migration(s)
  priv/resource_snapshots/            # actual path from generated config
  test/{kura,kura_web,support}/
  mix.exs
  mix.lock
```

Review `Kura.Repo` uses AshPostgres.Repo, `:ash_domains` has exactly Accounts/Library/Integrations, formatter knows Ash extensions, Oban uses same Repo and is supervised after Repo, auth supervisor configured once, runtime config separates test/dev/staging/prod. No hardcoded signing secrets; `DATABASE_URL`, endpoint `SECRET_KEY_BASE`, auth signing key and WP/R2 keys only from environment/secret manager. Do not force missing integration secrets in unit tests; disable real integrations, provide test-only credentials under test config. Configure TLS, no public private response caching, rate limiting on auth/download/receipt ingress, redacted logs. No live admin UI generated.

## 10. Migrations and SQL acceptance

Ash resources are schema authority. Installer-generated Oban migrations own Oban internals; do not duplicate them with Ash resources. Token is an Ash resource with framework extension, schema generated through appropriate installer/AshPostgres workflow. Inspect pre-existing generated migrations/snapshots before codegen to avoid duplicates. Logical migration groups: (1) installer infrastructure/Oban, (2) accounts/token and library/scope/file/entitlement/audit, (3) integration mapping/order sync/events, (4) optional approved auth refresh evolution. Physical migration names/count chosen by generators; create related FKs in dependency order. Do not migrate unfinished generated scaffolds. Use native `postgres` DSL for types, indexes and checks wherever supported; for unsupported DB constraint, write a small reviewed reversible migration and document it so drift tooling does not remove it. Do not edit already deployed migrations/snapshots to conceal drift.

```bash
cd backend
mix compile --warnings-as-errors
mix ash.codegen create_reader_foundation --dry-run
# Review planned DDL and snapshots before writing them.
mix ash.codegen create_reader_foundation
# Review generated diff. Set explicitly local DATABASE config first.
mix ash.create
mix ash.migrate
mix ash.codegen --check
```

Repeat named codegen for `add_woocommerce_integration`. `--dev` only on disposable DB; no squash applied shared migrations. Commit migrations + snapshots + resources + lockfile together. For SQL checks inspect information_schema columns and pg_constraint/pg_indexes; verify actual bigint, UUIDs, non-null fields, delete restrictions, unique identities, partial unique file index, check constraints and enum representation. Attempt conflicting concurrent inserts using separate DB transactions and actual database enforcement; inspect query plans with representative library sizes. Reversible migrations: rollback new group on disposable DB, reapply, run tests; never rollback production without reviewed data-preservation plan. No direct SQL writes to business data except necessary coordination/DB constraints/data migration with reviewed semantics.

## 11. API, local-first library and R2

`POST /v1/auth/otp/request`, `POST /v1/auth/otp/verify`, `POST /v1/auth/email/request`, `POST /v1/auth/email/verify`, `POST /v1/auth/logout`, `GET /v1/library`, `POST /v1/files/:id/download`, `POST /v1/integrations/woocommerce/events`, `/health/live`, `/health/ready`. Admin routes limited to scoped WP staff use. Health readiness checks DB with bounded timeout; no dependency on WordPress/R2 for existing library readiness. Separate auth and webhook raw body pipelines; private no-store. Library query groups active grants by publication/scope, selects current available files and includes owned unavailable scopes clearly; archived previously owned titles still appear. Query using Ash relations/filtering and explicit loads, avoid N+1, no materialized library table. Return complete snapshot with signed per-account/per-installation offline authorization valid for 30 days, renewable online after successful authorization, as approved by the owner on 2026-12-13; no commercial order data or raw object keys. Permanent purchases remain owned unless legitimately revoked; authorization expiry locks offline access, not ownership. OS-protected app-private storage, account isolation and integrity checks are the approved MVP baseline subject to publishing rights; verify device protection in KURA-04 and resolve any additional licensing requirements before release. R2 private object keys immutable/versioned, server creates scoped signed GET for exact authorized file with a 15-minute (900-second) lifetime. Validate expected length/hash; presigned URL is reusable bearer until expiry, not instant revoke; no raw signed URLs in logs. Download before consumption. No content files through Phoenix normal download route.

## 12. Tests, CI and slice exits

Use real PostgreSQL service in CI; configure Oban test mode (manual or inline as appropriate; use manual for enqueue/crash/transaction tests), do not run actual cron during unit tests. `MIX_ENV=test` migrate a fresh database; Phoenix generated aliases can invoke Ecto migrations, so inspect and align them with Ash/Oban migration path; no duplicate repo setup. Lockfile committed. One CI job is sufficient.

```bash
cd backend
mix deps.get
mix format --check-formatted
MIX_ENV=test mix compile --warnings-as-errors
MIX_ENV=test mix ash.codegen --check
MIX_ENV=test mix ash.create
MIX_ENV=test mix ash.migrate
mix test
```

Verify installed codegen works in test env; if generator needs dev-only packages, use dev for drift check with matching domain configuration and test env for migrations/tests. CI must fail on pending migrations, unexpected dirty generated files, unauthorized access, schema mismatch and test failures. No fake success, no skipped required tests. Use SQL sandbox for normal tests and independent transactions for concurrency. Test actual installed version's auth/Oban behavior, not just mocks.

| Slice | Required proof before advancing |
|---|---|
| 02A | Exact toolchain versions, single repo/supervisors, domains, auth no strategy exposed, fail-closed policies, Oban config/test mode, health routes, reviewed installer migrations, compile/CI. |
| 02B | All core resources/constraints; positive/negative transitions, immutable scope, replacement rollback, duplicate grant across owners denied, two valid grants/refund one, operator audit in same tx, cross-account and unknown actor denied, migrations fresh/rollback/reapply. |
| 02C | Fixture actor library complete, archived/withdrawn visibility, authorized signed R2 GET (15 minutes), unowned/retired/disabled denial, hash verification, approved 30-day renewable offline authorization proof, no WP dependency; local R2 test bucket only and no production auth bypass. Catalogue limits and applicable publishing-rights requirements remain explicit acceptance boundaries; no terminal rejection based solely on unapproved fixture limits. |
| 03 | Native OTP, verified one-time store claim and identity conflict handling, revoke/expiry/logout, event signature/replay, durable 202 + worker, retries/exhaustion/crash/repair, out-of-order refund, immutable mapping, guest/missing mapping handling, owner correction, reconciliation and observed delivery target. |
| 04–06 | Existing product acceptance, mobile physical-device offline tests, historical purchase reconciliation, staging/release/security and recovery gates. |

No merge recommendation without exact candidate diff/head, CI and authority reference verification. Report actual evidence and blockers. This file is a bootstrap plan, not a production code or runtime acceptance claim. Container used to author these files lacks Elixir/Mix/PostgreSQL/Docker; only script Bash syntax and document consistency can be checked here. The script does not implement production actions; implement them in the assigned vertical slices. No repository writes or infrastructure changes performed.

## 13. Authority references (checked 2026-12-13)

- Package releases: https://hex.pm/packages/ash ; https://hex.pm/packages/ash_postgres ; https://hex.pm/packages/phoenix ; https://hex.pm/packages/igniter ; https://hex.pm/packages/igniter_new ; https://hex.pm/packages/ash_authentication ; https://hex.pm/packages/ash_state_machine ; https://hex.pm/packages/ash_phoenix ; https://hex.pm/packages/ash_oban ; https://hex.pm/packages/oban
- Igniter generator: https://igniter-new.hexdocs.pm/Mix.Tasks.Igniter.New.html ; Phoenix flags: https://phoenix.hexdocs.pm/Mix.Tasks.Phx.New.html
- Ash generators: https://ash.hexdocs.pm/Mix.Tasks.Ash.Gen.Resource.html ; https://ash.hexdocs.pm/Mix.Tasks.Ash.Gen.Domain.html ; https://ash.hexdocs.pm/Mix.Tasks.Ash.Codegen.html
- AshPostgres DSL: https://ash-postgres.hexdocs.pm/dsl-ashpostgres-datalayer.html ; migration workflow: https://ash-postgres.hexdocs.pm/migrations-and-tasks.html
- AshAuthentication installer: https://ash-authentication.hexdocs.pm/Mix.Tasks.AshAuthentication.Install.html ; tokens/refresh limitation: https://ash-authentication.hexdocs.pm/tokens.html ; token resource: https://ash-authentication.hexdocs.pm/dsl-ashauthentication-tokenresource.html ; strategy: https://ash-authentication.hexdocs.pm/custom-strategy.html ; bearer helpers: https://ash-authentication.hexdocs.pm/AshAuthentication.Plug.Helpers.html
- State machine: https://ash-state-machine.hexdocs.pm/getting-started-with-ash-state-machine.html (including stale non-atomic transitions)
- AshOban: https://ash-oban.hexdocs.pm/getting-started-with-ash-oban.html ; https://ash-oban.hexdocs.pm/triggers-and-scheduled-actions.html
- AshPhoenix: https://ash-phoenix.hexdocs.pm/readme.html
- R2: https://developers.cloudflare.com/r2/api/s3/presigned-urls/ ; WooCommerce: https://developer.woocommerce.com/docs/features/orders/high-performance-order-storage/ ; Action Scheduler: https://actionscheduler.org/api/
