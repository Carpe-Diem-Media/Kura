<img src="app/assets/brand/kura-logo-horizontal.svg" alt="Kura" width="300">

# Kura

Kura is the Elixir API for a Flutter publication reader. Phoenix serves HTTP, Ash owns the domain actions and policies, and AshPostgres stores data in PostgreSQL. Kura signs readers in with a native email code. Kura Connect verifies explicit store ownership claims and delivers signed WooCommerce purchase and refund notifications. Production activation remains separate.

The [Flutter app](app/README.md) has two entry points. Run `flutter run` from `app/` for the fixture library with [protected offline downloads](app/README.md#protected-downloads) or `flutter run -t lib/lab.dart` for the standalone reader lab.

## Prerequisites

Kura requires Elixir 1.18 or later in the 1.x series. The foundation was built with Elixir and Mix 1.19.3, Erlang/OTP 28.1.1, Hex 2.6.0, Rebar3 3.28.0 and PostgreSQL 18.6. Use PostgreSQL 18 for the UUID checks. The original generators were phx_new 1.8.18 and igniter_new 0.5.35. Install the build tools, a C compiler, DevCore, Python 3.10+ on Linux, Poppler (pdfinfo) and FFmpeg (ffprobe). Ubuntu packages for file validation are `python3 poppler-utils ffmpeg`. [mix.lock](backend/mix.lock) pins the dependency set.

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

Development reads literal unquoted `KEY=value` lines from `~/.config/kura/.env` (directory mode 0700, file mode 0600). See [.env.example](.env.example). Process variables take precedence. The application reads `SECRET_KEY_BASE`, `TOKEN_SIGNING_SECRET`, `WORDPRESS_SITE_ID` and the four R2 settings below. Missing development keys use ephemeral random values. An unset site disables store integration. Never source the file or put DevCore passwords in it.

Tests use synthetic settings. Production requires injected `DATABASE_URL`, `PHX_HOST` and both secrets. Production email delivery and store integration are disabled.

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

Hosted TEST runs the populated account upgrade before the full suite. It migrates through `20261213200148`, seeds synthetic readers and grants in the SQL sandbox, then runs the native login migrations with `mix test --only store_upgrade test/sync_apply_test.exs`. The sandbox discards those changes. Do not roll back a shared database to run this test.

The upgrade moves a legacy disable to `store_disabled` only when the security revision, timestamps and an applied pre-pivot account receipt for the same site and user support it. It preserves the original timestamp in `legacy_store_disabled_at`. The warning counts unresolved restrictions. Review disabled store-linked users without a login against the source records before activation. They remain disabled until reviewed.

## Bootstrap history

The [script](docs/kura-bootstrap-v0.3.0.sh) generates each phase once. Do not rerun foundation in this checkout. Install generator archives separately before a fresh bootstrap. Igniter handles dependency installation and accepts the reviewed installer prompts with `--yes`. Req has no dedicated installer task.

KURA-02A can proceed alongside KURA-01. Complete both before the library phase. Reserve integration for KURA-03 after library and R2 verification.

## Authentication dependency review

MG-03 ([CVE-2026-117656](https://osv.dev/vulnerability/EEF-CVE-2026-117656)) is resolved by AshAuthentication 5.0.0-rc.22 and Assent 0.4.0. The Apple callback fix shipped in Assent 0.3.2. No exception is needed. Run `python3 tools/ci/hex_security_audit.py` from the root to audit the locked packages.

## Owned library and private downloads

`GET /v1/library` requires `X-Kura-Installation` (32 random bytes as unpadded base64url). It returns a complete snapshot grouped by publication and an Ed25519 signature over the account, installation, times and entire catalogue. Validate both before replacing the account’s SQLite row. A successful empty array clears prior rights. Keep the last valid snapshot on failed reads. An unavailable scope has no downloadable file. `POST /v1/files/:id/download` checks the exact current version and returns `file_id`, version, MIME type, byte count, SHA-256, URL and expiry. Both endpoints require a stored reader bearer and an active account. Phoenix derives the customer from the token. Neither endpoint accepts identity from HTTP parameters or calls WordPress.

For an approved private development bucket, set `R2_ENDPOINT` to the HTTPS account endpoint without a trailing slash, `R2_BUCKET`, `R2_ACCESS_KEY_ID` and `R2_SECRET_ACCESS_KEY` in the private development file. Use bucket-scoped object read credentials and immutable keys. Never overwrite a verified object. The approved MVP lifetime for a signed GET is 15 minutes (900 seconds). Keep the default for normal downloads. For expiry checks, `R2_URL_TTL_SECONDS` accepts 1 through 900 seconds. Request a new URL through the authorized endpoint after expiry or reconnect. Anyone holding the URL can reuse it until expiry. Keep URLs out of logs. Tests use synthetic credentials and a local Req stub.

A system actor calls `Kura.Library.verify_object/2` before operator release. The verifier streams the object to a private temporary directory, checks the expected length and format, and hashes the bytes. Provider errors, parser failures without evidence of invalid content and provisional budget limits leave the file pending and unavailable for release. Confirmed invalid content is rejected. The fixture limits are 128 MiB per object, 4,096 EPUB entries, 32 MiB per entry, 256 MiB expanded, 200-fold compression and 1 MiB per parsed XML document, including XHTML and SVG spine items. The owner must approve catalogue limits and supported formats before production. The current EPUB proof accepts XHTML and SVG reading documents and resolves relative manifest references within the archive. Validation checks structure and decodability, without certifying full publication conformance.

For provider acceptance, use synthetic files in an explicitly authorized private test bucket. Check unsigned denial, verify the object, then compare a signed GET and two resumed 206 byte ranges with the original bytes and digest. Check denial after expiry. Record only sanitized results.

For an approved synthetic development setup, keep `KURA_OFFLINE_FIXTURE_SEED` (base64 of a random 32-byte Ed25519 seed) in the private Kura development file. Supply only its corresponding base64 public key to Flutter. TEST generates a fresh seed per run. Missing or invalid signing configuration returns 503. Production has no signing configuration. See the [fixture contract](docs/KURA-TECH-SPEC-v0.3.0.md#42-offline-authorization).

### Approved offline policy

The signed authorization binds an account and installation for 30 days. Renew online after checking current rights. Expiry locks offline access until renewal. Permanent purchases remain owned unless legitimately revoked. Keep a valid snapshot during transient failures. Once the device confirms loss of effective access, invalidate the affected scopes. Another active grant can preserve access. A disconnected device cannot receive immediate revocations.

The Flutter library verifies the Ed25519 proof on refresh and restart. Use synthetic fixtures until production sign-in and signing configuration are approved. Clock rollback must never extend authorization. Clock anomaly handling and physical-device protection still need validation.

The approved baseline requires OS-protected app-private storage, secure credentials, account isolation, integrity checks and no export. Verify protection on devices in KURA-04 and confirm any additional encryption or DRM required by publishing rights before release.

## Native reader sign-in

The locked AshAuthentication 5.0.0-rc.22 OTP strategy runs with Ash 3.42.1 and AshPostgres 2.16.0. Flutter sends the email and six-digit code to Kura over trusted HTTPS. Codes expire in five minutes, allow five attempts and stop working on resend. One address can receive three sends per 15-minute window. The stored reader bearer lasts 14 days. Recovery signs out all other sessions. Changing email requires the live session and a code at each address. Losing mailbox access requires support review.

The send limit applies to each normalized mailbox. It cannot stop a client from cycling through addresses. Before production activation, verify request limits across mailboxes at the proxy or service and set an overall sending budget. Production delivery remains disabled.

TEST sends only to the calling test process. For synthetic DEV testing, start the server with the command below and subscribe in that private IEx session before requesting a code. Use the normalized synthetic address for each mailbox. The development sender only delivers locally to subscribers. No HTTP inbox, real email provider or WordPress site is needed. Never log or share codes or tokens.

```sh
devcore-project run dev -- bash -c 'cd backend && iex -S mix phx.server'
```

```elixir
Phoenix.PubSub.subscribe(Kura.PubSub, "mailbox:reader@example.invalid")
```

### Controlled OTP email acceptance

Kura uses Req and the [Elastic Email transactional API v4](https://docs.elasticemail.com/docs/api-reference/v4/emails/send-transactional-email) over HTTPS with peer verification. The sender is fixed to `Kura by Voelgoed <no-reply@voelgoed.co.za>`. TEST always uses the test process or an isolated Req fixture. Production ignores the development settings.

1. Obtain separate approval for a real development send and each test mailbox. Confirm sender verification in Elastic Email and provision a server-only key with `SendHttp` permission.
2. Put `KURA_OTP_ELASTIC_KEY` and `KURA_OTP_RECIPIENTS` in `~/.config/kura/.env` (mode `0600`). List exact lowercase addresses separated by commas without spaces. Both addresses must be approved for an email change.
3. Only for that run, set `KURA_OTP_DELIVERY=elastic_email` in the DEV process environment and start the server through DevCore. Request one code. Confirm receipt with the approved tester and verify it in Kura. Record only the outcome. Stop the server and unset the switch before returning to local delivery.

A successful request means the provider accepted the message. Only verification signs the reader in. Missing settings, an unlisted recipient or a delivery error returns the same generic denial. Timeouts leave delivery uncertain. Do not reuse a message from a failed request. Request a fresh code or pair within the remaining budget. Each pair reserves one send per address before contacting Elastic Email, even if the first send fails. No automatic retries occur.

Use the latest local mailbox message for the sign-in screen. For automated proof, run the following from the root after the TEST migration. The first command covers OTP, revocation, recovery, email changes, linking, isolation, purchase and refund assignment. The second uses Docker with isolated WordPress 6.8.3, PHP 8.2 and MariaDB 10.11. It checks confirmation, credential and session invalidation, signed redemption and concurrent replay. The private pipe exercises REST dispatch without testing a public TLS endpoint.

```sh
devcore-project run test -- bash -c 'cd backend && mix test test/otp_sender_test.exs test/identity_test.exs test/sync_apply_test.exs'
devcore-project run test -- bash -c 'cd backend && mix run ../wordpress/tests/bridge.exs'
```

### Claim an existing store account

Only a separately approved development installation needs the plugin in `wordpress/kura-connect`. Activation creates the prefixed `kura_codes` table. Match WordPress `KURA_SITE` to Phoenix `WORDPRESS_SITE_ID`. Configure the same private `KURA_IDENTITY_KEY` (at least 32 random bytes, separate from other keys) and exact HTTPS `KURA_WP_ORIGIN` on both servers. The isolated fixture opt-in below enables this transport.

Sign in to Kura with your email and six-digit code. Choose **Connect Voelgoed purchases** on Home or in Profile. Check both addresses in the system browser and confirm only if both accounts belong to you. Return to Kura within 90 seconds, enter the new code sent to your Kura mailbox and confirm. The addresses can differ. You can cancel in Kura. If the app restarts or the attempt expires, start again. An existing connection needs no further action.

If a purchase already reserved a library, Kura can move the verified login only from an active, unlinked reader with no current or past rights or ownership to its active, eligible, unclaimed store reader. This requires explicit confirmation and both current proofs. The old reader is disabled and its sessions revoked. The store reader keeps its UUID, grants, refunds and audit history. Contact support for any conflicting ownership, restricted account or ambiguous identity. See [Technical §4.1](docs/KURA-TECH-SPEC-v0.3.0.md#41-native-reader-authentication-and-store-claims).

The fixture uses manual return to the app. Automatic return would require approved platform identifiers and verified HTTPS association files. No live association, production mail delivery or store activation is configured. [English](docs/kura-03j/confirm-150-en.png) and [Afrikaans](docs/kura-03j/confirm-150-af.png) show the confirmation screen at 150% text size.

## Choose delivery in WooCommerce

For a protected title, upload the files through **WooCommerce → Kura publications** and publish the verified formats. Never attach protected files to a WooCommerce product or upload them to the WordPress Media Library.

1. With product edit access and `kura_manage_mappings`, open **Product data → General** for a simple product or expand the exact variation. Select **Virtual**, clear **Downloadable** and enable **Deliver through Kura**. Use a separate offer if the product already has download files.
2. Save and publish the offer. Open **Manage Kura scopes**, select the publication and included formats, enter a reason and replace the complete bundle. Check the checkout revision and format list when you reopen the product. Repeat for each variation, including existing mapped offers that need delivery enabled.
3. To stop sales, withdraw the bundle in **Kura scopes** and confirm the revision. Missing, unconfirmed first approvals and withdrawn offers cannot be purchased. Keep these offers reserved for Kura.

Leave **Deliver through Kura** off for ordinary downloads, physical goods and other virtual products. Configure their files, shipping and fulfillment in WooCommerce as usual. Customers can buy all three alongside Kura titles in one order.

## KURA-03H-C WooCommerce order synchronization

Sign in as the order owner for protected purchases, including mixed carts and payment retries. The website controls payment methods. Kura reads WooCommerce orders and refunds without contacting payment providers.

A signed notification triggers an authenticated order read. Kura grants only the original sold scopes when WooCommerce reports a paid Processing or Completed order with a positive total, a verified active owner and no unresolved restrictions. Pending, On hold, Failed and Cancelled orders cannot grant access. Confirmed refunds revoke the affected purchase or line. Review ambiguous refunds and historical guest or manual EFT purchases. Reconciliation cannot restore revoked or withheld rights.

## KURA-03B offer mapping proof

Use the [WooCommerce 11.3.1 release](https://downloads.wordpress.org/plugin/woocommerce.11.3.1.zip) outside the checkout. The tested ZIP has SHA-256 `1502600c738840f7f9ebfa2f11e1aaff087221a5fc5a2006c51be2d874ae2a09`. Extract it and point the harness at the directory containing `woocommerce.php`.

```sh
KURA_WOO_DIR=/absolute/path/to/woocommerce bash wordpress/tests/run.sh woo
```

The fixture uses WordPress 7.2, PHP 8.5, MariaDB 10.11 and HPOS with compatibility sync off. It runs classic order creation and the Store API cart controller, dispatches the Blocks submission hooks and reloads WooCommerce records. It simulates the staff API response and never calls a gateway. Run the DevCore TEST checks above for the Phoenix signature and PostgreSQL tests.

For a separately approved installation, activation also creates the prefixed `kura_offers` table. Set a separate random `KURA_MAPPING_KEY` of at least 32 bytes on both servers and the HTTPS `KURA_API_ORIGIN` constant in WordPress. Only authorized staff should receive `kura_manage_mappings`. The plugin grants no capabilities on activation. Under WooCommerce → Kura scopes, load a published simple product with variation zero or an exact published variation and its published parent. Select the entire bundle and enter a reason. Compare the approved and checkout revisions after saving. If checkout is behind, reload and publish the approved revision again. Remove the title’s scopes from every affected offer before archival. If withdrawal remains pending even when revisions match, use “Publish approved revision again” to repeat the local check and signed confirmation. Archival stays blocked until Kura receives confirmation for every removal. See the [effective revision and review rules](docs/KURA-TECH-SPEC-v0.3.0.md#54-administration).

## KURA-03C and 03D synthetic delivery proof

Run `mix check` through the TEST wrapper above, then use the same extracted WooCommerce directory as 03B.

```sh
KURA_WOO_DIR=/absolute/path/to/woocommerce devcore-project run test -- bash -c 'cd backend && mix run ../wordpress/tests/delivery.exs'
```

The isolated HPOS fixture runs the 03B checks, persists an order notification and executes its Action Scheduler action. A private pipe carries the signed body into Phoenix, the receipt back to WordPress and the signed canonical read into WordPress REST. The test drains Oban manually and measures elapsed time from the synthetic order completion to reading both grants and audit records in the PostgreSQL sandbox. It excludes scheduler wait, real HTTP, payment processing and device refresh. The mixed order also checks native account and processing email links for the ordinary file and retains physical fulfillment. After disabling the fixture account, the test refunds the Kura line, verifies both grants are revoked and the ordinary download remains available, then refunds the balance. No gateway runs.

The isolated WooCommerce fixture exercises the Kura integration page with the `kura_manage_integration` capability and a separate random operator key. Load an order ID to inspect exhausted deliveries and the last 20 backend receipts. Reconcile requests a fresh read. Replay requires a terminal receipt ID and creates a linked receipt. Owner correction moves all grants on the order to the verified WordPress owner. For Restore, enter the original WooCommerce order item ID. After verification, Kura restores revoked grants and clears blocks only on that line. If the line was withheld before delivery, Kura queues a fresh receipt and rechecks eligibility before granting access. Record a reason for each change. Check the order and receipt history before repeating an unconfirmed action.

### KURA-03I customer synchronization

Run both the claim and delivery proofs above. The claim proof verifies a native WordPress login, a restriction and reinstatement, then enrolls the same store identity through Kura OTP. The delivery proof updates the WordPress contact, restricts and reinstates the buyer, and repairs a missed password hook. It checks the original reader and refund history in DevCore TEST. The fixture also creates a WooCommerce customer and checks session changes and deletion.

The plugin tracks claimed readers and buyers of protected items. It stores a local change fingerprint and revision history in the site’s prefixed `kura_accounts` table. Preserve this table across upgrades. Only the profile, eligibility and revision fields cross the account boundary. See [Technical §5.3](docs/KURA-TECH-SPEC-v0.3.0.md) for site policy requirements. Production redemption and delivery remain disabled.

#### Upgrade an isolated predecessor fixture

Pause fixture traffic and preserve its WordPress data before upgrading. On activation or the next initialization, version 2 imports only this fixture’s `_kura_reader` markers, including links without purchases. The first native observation advances the predecessor revision once. Repeating installation preserves native progress. Run the delivery proof above to exercise this transition.

Inspect `user_id` and `state` in the prefixed `kura_accounts` table. A `held` reader remains restricted until the store explicitly reports an access change for that ID and confirms eligibility. A `review` row cannot supply a snapshot. Compare the site and ID with the original fixture backup, Kura’s recorded revision and integration receipts. Restore only verified predecessor metadata for that ID in the isolated fixture. Repeat plugin activation and run the scheduled repair. Verify the same UUID, a newer revision and unchanged grant and refund history before resuming. If the source cannot establish the history, leave the row in review. Never lower Kura’s revision or import fixture metadata into production.

## KURA-03E publication administration

Open **WooCommerce → Kura publications** with the `kura_manage_publications` capability. The plugin grants no permissions. PostgreSQL holds the catalogue. Enter a reason for each change. Kura logs the operator, site, command, affected record, reason and time.

1. Create a draft and edit its metadata. Use an HTTPS public cover URL or leave it blank.
2. Add a permanent scope key and choose EPUB, PDF or MP3. Upload a file to register the next version. WordPress sends the file to the assigned private object and asks Kura to verify the stored bytes.
3. Retry verification for a pending version after a temporary failure. If the upload never completed or the file was rejected, upload a new version. Only verified versions can be released. Choose **Replace available file** to retire the current version and release its replacement together.
4. Publish after releasing a file. Before archiving, withdraw and confirm affected offers in **Kura scopes**. Archiving preserves existing rights. Republish when an available file exists.

For an approved development installation, match `KURA_SITE` to `WORDPRESS_SITE_ID` and set WordPress `KURA_API_ORIGIN` to the trusted HTTPS API origin. Configure a dedicated random `KURA_PUBLICATION_KEY` of at least 32 bytes on both servers. WordPress signs the exact JSON sent to `POST /v1/staff/publications`. The API checks the signature, site, staff ID and 60-second time window. Production publication administration stays disabled.

Actual DEV writes require separate approval. Only then configure bucket-scoped `R2_UPLOAD_ACCESS_KEY_ID` and `R2_UPLOAD_SECRET_ACCESS_KEY` on Phoenix, separate from the reader credentials. WordPress needs HTTPS access to the R2 S3 endpoint. Each five-minute PUT signature requires the exact byte count and `If-None-Match: *`. Keep signed URLs out of logs. PHP upload, POST, memory and timeout settings must accommodate the selected file. WordPress buffers the upload in memory and Kura caps files at 128 MiB.

Run the isolated WooCommerce command under KURA-03B for the screen, nonce and simulated upload tests. Run the signed API tests with synthetic storage from the repository root.

```sh
devcore-project run test -- bash -c 'cd backend && mix test test/publication_controller_test.exs test/library_test.exs'
```

## KURA-03F entitlement administration

For development, use the site and HTTPS origin above. Configure a separate random `KURA_ENTITLEMENT_KEY` of at least 32 bytes on both servers. The plugin grants no capabilities. WordPress hides this menu in production and Phoenix loads the key only in development or isolated tests.

Open **WooCommerce → Kura entitlements** with `kura_manage_entitlements`. Enter an exact reader UUID or verified login email. Imported contact addresses cannot identify readers. A linked store account without a verified login appears as unclaimed.

Select a published scope to grant manual access or revoke one grant. Give a reason for each change. Resubmitting the same grant form reuses its operation reference. After an uncertain response, look up the reader again before starting a new grant. Check effective access separately from the selected grant and review its ten most recent changes. Purchase corrections stay in the verified commerce workflow.

Run the isolated WooCommerce command under KURA-03B and the backend tests below.

```sh
devcore-project run test -- bash -c 'cd backend && mix test test/library_test.exs test/sync_apply_test.exs'
```

## Isolated Android acceptance build

The KURA-04D transport is off by default. Keep the fixture disconnected until the owner approves its routing and trusted TLS. Never point it at a production site. WooCommerce supplies order and refund evidence. The isolated tests use native WordPress records and a test-only login policy in `wordpress/tests/store-policy.php`. Keep that policy out of the deployed plugin.

Use site `fixture` (WordPress `KURA_SITE`, Phoenix `WORDPRESS_SITE_ID`). Set both servers' `KURA_WP_ORIGIN` to `https://kura-04d-wp.voelgoed.co.za`. Set WordPress `KURA_API_ORIGIN` to `https://kura-04d-api.voelgoed.co.za`. Give the servers distinct shared random keys of at least 32 bytes each for `KURA_IDENTITY_KEY`, `KURA_MAPPING_KEY`, `KURA_EVENT_KEY` and `KURA_SNAPSHOT_KEY`. Keep the offline signing seed on Phoenix. Use only the corresponding public key in Flutter.

After approval, opt in with the Phoenix DEV process variable `KURA_04D=true` and the WordPress boolean constant `KURA_04D`. WordPress also requires the exact home URL, local environment, `KURA_TEST_FIXTURE`, blocked external HTTP with narrowly permitted fixture traffic and an explicit store access policy. Keep outbound mail, payments and third-party webhooks disabled. Use the existing notification and snapshot endpoints. The production build has no development snapshot authority.

From `app/`, use the pinned Flutter SDK for an authorized synthetic acceptance build. The app needs only the trusted API origin and public verification key.

```sh
flutter test --no-pub
flutter build apk --profile --no-pub --target-platform android-arm64 \
  --dart-define=KURA_04D=true \
  --dart-define=KURA_API=https://kura-04d-api.voelgoed.co.za \
  --dart-define=KURA_OFFLINE_PUBLIC_KEY="$KURA_OFFLINE_PUBLIC_KEY"
```

The WooCommerce delivery proof checks disabled, invalid and enabled fixture configurations. Unset the development flag and restore the default APK when the exercise ends.

## Historical purchase dry run

KURA-05A compares synthetic order lines with synthetic Kura users and grants.
Read the [source inventory and exception rules](docs/KURA-TECH-SPEC-v0.3.0.md#101-historical-purchase-inventory-kura-05a)
before interpreting the report. From the repository root with backend dependencies installed, run

```sh
cd backend
MIX_ENV=test mix compile --warnings-as-errors
elixir -pa '_build/test/lib/*/ebin' -e 'ExUnit.start(); Code.require_file("test/historical_purchases_test.exs"); IO.inspect(Kura.HistoricalPurchasesTest.example())'
```

This runs the focused tests and prints the fixture report without starting Kura,
loading runtime credentials or opening a database. The example supplies a complete
OrderSync inventory with item 30 withheld on fixture order 5. Six lines yield
two eligible purchases (one represented, one missing), one confirmed refund,
one non-reader item and two reviews (manual EFT and a persistent hold).
Pass `:unavailable` if hold evidence is missing. Only `{:complete, []}` asserts
an empty inventory. Change only synthetic fixtures. There is no import mode.
KURA-04 acceptance, reviewed source evidence and explicit owner approval remain
prerequisites for migration and cutover.
