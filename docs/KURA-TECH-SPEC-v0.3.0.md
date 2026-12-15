# Kura — Technical Specification

| Field | Value |
|---|---|
| Document | KURA-TECH-001 |
| Version | 0.3.0 |
| Date | 2026-12-13 |
| Repository | [Carpe-Diem-Media/Kura](https://github.com/Carpe-Diem-Media/Kura) |
| Supersedes | KURA-TECH-001 v0.2.0 |
| Status | Draft for implementation approval; based on accepted KURA-00 direction |
| Companion | [KURA-PROD-001 — Product Specification](KURA-PRODUCT-SPEC-v0.3.0.md) |
| Backend implementation companion | [KURA-BOOT-001 — Bootstrap Specification](KURA-BACKEND-BOOTSTRAP-v0.3.0.md) |

## 1. Architecture and constraints

Build a small modular monolith. WordPress/WooCommerce owns commercial facts; Kura owns reader authentication and the projection of effective digital access; R2 stores private immutable files; Flutter maintains the local library and reads downloaded content. No service calls WordPress to render an already synchronized library or open an authorized local file.

```mermaid
flowchart LR
    WP[WordPress + WooCommerce\nCommerce, orders, administration]
    API[Phoenix + Ash\nReader API]
    DB[(PostgreSQL)]
    R2[(Private Cloudflare R2)]
    APP[Flutter Android / iOS]
    LOCAL[(SQLite + protected local files)]
    WP <-->|Signed commerce integration| API
    API --- DB
    API -->|Scoped S3 operations| R2
    APP <-->|Authenticated REST| API
    R2 -->|Presigned GET| APP
    APP --- LOCAL
```

One app, one backend deployment, one PostgreSQL database, one WordPress plugin. One PostgreSQL-backed Oban instance; no Redis requirement, Kubernetes, separate broker, microservices, event sourcing, GraphQL, custom CDN, custom DRM, separate admin frontend or speculative extension points. Keep concerns separated by a few ordinary modules, not layers of abstract interfaces.

### 1.1 Technology choices

| Layer | Baseline / candidate |
|---|---|
| Backend | Current stable compatible Elixir/Phoenix, Ash 3.x, AshPostgres, AshAuthentication, AshStateMachine, AshPhoenix and AshOban (Oban OSS). Use native framework tools as specified in KURA-BOOT-001. |
| Database | Supported PostgreSQL release; transactions, uniqueness constraints and ordinary indexes. |
| HTTP | Phoenix JSON endpoints; explicit bounded requests and structured errors. |
| WordPress | Small custom plugin, WooCommerce CRUD/HPOS-compatible APIs, Action Scheduler. |
| Storage | R2 Standard private bucket, S3-compatible API and server-generated SigV4 presigned URLs. |
| App | Current stable Flutter/Dart, SQLite (`sqflite` or one equivalent), OS secure credential storage, one HTTP client. |
| EPUB/PDF | `flutter_readium` first candidate; `flureadium` fallback; `pdfrx` only if PDF support fails acceptance. |
| MP3 | `just_audio` with `just_audio_background` and one player; add complexity only for a demonstrated limitation. |
| Protection | OS app-private storage and file protection baseline; evaluate vetted additional encryption against licensing and reader compatibility. |

Pin exact tested dependencies in lockfiles. Do not blindly install a package merely because it advertises a format. Resolve the current stable mutually compatible Elixir, OTP, Phoenix, Ash, AshPostgres and Igniter versions at bootstrap, record the tested toolchain, and commit `mix.lock`. Do not hard-code a stale documentation version as the dependency baseline. The package/build compatibility and minimum OS versions remain KURA-01 gates.

## 2. Domain and persistence

Use UUIDv7 for new internal entity primary keys (native PostgreSQL `uuid`), UTC microsecond timestamps, foreign keys, transactional writes and ordinary typed fields. Use explicit PostgreSQL bigint storage for WordPress identifiers, file sizes and order revisions; verify generated SQL column types and positive/nonnegative bounds as applicable. Restrict destructive foreign-key cascades on ownership and integration history. Keep WordPress IDs namespaced by an immutable source-site identifier. No need for public order references, a tenancy framework or a custom identifier protocol. A source-site namespace prevents collisions even if the current deployment uses only one store.

### 2.1 Implementation baseline: three domains, original resources and Login

The detailed field inventory, identities, checks, lifecycle/action catalogue and scaffold commands are in [KURA-BOOT-001 v0.3.0](KURA-BACKEND-BOOTSTRAP-v0.3.0.md). This replaces the previous eight-resource candidate. No additional scopes or tables without a demonstrated need.

| Domain | Resource / table | Responsibility |
|---|---|---|
| `Kura.Accounts` | `User` / `users` | Existing reader UUID, active/disabled status, optional unique source-site and WordPress ID pair, separate imported contact. |
| `Kura.Accounts` | `Login` | Unique email, nullable unique user_id until OTP verification links the login. |
| `Kura.Accounts` | `Token` / `tokens` | AshAuthentication-managed token metadata/revocation; no duplicate Session for the fixed-expiry candidate. |
| `Kura.Library` | `Publication` / `publications` | Editorial metadata, draft/published/archived. |
| `Kura.Library` | `PublicationScope` / `publication_scopes` | Stable immutable rights key and format, unique publication + key. |
| `Kura.Library` | `PublicationFile` / `publication_files` | Immutable versioned R2 object, verification, current availability; FK to scope. |
| `Kura.Library` | `Entitlement` / `entitlements` | User + scope + immutable source grant; operator block and revocation. |
| `Kura.Library` | `EntitlementChange` / `entitlement_changes` | Narrow append-only grant/revoke/restore/owner correction audit. |
| `Kura.Integrations` | `ProductMapping` / `product_mappings` | Exact WooCommerce product/variation to scope; bundles as rows. |
| `Kura.Integrations` | `MappingRevision` / `mapping_revisions` | Immutable approval and recovery history for the complete offer, including withdrawals. |
| `Kura.Integrations` | `OrderSync` / `order_syncs` | Unique source order, serialized canonical read and last applied snapshot. |
| `Kura.Integrations` | `IntegrationEvent` / `integration_events` | Durable receipt, hash, status, retries, replay reference. |

Oban owns its generated job tables; AshAuthentication owns Token's generated metadata/identifiers. Custom resources use UUIDv7. `PublicationScope` makes stable rights a real foreign-key target: files, entitlements and mappings reference `scope_id`; publication ID and format are derived. Enforce unique object key, `(scope_id, version)` and at most one available file per scope (partial unique index); atomic retirement/replacement. The library is a query of effective grants, not a separate table. Import paid historical grants with original source identity, never migration-specific source kind.

### 2.2 Ownership invariants

1. Effective access to a scope exists only if the user is active and at least one corresponding grant is active.
2. A grant's source is immutable. Its owner is immutable in ordinary synchronization. An exceptional verified ownership correction may update the existing grant in a dedicated audited transaction (record prior/new owner and reason, invalidate former access, preserve the same source uniqueness); never silently move ownership.
3. A paid order grant is uniquely identified by `(source_site, source_kind, source_ref, scope_id)`; canonical source references encode order and item IDs. The scope FK identifies publication and format. User ID is excluded from source uniqueness. Manual/free grant source IDs are independently unique. Use a DB unique constraint, not just application checks.
4. Duplicate grants from separate legitimate purchases are allowed; the library groups by publication and merges effective scopes.
5. Revoking a purchase cannot revoke another independent valid grant. Refunds and cancellations affect the relevant source only.
6. A format not covered by the grant is never included as downloadable. A guessed file UUID is not authorization.
7. Archive is not revocation. Retiring a file requires an accessible replacement for entitled customers or explicit reviewed withdrawal; never silently destroy their last accessible copy.
8. Capture the sold scope mapping for each order line at purchase/qualification time. Changes to catalogue mappings must not retroactively change existing purchases; historical mapping requires reviewed migration evidence.

Indexes: `(user_id, status, scope_id)` on entitlements, scope/version on files, source order reference for reconciliation, framework token lookup and event uniqueness. See KURA-BOOT-001 for full DB constraints. No general search service; search the cached small library locally.

### 2.3 Repository and backend layout

```text
Kura/
├── README.md
├── AGENTS.md
├── docs/
├── app/                       # Flutter; KURA-01 laboratory first
├── backend/                   # One Mix/OTP application (:kura)
│   ├── config/
│   ├── lib/
│   │   ├── kura/
│   │   │   ├── application.ex
│   │   │   ├── repo.ex        # Kura.Repo / AshPostgres.Repo
│   │   │   ├── accounts.ex
│   │   │   ├── accounts/
│   │   │   ├── library.ex
│   │   │   ├── library/
│   │   │   ├── integrations.ex
│   │   │   ├── integrations/
│   │   │   └── storage/r2.ex
│   │   └── kura_web/         # KuraWeb; plugs, JSON controllers, router
│   ├── priv/repo/migrations/
│   ├── priv/resource_snapshots/  # use actual generated/configured path
│   ├── test/
│   ├── mix.exs
│   └── mix.lock
└── wordpress-plugin/          # KURA-03
```

Use `Kura` / `KuraWeb` module names, `:kura` OTP app, and a single `Kura.Repo`. Suggested plugin slug: `kura-reader`. Keep existing WordPress identifiers and existing mobile app signing/package identifiers separate from the brand; confirm store continuity before selecting new identifiers. Do not assume that a Kura public API hostname has been registered. Populate directories only in their assigned phases.

### 2.4 Igniter bootstrap and migration workflow (KURA-02)

Use the companion [KURA-BOOT-001](KURA-BACKEND-BOOTSTRAP-v0.3.0.md) and `kura-bootstrap-v0.3.0.sh` for exact phased installer/resource commands, dependency versions, action/policy design, migration review and CI. The script is a scaffold only; no runtime acceptance. Install AshAuthentication without password/magic-link strategies, AshStateMachine, AshPhoenix and AshOban with OSS Oban. The generator produces a single API-only Phoenix app with one AshPostgres Repo. Do not run Phoenix context generators in parallel. Ash named actions, validations, changes, state-machine transitions, policies, calculations and explicit transactions hold business rules; Phoenix controllers/plugs handle HTTP and trusted actor establishment. Ordinary Elixir adapters handle WordPress/R2 I/O. No generic public CRUD or broad authorization bypass.

- KURA-02A: foundation, dependencies, Accounts User/Token installer output, domains, repo, supervision, health, CI; no unreviewed migrations.
- KURA-02B: finish Accounts and Library resources, state machines, actions, constraints and tests.
- KURA-02C: real fixture access and R2 proof, no production auth bypass.
- KURA-03: integration resources, native reader authentication and verified store claim, purchase flow, durable Oban processing, retries, reconciliation, admin and staging proof.

Use `mix ash.codegen <name> --dry-run`, review, generate, commit migrations/snapshots, then `mix ash.create` and `mix ash.migrate` on explicitly local DB. Oban installer owns framework migrations; no duplicate schema. Run `mix ash.codegen --check` in CI, fresh PostgreSQL migration, reversible rollback/reapply on disposable DB, format/compile/tests, database enforcement and authorization. `--dev` only on disposable DB. The complete migration procedure and SQL acceptance requirements are in KURA-BOOT-001.

## 3. State transitions and guards

AshStateMachine declares transitions on User, Publication, PublicationFile, Entitlement, ProductMapping and IntegrationEvent; it does not replace atomic guards or policies. KURA-BOOT-001 contains the full server action/transition/guard/side-effect catalogue, including atomic file replacement, entitlement audit and stale update handling. Token lifecycle is framework-issued/valid → expired or revoked (terminal); never resurrect a token. Scope and audit records are immutable, OrderSync records synchronization rather than a workflow. File rejected/retired and event applied/rejected/exhausted are terminal; explicit account/grant restoration is audited. Event retry is owned by Oban after durable receipt. Use the following local download lifecycle independently of the backend state machines.

| Entity | Transition | Guard | Side effect / terminal behaviour |
|---|---|---|---|
| Download | Not downloaded → Queued → Downloading | Signed-in local account, current online authorization, sufficient space | Create private partial file; show progress. |
| Download | Downloading → Paused / Failed | User pause, network interruption, expired URL or error | Keep safe partial data if resumable; no read access. |
| Download | Paused / Failed → Queued | Retry permitted and account/entitlement still valid | Renew URL; validate version/offset before resume. |
| Download | Downloading → Verifying → Ready | Complete bytes, matching expected hash, protection applied, still authorized | Atomic finalization; register local file. |
| Download | Verifying → Failed | Integrity/protection check fails | Delete invalid data; no Ready record. |
| Download | Ready → Locked | Offline authorization expired or local session/account inaccessible | Deny opening; stop active reader if access expires; retain protected bytes for renewal if appropriate. |
| Download | Locked → Ready | Valid renewed authorization, same account, matching verified file | Unlock without unnecessary re-download. |
| Download | Any → Removed | User deletion, sign-out cleanup, confirmed effective revocation or missing/corrupt file cleanup | Cancel work, close readers, delete file and relevant temporary data. Terminal for this download; fresh download creates new attempt. |

If an operation spans file storage and SQLite, use idempotent recovery on restart: a file is not considered Ready unless both the verified final file and its matching record exist. No orphaned partial file is openable. Audio/reader session states may use the chosen engine's existing lifecycle; the application must serialize open/close, release resources and stop on access loss or account switch.

## 4. Authentication and authorization

### 4.1 Native reader authentication and store claims

KURA-03A-R adopts AshAuthentication 5.0.0-rc.22 native OTP on `Login`. Login email is unique; its unique `user_id` may remain null until verification. Keep the existing User UUID and Token resource. A User may have one optional, unique `(source_site, wp_user_id)` pair; imported contact information is separate from Login and never authenticates by email match. WordPress/WooCommerce owns commerce only. Do not synchronize passwords or sessions.

Use six-digit codes valid for five minutes, at most five verification attempts and three sends per 15 minutes. Only the latest code is valid. Use isolated test/dev email delivery only for local proof and HTTPS for transport. `POST /v1/auth/otp/request` accepts `{email}`; `POST /v1/auth/otp/verify` accepts `{email, otp}`, optional `recover: true` to revoke all existing sessions, and optional `store_claim`. An authenticated email change uses `POST /v1/auth/email/request` with `{email: new}` and `POST /v1/auth/email/verify` with `{email: new, old_otp, otp}`; verify both mailboxes and revoke old sessions after success.

A store claim expires after 90 seconds and comes only from explicit confirmation by a signed-in store user and is bound to the intended login email. Kura redeems it once using a signed HTTPS `POST /wp-json/kura/v1/redeem` with `{code, email, time}`. The store validates the signature, freshness, binding and one-time use before returning its site and WordPress ID. Serialize linking and enforce uniqueness. Attach an unclaimed imported User UUID to a fresh verified Login, or attach an unlinked native User UUID to an unused store identity. Two distinct existing UUIDs are a conflict for review; never merge them silently. A failed or ambiguous claim never grants access.

Issue a 14-day revocable bearer through the existing Token resource. Store it in OS secure storage. Logout revokes the presented token; recovery, email change and Kura account disable revoke all subject tokens. Require an active subject, valid signature, expiry, stored matching token and reader purpose on every private request. Apply authorization to every publication/file ID. Integration and admin endpoints use distinct scoped service credentials. No refresh endpoint or production activation is authorized by this decision. Online expiry does not revoke ownership or a valid offline authorization.

### 4.2 Offline authorization

Approved MVP policy (owner decision 2026-12-13): server issues a per-account, per-installation signed library authorization snapshot with issuance time, expiry 30 days after issuance, effective scope IDs and file/version identifiers. Renew online only after successful authorization against current effective rights. A single signed snapshot is sufficient; no separate license server. Verify signature using a vetted library and embedded trusted public key; store snapshot privately with the local account. Retain prior valid snapshot on transient sync failures. The app verifies binding, scope, expiry and file integrity before opening offline. The installation identifier must be securely generated and persisted locally, not a hardware fingerprint. Prevent obvious clock rollback (persist last trusted server time; do not extend expiry when clock moves backward); robust offline time enforcement against compromised devices is not guaranteed.

**Approved policy and remaining evidence:** permanent purchases remain owned unless legitimately revoked. Expired offline authorization locks access until online renewal; it does not revoke ownership. Baseline protection is OS-protected app-private storage, account isolation, secure credentials and integrity checks, subject to publishing rights. Additional encryption or certified DRM is a release requirement only where rights require it. Clock anomaly UX, actual device protection and catalogue bounds still require evidence; this is not certified DRM. Confirmed revocation must override any old local snapshot; stop ongoing playback/reading and invalidate affected scopes, without removing access supplied by another valid grant. The 14-day online bearer and offline authorization have separate expiry and revocation rules.

## 5. WordPress integration

### 5.1 Boundaries

One custom plugin provides verified store claims, purchase/refund change detection, authenticated canonical order/line snapshot API, product mapping and small admin screens. Use WooCommerce CRUD APIs, not direct post-table queries, so HPOS is supported. Checkout must never wait for a remote reader API call. WooCommerce owns checkout and financial operations. Kura restricts payment choices only for orders containing protected publications.

### 5.2 Payment and refund rules

Require the signed-in WooCommerce customer to own the order. Check the exact product or variation in classic cart validation and recheck the submitted order. Blocks checkout and Store API order payment share the POST order-update hook. Classic order payment checks the submitted method before WooCommerce invokes the gateway. Preserve the sold manifest across retries, withdrawal and product edits. An ordinary order remains ordinary. A single protected line excludes guest checkout, manual EFT, BACS and all unapproved methods from the whole order.

Only processing or completed orders with positive totals, a registered owner and verified settlement qualify. Pending, on-hold, failed, cancelled and zero-total orders cannot grant access. The gateway may verify a bank payment automatically. A redirect, editable note, transaction ID or generic completion hook cannot establish settlement. Paid digital items need not wait for physical fulfillment. Historical guests and manual EFT orders require migration review.

#### Gateway source inventory and evidence

The isolated WooCommerce 11.3.1 installation has no commercial gateways. Read-only local source copies identified PayFast 1.7.6 and Paystack 5.9.0. The following vendor versions define the reviewed contracts. Confirm the installed build and merchant configuration separately before activation.

| Gateway and method | Evidence used by the isolated integration | Refund and dispute limits |
| --- | --- | --- |
| [WooCommerce Payfast Gateway](https://wordpress.org/plugins/woocommerce-payfast-gateway/) 1.7.6 and 1.7.11, `payfast` | The plugin validates the [ITN](https://developers.payfast.co.za/docs) signature and provider response, checks the order key and amount, and records the transaction, fee and net. At its validated completion hook require COMPLETE, configured merchant, original order ID, number and key, matching provider transaction and exact gross ZAR total. Save a keyed receipt bound to the site, order, owner, merchant, transaction and total. A later canonical read recomputes it. | The reviewed completion hook supplies no general dispute or refund authority. Reconcile confirmed WooCommerce refunds and review provider disputes separately. |
| [Paystack WooCommerce Payment Gateway](https://wordpress.org/plugins/woo-paystack/) 5.9.0, `paystack` | The plugin saves order-prefixed references and handles successful charges. Its private verifier leaves no independently verifiable receipt. In the canonical read use [Verify Transaction](https://paystack.com/docs/payments/verify-payments/) with the merchant's test key. Require a successful test transaction with the exact stored WooCommerce transaction reference, order prefix, currency and minor-unit total. Custom IDs `paystack-one` through `paystack-five` are outside the approved configuration. | The plugin supports refund requests. [Paystack events](https://paystack.com/docs/payments/webhooks/) distinguish refunds and disputes. A reversed transaction cannot authorize delivery. A success webhook alone does not reconcile a dispute. |
| [Payflex Payment Gateway](https://wordpress.org/plugins/payflex-payment-gateway/) 2.8.0, `payflex` | The plugin retains the provider order ID and environment. Use its [merchant authorization](https://docs.payflex.co.za/docs/merchant-api) and [Order read](https://docs.payflex.co.za/docs/order). Require Approved, matching provider ID, WooCommerce order number and total. The documented response omits currency. Require a confirmed ZAR-only digital merchant and reject conflicting currency. | Status callbacks prompt a read. The API supports refunds and optional refund notifications. Approval concerns the merchant order, independently of consumer instalments. Do not infer chargeback resolution from approval. |

**PayFast interruption and activation gate (MG-03HC-01).** In `class-wc-gateway-payfast.php`, 1.7.6 calls `payment_complete` at line 956 and fires `woocommerce_payfast_handle_itn_payment_complete` at 984. Version 1.7.11 does so at 1315 and 1343. Both skip that handler on completed-order retries (774 and 1068 respectively). Neither exposes an earlier verified completion hook with the required evidence. The isolated receipt path covers uninterrupted completion only.

Defer automatic recovery and commercial PayFast activation. When a completed protected order lacks a valid receipt, the signed snapshot keeps `settled=false`. The integration screen flags the order for merchant review even if the backend status request fails. Duplicate delivery and reconciliation cannot supply the missing proof. Confirmed refunds still travel with their original lines. Never reconstruct a receipt from paid status, transaction ID, notes, fee/net fields or callback input.

Before activation, demonstrate durable verified capture before completion or an authorized merchant-side lookup covering every enabled PayFast method. Match successful capture to the merchant, original order, transaction, exact gross amount and currency. Reject contradictory or reversed records. The [PayFast API](https://developers.payfast.co.za/api) documents a card transaction query and merchant transaction history. A card-only lookup cannot cover all methods, and no merchant history access is authorized here. Prove recovery under interruption, retry and refund before lifting the gate.

Payflex 2.8.0 checks product type, merchant exclusions, categories and cart limits. Its product check accepted a simple virtual PDF with synthetic settings. This does not confirm merchant eligibility. The plugin declares WooCommerce testing through 9.9.4. Leave `KURA_PAYFLEX_DIGITAL_ZAR_CLIENT_ID` unset until the provider confirms digital delivery and ZAR scope for the exact UAT client and the owner authorizes sandbox use. Only the matching development client and UAT endpoint qualify.

All gateway reads remain inside the existing fixture-gated signed snapshot. Checkout makes no Kura verification request. Provider outages defer verification through existing retries. Confirmed refunds can still be processed during an outage. Contradictory evidence prevents new grants. Route chargebacks and ambiguous reversals to operator review using provider records. There is no automatic chargeback feed. Before commercial activation, verify how each deployed gateway delivers dispute and refund changes and reconcile them against original WooCommerce items. No Kura path initiates a financial transaction.

Use refund line items and explicit scope rules. Full order refund revokes all related grants; full line refund revokes that line's grants. Ambiguous partial refunds go to operator review and follow the approved policy, rather than infer loss of an entire publication from a currency amount. Preserve other valid grants. No email-only guest claims; require the existing approved verified claim flow or audited operator action.

### 5.3 Reliable event processing — durable receipt + canonical read

WordPress Action Scheduler owns outbound delivery/retries and missed-hook scans. Kura's PostgreSQL-backed Oban/AshOban owns accepted event processing/retry/reconciliation. This explicitly supersedes v0.2's synchronous apply-before-acknowledgement protocol; no callback to WordPress during its outbound request is necessary.

1. Capture immutable sold scope IDs on the order line, queue a durable signed HTTPS notification with stable event ID and payload hash, timestamp/HMAC-SHA256 over the exact agreed raw message. Bound request, validate signature in constant time, reject stale/malformed messages; retries keep ID/hash and re-sign with fresh time.
2. Persist unique receipt and enqueue job atomically (or prove durable repair before acknowledgement). Return 202 for accepted pending receipt; duplicate same hash returns current receipt; conflicting ID/hash returns 409 without mutating the original. A receipt is not evidence of access. WordPress delivery retry ends at durable acceptance; staff can inspect processing state.
3. One worker path applies the event through Ash actions. Serialize the same order **before** fetching the current authoritative snapshot using `OrderSync` row/lock, with bounded lock/HTTP/transaction time and low queue concurrency. No global lock; no competing snapshots serialized only on write. Validate payment, refunds, sold mapping and owner; unavailable/partial snapshot is not an empty order. Apply source-specific grants, audit, order metadata and applied status atomically; no stale restore, owner reassignment or override clearing by ordinary sync.
4. Oban retries bounded transient failures; persist failure separately from rolled-back grant transaction. Exhaustion/permanent rejection is visible and terminal; approved replay creates new linked event. Use bounded pending-receipt repair without resetting retry budget or scheduling terminal records; verify job insertion/retry/cancellation/discard behavior. Reconciliation invokes the same apply path with new event IDs. Source-side monotonic revision is an alternative only if verified necessary; timestamps alone are insufficient.

See KURA-BOOT-001 for job configuration, actor policies, lifecycle and failure tests. The normal purchase visibility target remains unchanged; measure queue and apply lag rather than treating HTTP 202 as success.

#### 03C fixture contract

Send at most 2 KiB of UTF-8 JSON to the event route. Use one of these bodies. Generate a UUID once and persist the exact bytes before delivery.

```jsonl
{"event_id":"018f772b-341e-7b91-b862-2cf1b97de036","source_site":"fixture","type":"order.changed","wp_order_id":42}
{"event_id":"018f772b-341e-7b91-b862-2cf1b97de037","source_site":"fixture","type":"account.changed","wp_user_id":17}
```

Require the configured site and a positive signed 64-bit subject ID. Reject duplicate keys, extra fields and mixed subjects. Send a fresh decimal Unix second in `X-Kura-Time` and lowercase hex HMAC-SHA256 of `event.` followed by the timestamp, a period and the raw bytes in `X-Kura-Signature`. Allow 300 seconds of clock skew. Hash only the body for deduplication. Acknowledge with 202 or 200 and the matching event ID, body SHA-256 and durable receipt status. Keep unconfirmed deliveries visible after retry exhaustion.

Use a separate authenticated HTTPS read credential for canonical snapshots. Neither key may serve claim redemption, mapping or reader requests. Require explicit completeness and matching site, type and subject. An order read identifies the owner, settlement and refund evidence, line count and every line with its original ID, product, variation, quantity and recorded revision and scopes. Only the isolated test adapter may attest synthetic settlement. Store account contact data is not reader authentication or authority to revoke Kura sessions. Purchase notifications cannot reactivate a disabled Kura user.

Account snapshots carry a site-scoped store ID, contact email, display name, access, monotonic security revision and last explicit reactivation revision. Reject stale or contradictory state. A store restriction blocks new claims and grant delivery until a newer canonical account event proves reactivation. It does not disable the Kura reader, reset a login or revoke an existing grant. A confirmed refund still applies. Record unknown readers without enrolling them. Under the store identity lock, check prior account receipts against a fresh canonical snapshot before first enrollment. Never copy passwords, sessions, addresses or payment credentials.

WordPress saves immutable notification bytes in its prefixed `kura_events` table. Action Scheduler claims deliveries for up to six attempts. Hourly repair revisits up to 100 orders, 100 relevant readers and 100 pending deliveries per pass. It compares change markers and reschedules missing deliveries. The canonical read posts the typed message to `/wp-json/kura/v1/snapshot` with the same signing scheme and the separate `snapshot.` purpose and key. For purchases, require exact manifest membership and multiplicity, unique line IDs, historical scope equality and unchanged owner and line evidence on later applications. A rebuilt identity after application requires review.

Production events and identity redemption remain disabled. The synthetic settlement marker applies only to the isolated no-gateway fixture. Named gateways require the evidence in section 5.2. WC Order Test supplies no settlement authority.

Commercial activation requires a trusted site-scoped account source, authenticated canonical reads, durable monotonic security revisions on credential, restriction and session changes, explicit reactivation history and missed-event reconciliation. Bind one-time ownership claims to the signed-in account and current security revision. Native email verification remains independent. Preserve existing reader IDs and reject conflicting ownership. Payment verification cannot replace these account checks.

#### KURA-03D refunds and repair

The canonical read and change marker include WooCommerce refund IDs, parent IDs, currency, decimal order and refund amounts, payment confirmation and counted refund items. Each item carries its ID, type, original item reference, signed quantity, total and tax. WooCommerce 11.3.1 records the original item in `_refunded_item_id`. A manually recorded refund can lack gateway confirmation. Only isolated fixtures may attest synthetic confirmation.

A confirmed refund record with a matching order, refunded status and exact cumulative order total reverses the order. Otherwise complete cumulative returned quantities identify individual lines. A zero-quantity product entry must carry a negative total or tax. It contributes to the confirmed amount and returns no units. Keep uncertain lines under review while applying independently confirmed reversals. Inconsistent, unconfirmed or unattributed partial evidence requires review. Preserve existing rights on uncertain lines and withhold new delivery during review. A rejected receipt can record a review alongside confirmed line reversals in the same transaction. A missing order or incomplete snapshot cannot revoke access.

Keep the original sold hash on OrderSync. Record any verified replacement owner hash separately. Retain confirmed item IDs even if no grant existed. Disappearing refund evidence requires review. Ordinary synchronization cannot restore a revoked grant. Restoration requires an original reader order item ID, a current settled, paid, refund-free snapshot, matching sold lines and an active verified owner. Restore only the selected line’s revoked grants and blocks. Ownership correction requires the same evidence for the new registered owner and preserves blocks.

If the selected line was withheld before delivery, release only its hold and enqueue a new receipt in the same locked transaction. Record the operator, item, reason and correlation on the recovery receipt. Leave terminal receipts unchanged. The purchase worker fetches current evidence again and handles enrollment and delivery through the ordinary purchase actions. Other holds stay under review. A renewed refund prevents the grant.

WordPress advances by 50 orders per 100-order page and revisits known orders that lose sold metadata. The existing repair job schedules up to 20 known orders due for review after one day, skipping pending work and unresolved terminal failures. Each observation uses the normal durable receipt path. Staff with `kura_manage_integration` can inspect, reconcile, replay or correct one order. Require a nonce and a separate operator signature. Record the actor, operation, reason, correlation, affected records and outcome. A missing response leaves the local outcome unconfirmed.

Kura owns reader disable and session revocation. Store password and session changes do not synchronize to Kura.

### 5.4 Administration

Use a native WordPress admin menu with a narrowly scoped capability and CSRF nonce checks. The plugin is a UI to the reader API for publication records, mappings, grants and integration status; avoid maintaining two editable authoritative publication catalogues. Admin actions include create/edit publication, upload/verify file, publish/archive, map exact WooCommerce product/variation scopes, inspect failed sync, retry/reconcile and grant/revoke with reason. No arbitrary R2 object path or URL from a customer is trusted. Log operator, action, affected IDs, reason and timestamp. No unreviewed changes to orders or payments.

#### KURA-03B approval and submission

Kura Connect checks the mapping capability, offer-specific nonce and WooCommerce product relationships. It signs the exact JSON body of `POST /v1/staff/offer` with HMAC-SHA256 in `X-Kura-Mapping`. The dedicated key authenticates the configured shop and its staff assertion. Kura checks the site and a 60-second timestamp window, then scopes the operator to inspection, replacement or checkout confirmation. A reader token cannot authorize either action.

Kura serializes changes per site, product and variation. Replacement requires the current base revision, a reason and the complete set of published scopes. One transaction changes the rows and appends the next revision with its operator, timestamp and sorted scope IDs. An empty set withdraws the offer. Revision zero means no approval.

Staff with product edit access and `kura_manage_mappings` set **Deliver through Kura** (`_kura_delivery=yes`) on the simple product or exact variation. Require Virtual, Downloadable off and an empty WooCommerce file list at approval, on product edits and for new sales. Use **Kura publications** for private R2 files and **Kura scopes** for the approved set. The product editor reads the publication and format labels from the staff API. Checkout uses local evidence only. A variation never inherits its parent's mapping.

Checkout uses the last complete revision written to the local InnoDB row for that exact offer. The local write makes the revision effective. A delayed older response cannot replace it. A timeout leaves the previous local bundle effective, or an unconfirmed marker for a first attempt. Compare revisions and retry from Kura's approved set. Remove the publication’s scopes from each affected offer before archival. WordPress reads back the complete local revision and scope set after writing, then signs a confirmation for that exact offer. Kura serializes confirmation with replacement and rejects stale revisions or mismatched sets. The admin screen shows a pending withdrawal and allows retry even if both revisions match. Retry reads the approved set again and repeats the local check. Checkout never waits for confirmation.

Archival locks the same publication row as mapping approval and checks for active mappings or unconfirmed removals across all offers. Either blocks the transition and identifies an affected product and variation. Confirmation clears only inactive rows of the matching offer. Reactivation clears prior confirmation. Archival preserves submitted snapshots and existing rights.

WooCommerce 11.3.1 classic checkout creates or resumes an order in `includes/class-wc-checkout.php` (419–446, 497–536) before payment (1604). Mark new orders at `woocommerce_checkout_create_order` and capture on `woocommerce_checkout_order_created`. Blocks prepares the draft in `src/StoreApi/Routes/V1/Checkout.php` (842–906), moves it to pending and fires `woocommerce_store_api_checkout_order_processed` before payment (719–755). Only a draft prepared in the same request qualifies for first capture. `CheckoutOrder.php` (204–216) also fires the processed action for existing orders.

The private line metadata records site, order, product, variation, quantity, revision, state and sold scope IDs. Quantity does not multiply rights. An order copy preserves the submitted set when WooCommerce rebuilds lines (classic resume or `OrderController::update_line_items_from_cart`). Only matching product, variation and quantity sets can reuse it. Never consult current mappings to fill historical gaps. A simple product or variation with neither delivery intent nor a local mapping record is non-reader, regardless of shipping or download settings. WooCommerce retains control of its permissions. Declared or previously mapped offers need a compatible product and a nonempty approved local revision for new sales. Missing, unreadable, unconfirmed or withdrawn Kura offers require review. Unsupported products, conflicting evidence and manual, REST or older orders without capture cannot authorize access. Capture never interrupts payment.

## 6. API contract — minimum surface

The following routes are proposed names for KURA-02/03, not a requirement for an API-generation framework. Use JSON, HTTPS, explicit error codes and a request correlation ID. Private responses use `Cache-Control: no-store`; do not let public Cloudflare caching serve one user's library to another. Never expose WooCommerce credentials or permanent object URLs.

| Method and path | Actor | Responsibility |
|---|---|---|
| POST /v1/staff/offer | Signed WordPress operator | Inspect, replace or confirm the local revision of one exact offer. |
| `POST /v1/auth/otp/request` | Native app | Request OTP with `{email}`. |
| `POST /v1/auth/otp/verify` | Native app | Verify `{email, otp}` with optional `recover` and `store_claim`. |
| `POST /v1/auth/email/request` | User session | Request change to `{email: new}`. |
| `POST /v1/auth/email/verify` | User session | Verify `{email: new, old_otp, otp}`; revoke old sessions. |
| `POST /v1/auth/logout` | User session | Revoke session; local logout proceeds even if offline. |
| `GET /v1/library` | User session | Complete effective library + signed offline authorization; no order history or R2 URLs. |
| `POST /v1/files/{file_id}/download` | User session | Check active entitlement and file availability; return short-lived GET URL and integrity metadata. |
| `POST /v1/integrations/woocommerce/events` | WordPress service | Signed order or store-account notification; durable receipt and queued canonical application. HTTP 202 is receipt only. |
| `GET /health/live`, `GET /health/ready` | Monitoring | Minimal process/readiness indicators, no secrets or customer data. |

Add only the minimal admin endpoints required by the WordPress admin UI (publication/file/mapping/grant commands, event diagnostics, replay). WordPress exposes narrowly scoped signed internal order snapshot and one-time claim redemption endpoints. Avoid a generic arbitrary remote query endpoint.

KURA-04A fixture contract

- The OTP verification response includes `account_id` from the verified Kura user, `access_token`, `token_type` (Bearer) and `expires_at` from the 14-day bearer. Times are Unix seconds.
- Send one `X-Kura-Installation` header containing the 43-character unpadded base64url installation identifier. A missing or malformed header returns 400. Phoenix derives the actor from the bearer. The server signs the result of one consistent library read. Missing fixture signing material returns 503.
- The JSON response contains `complete: true`, `publications` and `offline_authorization`. The latter holds standard base64 `payload` and `signature`. Verify Ed25519 against the exact decoded payload bytes with the build's pinned public key, then parse the UTF-8 JSON. It contains `sub` (account ID), `installation`, `iat`, `exp` (iat + 2,592,000) and `catalogue`. The catalogue must equal the complete response after removing the proof. Each scope carries its stable ID, key, format, availability and either a null file or the file ID, version, SHA-256, MIME type and byte length. See [public test vectors](../app/test/offline.json).
- SQLite keys the verified response and last observed time by account and a random local enrollment ID held with the secure session. Reauthentication within an uninterrupted enrollment preserves this ID. A new enrollment cannot reuse an earlier signed cache. Reverify before displaying cached titles. Lock on rollback or expiry. A verified replacement can renew access. A locally expired bearer requires native OTP sign-in for sync and leaves valid offline rights intact. An explicit API denial during a valid session clears local access. Logout locks access immediately and attempts remote revocation once. Logout and confirmed denial record pending cleanup in SQLite before deleting the secure session and catalogue. Clear the marker only after both operations succeed. Retry incomplete cleanup before restoring access. If SQLite cannot record the marker, still remove the secure session. If neither store can persist changes, report incomplete sign-out and require retry before closing. Offline logout leaves the server token subject to its original expiry.

For initial catalogue sizes prefer a single complete library snapshot. A successful empty complete snapshot is authoritative; an incomplete response, timeout, malformed signature or failed page is not. If measured size later requires pagination, implement a consistent snapshot token and apply only when the full result is received. Do not build delta synchronization prematurely.

Download response: `file_id`, version, `url`, `expires_at`, byte length and SHA-256. A URL is a bearer capability for that object and method, not one-time or device-bound. Approved MVP lifetime 15 minutes (900 seconds); reauthorize for expiry or reconnect. Do not return storage credentials. Status codes: 401 invalid session, 403 forbidden (or consistent non-enumerating 404), 409 conflict when applicable, 429 throttled, 503 transient dependency failure. Do not reveal another account's ownership in error messages.

## 7. Cloudflare R2

- Use private Standard storage, separate production/non-production buckets or equivalent strict isolation. Disable public `r2.dev` and public custom-domain access for originals. Public covers may use a separately approved public origin; no private file URL as cover.
- Store immutable keys such as `publications/{publication_uuid}/{scope}/{version}/{file_uuid}.epub`; never overwrite a published version in place. Keep metadata in PostgreSQL and content in R2, not in WooCommerce order records or mobile bundles.
- The backend generates presigned GETs using a scoped read credential; upload/admin operations use separately scoped write privileges. Credentials reside in deployment secrets. R2 presigned URLs use the R2 S3 API domain, not a custom domain. Do not introduce Workers simply to proxy downloads.
- Admin upload may use a short-lived presigned PUT to a predetermined private key; verify actual object size, type, SHA-256 and validity before marking Available. Compute/verify hash from trusted bytes; do not use multipart ETag as SHA-256 or trust an unverified client-provided hash. Enforce size and format bounds from the KURA-01 catalogue inventory, and reject unsafe EPUB archives (path traversal, oversized expansion, malformed manifests). Use existing parsers safely; no hand-written unzip pipeline.
- Direct downloads require TLS. Range/resume must be tested on R2 and on the chosen HTTP client; only append if version and response range match expected offset, otherwise restart. Do not log URLs, signature query strings or credentials. A previously issued URL may remain usable until expiry even after revocation; mitigate with short TTL and avoid distribution outside the app.
- R2 Standard has no internet egress fee; storage and operations are billed under current pricing/free allowances. Recheck rate and jurisdiction requirements before provisioning. No separate CDN infrastructure initially.
- Preserve recoverable publication originals or backups independent of the live bucket, plus a mapping/hash manifest; R2 is distribution storage, not the sole backup. Establish restore tests before release.

## 8. Flutter implementation

Home / Tuis, Library / Biblioteek and Profile / Profiel share the verified library. Library and Profile open Kura storage / Kura-berging. Use the [offline terms in Product §4](KURA-PRODUCT-SPEC-v0.3.0.md#4-experience-specification) for actions, errors and accessibility labels. Keep download states internal. Expired access locks copies. Only a successfully verified and committed catalogue can confirm a removed scope.

PostgreSQL owns `Publication.cover_url`. Staff may enter a URL, select a Media Library image or explicitly choose a WooCommerce offer mapped to this publication. Never infer a product from mapping order. Flutter reads signed metadata and caches public artwork separately from protected files. Accept only the configured HTTPS origin without credentials, query, fragment or redirects. Use a local placeholder when artwork is unavailable. No WordPress API or storefront lookup during app startup or rendering.

### 8.1 Small module layout

```text
app/lib/
  app/             # Shell, theme, localization, routing
  auth/            # Native OTP, session, secure credentials
  library/         # Cached catalog, sync, filters, details
  downloads/       # Download coordinator, protected storage, verification
  readers/         # EPUB, PDF and audio adapters; position persistence
  data/            # SQLite and HTTP client
  settings/        # Profile, language, support, logout
```

Use one simple state management approach already familiar to the team. Widgets do not make arbitrary commerce requests; a library repository owns synchronization and cache. Prefer straightforward typed models, clearly labelled functions/comments around tricky invariants, and avoid duplicate repository/service layers for trivial operations. One app-wide audio player and one reader-session coordinator are sufficient.

### 8.2 Local storage

SQLite stores account-scoped library entries and file metadata, authorization snapshot references, download state, verified local path/version and format-specific positions. Use composite uniqueness or separate account databases; never share unscoped query results. A reading position records stable file/version plus EPUB locator, PDF page/offset or MP3 milliseconds. Save on meaningful position changes (debounced), pause/close and app lifecycle boundaries. Persist often enough to survive process death; do not rely solely on dispose. Positions are local only in v1. On file version change, use supported locator migration or a clear fallback; never silently apply unrelated positions.

- Display cached data immediately after local account context is available.
- Trigger one coalesced refresh at launch/foreground/manual refresh; bound HTTP timeout and retry. Keep prior snapshot on transport, authorization-refresh or server failure. An explicit verified session/account denial locks access; it is not an empty library response.
- Validate a complete response and signed authorization, then atomically replace the account's effective catalog; reconcile downloaded entries against newly confirmed effective access. Discard stale in-flight responses after logout/account switch via an account/session generation guard.
- Store files under private app-controlled paths, never public Downloads, external sharing locations or a user-supplied path. Exclude files and secrets from cloud backup/device transfer; verify actual Android/iOS settings. Use suitable iOS file protection that still permits approved lock-screen audio after first unlock; validate rather than assume.
- Additional authenticated encryption, if needed, must use a reviewed library and device-protected keys. Large PDF/audio seeking cannot require loading an entire file into RAM. Prefer supported random access or a tightly controlled private temporary representation; prevent exported/plaintext leftovers, remove temporary data on close/crash recovery. Do not create a home-grown AES container, hardcode keys or introduce a public local file server. Any loopback reader dependency must be bound locally and tested for unauthorized access.
- File download writes a partial file, verifies bytes/hash using bounded memory, applies required protection, then atomically finalizes. Handle disk space, cancellation, concurrent duplicate downloads, app restart and cleanup. V1 does not require a sophisticated OS background download service; persist progress and recover after interruptions. Audio background playback is required, distinct from background downloading.
- On logout/account switch, immediately block old readers, cancel/stop work, clear credentials/snapshot and delete or irreversibly isolate local private data. Offline logout cannot promise server revocation until a connection is available; do not keep usable credentials simply to retry logout. Document bounded server-session expiry and any best-effort revocation mechanism. No other account may read the old data during asynchronous cleanup.

### 8.3 Reader laboratory (KURA-01)

Begin with legally authorized real fixtures, including a representative reflowable EPUB, the actual Bible EPUB/navigation assets if relevant, a complex/large PDF, and a long MP3. Include corrupted and truncated fixtures. Test Android and iOS physical devices, not just simulators. No backend or production credentials in this phase.

| Capability | Evidence |
|---|---|
| EPUB/PDF package | Successful builds on both platforms; actual format rendering, contents, navigation, fonts/themes, locator/page restoration, accessibility basics. |
| Audio | Long MP3, seek, speed, background/lock-screen playback, interruptions, Bluetooth, resume and resource cleanup. |
| Protection | Private file locations, backup exclusion, unauthorized access tests; evaluate additional encryption compatibility and memory use. |
| Lifecycle | Rapid open/close, app killed, reopen, offline restart, corrupt file, low space and account-context isolation with lab fixtures. |
| Performance | Cold/warm open times and peak memory on agreed devices with fixture metadata; no full-file memory allocation for large assets. |
| Compatibility | Inventory legacy custom Bible navigation, bookmarks and other essential functionality; test the selected package against required features. |

Select one reader package after evidence, retain a separate PDF engine only if justified. Report limitations, exact tested dependency versions and device/OS versions. Do not start the backend while required core reader capability is unproven or silently deferred.

### 8.4 Universal publication navigation (owner decision, 13 December 2026)

Use one recursive contents view. Each node has an edition-local ID, a label, optional typed destination and children. A parent can open its destination independently of expanding its children. Prefer Readium’s EPUB navigation document or NCX, then the reading order. Use PDF outline destinations and bounded pages. MP3 chapters require actual metadata or a verified timestamp index. Keep seeking available without chapters.

A structured index maps source book, chapter and verse labels to exact destinations in that edition. Use aliases only when documented by the source. Validate supplemental data against file ID, version, SHA-256 and native destinations before use. Ignore missing or invalid indexes and retain ordinary navigation. Keep lookup offline and positions scoped to the enrollment and edition. No WordPress calls, separate Bible engine or chapter and verse resources. P-13 still requires the authorized NNT edition and indexes or explicit owner deferral.

## 9. Security and operational minimum

| Risk | Control |
|---|---|
| User ID substitution / IDOR | Actor from verified session, per-file effective-grant authorization, negative cross-account tests. |
| Credential leakage | Server secrets only, token hashes at rest, secure mobile storage, HTTPS, logs redacted. |
| Forged or duplicate purchase events | Signed raw body, timestamp, event uniqueness, canonical order read, serialized apply and atomic result. |
| Old purchase restores access | Re-evaluate current source under order serialization; refund/source invariants. |
| Local file sharing | App-private storage, OS protection, backup exclusions, account isolation, no export; documented threat limits. |
| Malicious publication | Trusted uploader capability, file limits, archive/parser validation, disable unnecessary reader script/network privileges and unsafe navigation. |
| Abuse | Rate-limit OTP, integration and download-authorization endpoints using existing platform/proxy or lightweight service controls; do not add Redis solely for this. |
| Cache/data leak | Private no-store API responses, separate environments, sanitized logs, no public library cache. |
| Data loss | Automated PostgreSQL backups, R2 originals/manifest backup, restoration drill; WordPress integration configuration backed up. |

Deploy the Phoenix service as a single release/container or ordinary service on existing suitable infrastructure; no orchestration platform required. Separate staging/production secrets, DBs and R2 resources. Run explicit database migrations and verify rollback compatibility. Use TLS, secret rotation, health checks and basic service monitoring. Track library latency/errors, synchronization lag, retry/exhausted counts, and download-authorization errors without logging tokens, full signed URLs or customer reading history. Staff must be able to locate a failure by request/event/order reference. Define backup retention and alert ownership before production; do not invent numeric SLOs beyond the accepted performance targets without evidence.

The existing BookKart security issues warrant an independent remediation task immediately: inventory deployed WooCommerce keys and permissions, rotate/retire exposed credentials safely, assess stored passwords and shared encryption keys, and investigate any actual compromise. Do not assume that replacement alone remediates past exposure. No production secrets or changes are authorized by this spec.

## 10. Migration and release

KURA-05 includes native activation and external store identity. Run repeatable, idempotent dry runs before any activation. A verified one-time claim binds the store identity to the intended verified login as described in section 4.1. Preserve existing User UUIDs, original source purchase keys, refund history and independent grants. Record identity conflicts, guests, missing mappings, uncertain refunds and failed claims as explicit exceptions; never infer ownership from contact email or silently merge users. Reconcile source counts and effective rights, including changes during the import window, and review every unexplained difference and the rollback plan. No migration or production activation is authorized here.

1. Inventory installed WordPress sites/plugins, legacy purchase and free-content rules, product/variation IDs, guest orders, manual grants, refund history, file formats/versions and existing store app identifiers. Identify the authoritative source for each.
2. Create a reviewed mapping from historical product/line scope to publications/files; copy originals to private R2, hash and verify them; avoid putting legacy public URLs into the new API.
3. Dry-run idempotent import using the same source grant keys and eligibility logic; produce counts by eligible, imported, revoked, guest-unresolved, unmapped and failed. Compare effective grants to independently calculated expected access. No guesswork on ambiguous orders or identity.
4. Enable incremental synchronization in staging, then approved production cutover; reconcile changes during the import window with overlapping scans. Retain old reader path until compatibility, security and migration are accepted. Do not mutate legacy orders to make migration easier.
5. Verify existing Android application ID/signing and iOS bundle ID/team/listing continuity. If feasible, release as an update; preserve old downloads/progress only if safe and compatible. Otherwise explain reauthentication/re-download and approved migration limitations. Do not reuse insecure legacy encryption keys.
6. Release with staged rollout, support runbook and a tested rollback plan. Rollback must not lose purchase grants or reintroduce known exposed credentials. Validate app store policies, privacy disclosures and account-deletion handling at submission. No in-app purchasing links in v1.

### 10.1 Historical purchase inventory (KURA-05A)

Source review covers [voelgoed_bookkart at 987054b](https://github.com/Carpe-Diem-Media/voelgoed_bookkart/tree/987054b7f8a960a017dfad84f9e27180133fd409).
These observations describe the client at that revision. No installed store, customer records or device data were inspected.

| Legacy evidence | What it establishes |
| --- | --- |
| `lib/screens/dashboard/dashboard_repository.dart`, `lib/utils/order_status.dart` | The purchased list pages through IQONIC `woocommerce/get-customer-orders?parent=0&…&view=library`, keeps processing/completed orders and flattens their lines. On-hold EFT can clear the cart. Neither cart state nor library visibility proves settlement. |
| `lib/models/dashboard/book_purchase_model.dart`, `lib/screens/cart/model/order_model.dart` | Orders expose ID, customer_id, status, payment method and transaction fields. Lines expose id, order_id, product_id, variation_id, quantity and totals. Confirm original IDs and registered ownership with the source WooCommerce site. A display number, transaction ID or client payment flag cannot establish ownership. |
| `book_description_repository.dart`, `paid_book_response.dart`, `download_model.dart`, `button_download_file_component.dart` | IQONIC `woocommerce/get-book-downloads` returns download id, name and file. The client recognizes EPUB, PDF and MP3 filenames. A download list, product flag or available format cannot establish which edition, format or bundle a line bought. |
| `book_data_model.dart`, `free_book_list_screen.dart`, `database_helper.dart` | The free predicate checks zero price, sale price and regular price. The free screen queries local SQLite `downloaded_book_table` by user. Neither proves a permanent free grant. No authoritative manual grant ledger, historical free policy or reversal feed was established. |
| Order models and library filter | A refunded status falls outside the purchased list. The client does not establish complete refund history, partial quantities, chargebacks or reversal allocation. Require verified original order and refund records, including line links and payment confirmation. |

The repository does not establish an authoritative historical export, a settlement verifier, complete store identity history or a sold-format ledger. Obtain owner-reviewed source contracts for each store and period, including manual adjustments, refunds and gaps in coverage. Do not build an adapter from client responses.

#### Synthetic comparison

Run the [offline example](../README.md#historical-purchase-dry-run). `Kura.Integrations.HistoricalPurchases.reconcile/4` takes orders, users, entitlements and explicit OrderSync evidence for the same inventory window. The executable example in `backend/test/historical_purchases_test.exs` defines the normalized shapes. These are synthetic assertions supplied by the fixture, never verification of external evidence.

1. Supply one complete snapshot per source site and original WooCommerce order, its registered WordPress user ID and matching account access, status, paid and settled flags, payment classification, line count, lines and complete refund evidence. Only `:verified` models independently verified settlement. Manual EFT and unknown evidence stay unresolved. `Apply.eligible?/2` checks active access, processing/completed status and both flags. `Refunds.classify/2` checks the positive order total and complete refund breakdown, including payment confirmation, currency, amounts and quantities. A full confirmed refund covers the order. Complete returned quantities cover individual lines. Unallocated or partial reversals hold affected outstanding rights for review.
2. Each original item has a positive ID, product, variation (zero for simple products), quantity and line-specific historical evidence. `{:reviewed, product, variation, scope_ids}` models an approved sale-time decision for this line. Require distinct canonical scope UUIDs and exact offer agreement. Use the immutable sold revision or separately reviewed historical evidence. The current ProductMapping cannot fill a gap. Only an explicit `:non_reader` excludes ordinary merchandise. Quantity never multiplies rights.
3. Supply synthetic User projections with UUID, source site, WordPress user ID, status and store restriction. Require one unambiguous existing UUID per site/customer and one identity per UUID. Unmatched users need review. A comparison neither verifies a login nor claims a store account. Keep the verified one-time claim and guest support procedure in §4.1.
4. Supply synthetic Entitlement projections with source kind, site, original order/item IDs, user and scope UUIDs, active/revoked status and operator block. The purchase key corresponds to GrantChange's `order:<id>:item:<id>` plus site, kind and scope. Free and manual grants remain independent. An active purchase elsewhere cannot conceal a missing or refunded line.
5. Pass `{:complete, order_syncs}` with synthetic OrderSync projections containing `source_site`, `wp_order_id` and `withheld_items` (original item IDs). Use `{:complete, []}` only for a known empty inventory. For missing or partial evidence, pass `:unavailable`. The comparison returns `{:error, :hold_evidence_unavailable}` instead of certifying rights.

A confirmed refund can precede the first grant. A matching current refund stays `refunded`. Otherwise the exact held site/order/item requires review even if a grant is active. It contributes neither eligible nor missing rights. Other items and independent orders retain their own results. Only the audited recovery procedure in §5.3 can release a hold.

The report sorts by site, order and item. `source_lines` counts input lines before grouping. `counts` counts distinct rows by status, including target-only records. `eligible` counts commercially eligible lines with resolved ownership, including those with protected target differences. A bundle counts once. Inspect its sorted scope lists for individual rights. `exceptions` counts reason codes, so one line can contribute several differences.

| Result or reason | Disposition |
| --- | --- |
| `represented`, `missing_entitlement` | Exact active scope set or missing scopes. Missing rights are findings only. |
| `withheld_item`, `unmatched_hold` | Investigate a persistent hold without a confirmed current refund or a target hold without a source line. |
| `revoked`, `operator_block`, `unexpected_scope`, `unexpected_grant`, `target_only` | Preserve restrictions and investigate extra or unmatched purchase evidence. Never restore or remove grants here. |
| `refunded`, `active_after_refund`, `ambiguous_refund` | Record confirmed reversals separately. Investigate active grants after a refund and incomplete refund proof. |
| `guest`, `manual_eft`, `unverified_settlement`, `restricted_account`, `unmatched_identity`, `identity_conflict` | Require verified ownership, account or settlement review. Never join by email or merge UUIDs. |
| `missing_historical_mapping`, `ambiguous_ownership`, `invalid_line`, `incomplete_order` | Recover the original manifest and approved scope evidence. |
| `duplicate_source`, `contradictory_source` | Repeated order or item records count once per key and cannot qualify. Resolve the conflict at source and rerun. |

A row reports the first blocking source decision, then all scope differences if comparison is possible. Resolve exceptions and rerun until every difference is explained. No report authorizes a grant.

#### Reader and release continuity

- `bookmark_repository.dart` reads IQONIC wishlist products. Android FolioReader's `BookmarkTable.java` stores book ID and read locator. `HighLightTable.java` stores book/page IDs, range, content, note and UUID. These local tables do not establish account ownership, iOS parity or an export contract.
- `epub_reader_locator_service.dart` saves a locator under `LastPage_<bookId>`. PDF saves a page under `PAGE_NUMBER + bookId` and restores using the download ID. Confirm those keys agree on device. The audio player streams position and supports seeking. Durable MP3 resume was not established. Preserve existing local data in place pending owner decisions on consent, account isolation, edition/version matching, locator compatibility and fallback. Do not copy private annotations or promise cross-device sync.
- Keep the NNT v0.3 navigation and reference-index JSON assets paired with the exact approved EPUB. `bible_navigation_service.dart` loads by manifest and `bible_reader_coordinator.dart` opens selected hrefs and resumes a locator on cancellation. Verify book, chapter, verse and return navigation against the approved edition before reuse.
- Android `android/app/build.gradle` declares `co.za.voelgoed.media`. iOS Runner in `ios/Runner.xcodeproj/project.pbxproj` declares `com.iqonic.booksto`. Verify shipped listings, signing control, team and update compatibility independently. The owner must decide update versus reinstall and any re-download or progress loss. Never import passwords, tokens, legacy keys or payment credentials.

Actual migration and cutover require KURA-04 acceptance, KURA-14 security disposition, approved source and rights mappings, verified file versions, exception resolution, overlapping change reconciliation, tested rollback and explicit owner authorization.

## 11. Test and acceptance matrix

| ID | Scenario | Required result |
|---|---|---|
| T-01 | Paid digital item; unpaid/EFT/failed item; mixed physical/digital order | Only verified eligible scopes granted; digital access not blocked by unrelated fulfillment. |
| T-02 | Same event concurrent delivery; same item in repeated snapshots; lost acknowledgement | Exactly one source grant per scope; stable successful result. |
| T-03 | Refund followed by delayed payment notification; correction/restoration | Current canonical state wins; audited restoration only when verified. |
| T-04 | Two purchases of same title; refund one | Remaining grant preserves access; no duplicate visual title. |
| T-05 | EPUB-only purchase, separately sold MP3, bundle, mapping edited later | Exact sold scope enforced; historical rights unchanged. |
| T-06 | Failed event, scheduler downtime, reconciliation overlap, unmapped/guest order | Retry/reconcile without missing or duplicate grants; ambiguous cases visible and not guessed. |
| T-07 | Forged signature, replay, invalid or expired OTP and claim, token expiry/revocation, IDOR | Denied; no unauthorized mutation or URL. |
| T-08 | Cached library offline, server 500/timeout, malformed response, complete empty success | Preserve valid cache on failures; apply only authoritative complete success. |
| T-09 | Cross-account switch during refresh/download/playback; logout offline | Old session cannot update new cache or expose old file; local access stops immediately. |
| T-10 | R2 expired URL, bad hash, wrong range/version, disk full, kill during finalization | Recover safely; never open incomplete/unverified file. |
| T-11 | Offline reboot, authorization expiry, clock rollback, refund on next sync | Enforce approved policy; no false revocation on network error; confirmed denial stops access. |
| T-12 | EPUB/PDF/MP3 fixtures, background audio, position persistence | Real-device evidence; no unbounded large-file memory allocation. |
| T-13 | Archive/retire/replace publication version | Existing ownership preserved or reviewed withdrawal; no dangling entitlement. |
| T-14 | Migration rerun, historical reconciliation, backups/restore, rollback | No unexplained eligible purchase loss; reproducible counts and verified recovery. |
| T-15 | Cache/open/sync/purchase latency | Meets product P-01–P-04 targets in agreed benchmark conditions, or documented blocking variance. |

Use unit tests for state/eligibility decisions, integration tests with real PostgreSQL for transactions/constraints, WordPress staging tests with installed WooCommerce/payment gateways, Flutter widget/integration tests for cache/account isolation, and physical device QA for reader behavior. Minimal CI: formatting/lint, tests and reproducible builds for the changed component; add full platform build evidence before release. Before each merge recommendation independently verify exact diff/head, required CI and relevant authority references; report actual run evidence, not an agent's claimed pass.

## 12. Delivery and decision gates

| Phase | Technical boundary |
|---|---|
| KURA-01 | Standalone lab only; selected engines, real fixture proof, device/OS baseline, protected storage feasibility, legacy feature inventory. |
| KURA-02 | A: scaffold Phoenix/Ash/Repo/CI; B: core resource definitions and migrations; C: authorized library and R2 download proof; finalize scope/version and offline policy. |
| KURA-03 | Small plugin, native OTP and verified store claims, paid/refund events, retries/reconciliation, admin UI; staging E2E and account ownership proof. |
| KURA-04 | Flutter integrated local-first library, protected downloads, localized polished UI, account/session isolation and performance. |
| KURA-05 | Idempotent migration, dry-run evidence, source reconciliation and store continuity. |
| KURA-06 | Security and recovery tests, release builds, privacy/store checks and controlled deployment. |

Keep each slice bounded. Record unrelated findings separately instead of expanding a slice. Architecture decisions not yet approved: canonical order synchronization details (revision alternative only if justified), exact package versions, minimum OS, additional protection required by publishing rights, clock anomaly UX, catalogue size/format limits, historical mappings, partial refund semantics, hosting target, backup retention and store listing continuity. Retry budget/backoff and signed snapshot implementation remain subject to validation; no infrastructure or production data has been changed.

## 13. Revision and repository handling

- Owner policy amendment, 2026-12-13 (v0.3.0 baseline): approved §4.2 offline authorization and protection policy and §6 15-minute signed GET lifetime. Independent implementation/device/provider proof and publishing-rights decisions remain required.
- v0.3.0: native Ash extensions, ten-resource baseline (Token replaces Session candidate; immutable scope FK and narrow audit added), Ash-owned business rules, durable async receipt via Oban and fixed bearer versus rotating refresh decision gate. Detailed commands, constraints and acceptance in KURA-BOOT-001. No runtime validation or repository mutation.
- v0.2.0: Kura product/repository naming; document and phase identifiers changed from `VR-*` to `KURA-*` one-for-one. Added three-domain/eight-resource candidate, UUIDv7 conventions, native Igniter scaffolding, migration/CI checks and bounded backend slices. The canonical-read purchase synchronization was the default; v0.3.0 retains canonical reads but changes receipt/processing semantics.
- The repository metadata reports public visibility and size 0. These specifications have not been committed. Confirm intended visibility and sanitize internal security findings, secrets, licensed publication fixtures and customer data before any public commit.
- Kura branding does not authorize renaming existing mobile app identifiers, changing WordPress identity namespaces, provisioning domains, or adding multi-tenancy. No implementation/runtime acceptance is claimed.

## 14. Verified technical references

Public documentation checked 2026-12-13; verify again when pinning dependencies or preparing release.

- [Ash documentation](https://ash.hexdocs.pm/) — current framework and integrations.
- [Igniter project generator](https://igniter-new.hexdocs.pm/Mix.Tasks.Igniter.New.html), [Phoenix project generator](https://phx-new.hexdocs.pm/Mix.Tasks.Phx.New.html), [Ash generators](https://ash.hexdocs.pm/generators.html), [AshPostgres migrations](https://ash-postgres.hexdocs.pm/migrations-and-tasks.html) — bootstrap and schema workflows; verify installed task flags.
- [Cloudflare R2 presigned URLs](https://developers.cloudflare.com/r2/api/s3/presigned-urls/) — S3 endpoint and temporary object authorization.
- [R2 upload objects](https://developers.cloudflare.com/r2/objects/upload-objects/) and [storage classes](https://developers.cloudflare.com/r2/buckets/storage-classes/) — upload and Standard storage behavior.
- [R2 pricing](https://developers.cloudflare.com/r2/pricing/) — current storage/operations and egress policy.
- [WooCommerce HPOS](https://developer.woocommerce.com/docs/features/orders/high-performance-order-storage/), [order queries](https://developer.woocommerce.com/docs/features/orders/wc-get-orders/) and [payment gateway API](https://developer.woocommerce.com/docs/features/payments/payment-gateway-api/) — order authority, CRUD and payment completion.
- [Action Scheduler API](https://actionscheduler.org/api/) — native job scheduling.
- [flutter_readium](https://pub.dev/packages/flutter_readium), [flureadium](https://pub.dev/packages/flureadium), [pdfrx](https://pub.dev/packages/pdfrx) (fallback candidate), [just_audio](https://pub.dev/packages/just_audio), [just_audio_background](https://pub.dev/packages/just_audio_background) — candidate libraries; runtime compatibility remains unproven.
- [Android app-specific storage](https://developer.android.com/training/data-storage/app-specific), [Android backup rules](https://developer.android.com/identity/data/autobackup), [Apple file protection](https://developer.apple.com/documentation/uikit/encrypting-your-app-s-files) — OS-level baseline; validate actual configuration.
- [Apple App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) and [Google Play consumption-only guidance](https://support.google.com/googleplay/android-developer/answer/10281818?hl=en) — release policy.

The previous source review inspected selected files in the private [BookKart repository](https://github.com/Carpe-Diem-Media/voelgoed_bookkart), including `lib/screens/dashboard/dashboard_repository.dart`, `lib/screens/liberary/component/purchase_book_list.dart`, `lib/network/network_utils.dart`, `lib/store/app_store.dart`, `lib/utils/database_helper.dart`, `lib/screens/bookView/view/audio_book_player_screen.dart` and `android/app/src/main/kotlin/com/iqonic/bookkart_flutter/FileEncryptionUtils.kt`. These findings do not establish deployed behavior or live root cause. No code, CI, runtime or migration acceptance is claimed by this specification.
