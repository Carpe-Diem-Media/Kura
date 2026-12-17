# Kura — Product Specification

| Field | Value |
|---|---|
| Document | KURA-PROD-001 |
| Version | 0.3.0 |
| Date | 2026-12-13 |
| Repository | [Carpe-Diem-Media/Kura](https://github.com/Carpe-Diem-Media/Kura) |
| Supersedes | KURA-PROD-001 v0.2.0 |
| Status | Draft for implementation approval; based on accepted KURA-00 direction |
| Companion | [KURA-TECH-001 — Technical Specification](KURA-TECH-SPEC-v0.3.0.md) |
| Backend implementation companion | [KURA-BOOT-001 — Bootstrap Specification](KURA-BACKEND-BOOTSTRAP-v0.3.0.md) |

## 1. Product purpose

Kura is a lightweight Android and iOS application for reading and listening to digital publications acquired through Voelgoed's existing WordPress/WooCommerce store. It replaces the BookKart consumption experience without replacing the commerce platform. **Kura** is the approved product and project name; Voelgoed remains the commerce integration, not the application name. This naming decision does not expand the product into a multi-tenant platform.

The product promise is straightforward: **customers can find the publications they own, open them quickly, and read or listen even without an internet connection.**

The project must remain deliberately small. Implement proven reader components, not a new e-book rendering engine, commerce platform or enterprise publishing suite. A feature is included only if it directly supports access, reading, listening, reliability, security or the necessary administration of these capabilities.

### 1.1 Existing problems

Selected source files in the private [Voelgoed BookKart repository](https://github.com/Carpe-Diem-Media/voelgoed_bookkart) show that the purchased library is assembled from paginated order responses, filtered on the client, and uses shared mutable state. Errors can be presented as an empty library. The existing audio implementation loads its URL twice and pauses on backgrounding. Password persistence and a hardcoded Android encryption key also need attention.

These are verified source-level findings, not a diagnosis of the reported production delays. The deployed Iqonic API, installed app versions and live performance have not been profiled. The existing Bible reader includes bespoke navigation that requires a functionality inventory before replacement.

### 1.2 Objectives

- A responsive, understandable library that never silently loses valid purchases because a request failed.
- Reliable purchase delivery without re-reading WooCommerce order history on every app launch.
- Good EPUB, PDF and MP3 experiences on real Android and iOS devices.
- Protected downloads that can be consumed offline without exposing original files through normal sharing or export mechanisms.
- A controlled migration of existing customers, purchases and essential reading functionality.
- Low ongoing maintenance: one app, one backend, one database and one small WordPress integration plugin.

## 2. Scope and decisions

### 2.1 Accepted direction

| Decision | Baseline |
|---|---|
| Commerce | Existing WordPress and WooCommerce remain responsible for customers, orders and payments. |
| Application | New, clean Flutter reader application for Android and iOS. |
| Backend | Independent API-only Phoenix/Ash application, one PostgreSQL database. Use Igniter, AshAuthentication, AshStateMachine, AshPhoenix helpers and AshOban where specified in the backend bootstrap; no additional external queue. |
| Object storage | Private Cloudflare R2 Standard bucket. |
| User experience | Local-first library and downloadable content. |
| Administration | WordPress interface; no separate admin application in v1. |
| Sales | Consumption-only app; no in-app checkout or external purchase links initially. |
| Delivery | Functional vertical slices, beginning with the reader laboratory. |

### 2.2 Version 1 — in scope

- Native email one-time-code sign-in, a secure revocable session, sign-out and account recovery through Kura.
- Purchased library, explicitly assigned free content and legitimate migrated grants; search and simple filters.
- Publication cover, title, author, available owned formats, download state and last reading/listening position.
- EPUB reader with table of contents, text sizing, light/dark reading preferences and resume position; PDF viewer with zoom, page navigation and resume; MP3 player with seek, play/pause, speed, background audio and lock-screen controls.
- Local downloads with progress, cancel, retry and removal; reliable recovery from interruptions. Download before consumption is sufficient for v1; streaming is not required.
- Purchase synchronization, refunds and explicit support grants, with operator visibility into failed synchronization.
- English and Afrikaans UI; use existing translations selectively only after review.
- Migration and reconciliation of legitimate historical purchases; safe handling of guest purchases and unmapped content.

### 2.3 Out of scope

In-app shop, payment processing, cart, reviews, recommendations, social features, advertising, subscriptions or membership engine, cross-device progress synchronization, highlighting/notes synchronization, text-to-speech, video playback, desktop/web readers, multi-tenant marketplace, bespoke DRM, advanced analytics, separate admin SPA, microservices and event sourcing. A free public catalogue is not required; approved free titles can be granted through the same library mechanism. Local bookmarks/highlights beyond the resume position are deferred unless required to preserve an essential existing feature.

A proposed feature outside scope requires a concrete customer or operational need and an explicit scope decision; do not implement it speculatively.

## 3. Users and journeys

| Actor | Need |
|---|---|
| Existing purchaser | Sign in and find all eligible historical purchases without repurchasing. |
| New purchaser | See a paid digital product appear in the library promptly. |
| Offline reader/listener | Access previously authorized downloaded content on a poor or absent connection. |
| Support operator | Diagnose a missing book and repair an entitlement without changing financial records. |
| Publication administrator | Upload, map, verify and publish digital files safely. |

### 3.1 Purchase to reading

1. The customer signs in to WooCommerce and completes checkout on the existing website.
2. WooCommerce confirms an eligible paid order item; queued delivery to Kura records a durable receipt, then Kura applies the exact purchased scope. Receipt acceptance is not proof that access has been granted.
3. The app updates its cached library on launch, foreground refresh or manual refresh.
4. Customer selects an owned format and downloads it over an authorized connection.
5. The reader opens the verified local file; position is saved locally.
6. On reopening, the customer resumes without a network call while offline authorization remains valid.

No browser return URL, customer-provided order number or order confirmation page alone may grant access.

A protected title requires an authenticated order owner for the entire order, including mixed carts and payment retries. The website enforces payment policy, including the exclusion of manual EFT for protected purchases. Kura uses WooCommerce as the commercial authority and never contacts payment providers.

Deliver the original purchased scopes only for a paid Processing or Completed order with a positive total, verified active ownership and no unresolved restrictions. Confirmed full or line refunds revoke only the affected purchase rights. Review uncertain reversals. Kura does not collect or refund money.

### 3.2 Existing customers and historical guest orders

Refer historical guest and manual EFT orders to migration review. Preserve the original payment and purchase evidence.

Sign-in needs only a Kura email address and six-digit code. Existing purchasers can select **Connect Voelgoed purchases** on Home or in Profile and explicitly confirm their signed-in store account to claim eligible historical purchases. No new password or purchase is required. Guest orders must be attached through the store's approved verified ownership process or an audited support procedure. A matching email address alone does not establish purchase ownership. Never silently bulk-link historical orders by email.

### 3.3 Failure and recovery

| Situation | Customer experience |
|---|---|
| No purchases after a successful sync | Honest empty-library state, refresh and support guidance. |
| No connection with a cached library | Existing titles remain visible; downloaded and authorized titles open. |
| First sign-in offline | Explain that internet is required to sign in and retrieve the library. |
| Refresh fails | Preserve previous library and show a discreet status/retry control. |
| Recovery | Verify the login mailbox and sign out other sessions. Changing the login address requires both mailboxes. Refer loss of mailbox access to support. |
| Session expires | Sign in again with a Kura email one-time code when needed. Do not erase valid downloads on a transient failure. |
| Download interrupted | Resume where supported, otherwise restart with clear progress; never label partial content ready. |
| Not enough device storage | Explain the shortage and offer removal of existing downloads. |
| Refund or access revoked | After confirmed synchronization, explain access is no longer available; stop playback and prevent opening the affected file. |
| Offline authorization expired | Explain that an online refresh is required; retain the local encrypted/protected file for reauthorization when appropriate. |
| Book still missing | Show support reference and refresh action, not a fake empty state. |

## 4. Experience specification

Use simple, accessible, branded interfaces. The three destinations are Home / Tuis, Library / Biblioteek and Profile / Profiel. Home uses local activity for separate reading and listening shortcuts, recent titles and quick access to offline copies. Library is the primary destination.

| Screen | Minimum experience |
|---|---|
| Sign-in | Native email one-time code, clear errors and recovery guidance. No WordPress password or session synchronization. |
| Home | Continue last publication; recent items; offline status where relevant. |
| Library | Show all owned publications. Search by title or author and filter by format or offline availability. Show preparation and recovery status per format. |
| Publication detail | Read, listen or make an owned format available offline. Show progress and explain that removing a copy frees space and preserves ownership. No checkout or redundant storefront request. |
| EPUB | Clean reading canvas, contents, typography controls, theme, progress, resume. |
| PDF | Page number, zoom/pan, page navigation and resume. |
| MP3 | Cover, duration, position, playback speed, seek and lock-screen/background playback. |
| Kura storage (from Library or Profile) | Show interrupted work first, progress, sizes, pause, cancel, retry and removal. |
| Profile | Account identity, optional Connect Voelgoed purchases after sign-in, recovery, sync, sign-out, language, storage, support and privacy information. |

| English | Afrikaans |
|---|---|
| Make available offline | Maak vanlyn beskikbaar |
| Available offline | Vanlyn beskikbaar |
| Preparing for offline use | Berei voor vir vanlyn gebruik |
| Try again | Probeer weer |
| Remove offline copy | Verwyder vanlyn kopie |
| Kura storage | Kura-berging |

Use platform text scaling, contrast, meaningful screen-reader labels, sufficiently large touch targets, and clear Afrikaans terminology. Do not use colour alone to convey status. No final visual style is approved by this specification; use a restrained Kura brand treatment consistent with the existing Voelgoed customer experience and validate the actual screens in KURA-04. No comprehensive design system is required.

## 5. Ownership and content policy

For a protected publication, enable **Deliver through Kura** on a virtual simple product or exact variation. Leave WooCommerce downloads off and attach no files. Publish files privately through **Kura publications** and approve the included formats in **Kura scopes** before sale. Never put protected files in the WordPress Media Library.

Ordinary downloads keep their WooCommerce account and email links. Physical goods keep their shipping requirements. Other virtual products follow their usual fulfillment rules. These products need no Kura setup and grant no reader access, even in a mixed order.

A publication may have several files or separately sold formats. The app shows only formats covered by an active entitlement. A purchase of an EPUB must not silently grant a separately sold MP3. A bundle grants precisely the scope defined when sold. Multiple valid grants for the same content collapse into one visible library entry without losing their individual purchase records.

Archiving a publication hides it from new distribution/assignment by default but must not automatically remove already purchased content. Replacement files and corrected editions must not silently break existing access or resume positions. Whether existing buyers receive a revised edition is an editorial decision recorded at release.

A confirmed full refund revokes that purchase's grant. Other independent valid grants remain effective. Partial or ambiguous refunds need a defined line-item policy or manual review; do not infer digital ownership from refund amount alone. Financial decisions remain in WooCommerce.

### 5.1 Offline authorization and protection — owner approved 2026-12-13

The approved MVP baseline is a private bucket, authorized download URLs valid for 15 minutes, OS-protected app-private files, secure credentials, account-isolated caches, no export, and integrity checking. Additional file-level encryption or certified DRM is required only where publishing rights demand it; confirm those rights and validate actual device protection before release. Do not implement custom cryptography or silently downgrade licensing requirements.

Offline authorization is valid for 30 days and renewable online after successful authorization. Permanent purchases remain owned unless legitimately revoked; expiry locks local access until successful renewal and does not revoke ownership. Preserve a still-valid authorization on transient network failures. Confirmed loss of effective access overrides cached authorization; another active grant can preserve access. A disconnected device cannot receive immediate revocations. Do not promise perfect copy prevention or remote deletion while offline. The online bearer lasts 14 days and is revocable;  clock anomaly UX and physical-device protection evidence remain acceptance requirements.

### 5.2 Privacy and account handling

Use the minimum account and purchase references necessary; do not copy billing addresses, payment details or passwords into the reader. Provide an account/data deletion or request flow consistent with applicable store rules and privacy obligations, distinct from deletion of commercial records that must be retained. Sign-out must stop reading/playback and make that account's local content inaccessible; a subsequent account must never inherit it. Do not collect reading analytics in v1.

## 6. Acceptance targets

These are proposed measurable goals, not proven benchmarks. KURA-01 establishes representative fixtures and device classes, and KURA-04 measures release builds. Report median and p95, device/OS, file sizes and network conditions; report failures rather than excluding them from results.

| ID | Acceptance criterion |
|---|---|
| P-01 | Cached library usable in <300 ms p95 after library-screen initialization on the agreed reference device; no API dependency for initial cached render. Measure cold process start separately. |
| P-02 | Successful online library sync <2 seconds p95 on the agreed normal network and representative library size. No WooCommerce requests on the library read path. |
| P-03 | Typical downloaded EPUB opens to first readable page <1 second p95 on the agreed reference device; separately benchmark large EPUB/PDF/MP3 fixtures. |
| P-04 | A confirmed purchase is visible within 30 seconds p95 under healthy integration conditions, when an online app refresh occurs. No claim of instant push updates. |
| P-05 | Airplane mode and a process restart do not prevent opening a verified, authorized downloaded title. |
| P-06 | A failed refresh never removes previously confirmed library items; an authoritative successful response can change them. |
| P-07 | Same-device reading/listening position restores after process termination and reopening; background/lock-screen MP3 playback works on both platforms. |
| P-08 | Repeated, delayed or out-of-order integration deliveries do not create duplicate ownership or restore a refunded grant incorrectly. |
| P-09 | Non-owners cannot obtain a download authorization; an account switch cannot expose another account's content. |
| P-10 | Interrupted, corrupted or incomplete files never become Ready; failures offer clear recovery. |
| P-11 | Every eligible historical purchase is reconciled; exceptions are documented and resolved before affected customers migrate. |
| P-12 | English and Afrikaans flows are usable, with accessibility checks and no unexpected storefront or payment UI. |
| P-13 | Essential existing Bible reading/navigation capabilities are inventoried and either retained or explicitly accepted as deferred by the product owner before replacement. |

## 7. Delivery plan and gates

| Phase | Product output | Exit gate |
|---|---|---|
| KURA-00 | Accepted product direction and coordinated specifications | Owner approves the working baseline and open decisions are visible. |
| KURA-01 | Standalone reader laboratory | Real EPUB, PDF and MP3 open locally on Android/iOS; offline, seek, resume, lifecycle and protection feasibility demonstrated. No backend. |
| KURA-02 | Minimal backend and R2 (A: scaffold; B: core resources; C: library/download proof) | Library/ownership/download authorization tested with fixtures; agreed offline and format policies implemented. |
| KURA-03 | WordPress integration | Paid, unpaid, duplicate, refund, guest and retry scenarios tested on staging; staff can diagnose failures. |
| KURA-04 | Integrated production app | End-to-end reader and library UX, translations, local cache, protected downloads and performance gates pass on real devices. |
| KURA-05 | Migration and activation | Idempotent dry-run inventory and reconciliation, verified one-time store claims, no unexplained eligible-purchase loss, reviewed exceptions and rollback plan. |
| KURA-06 | Release | Security, privacy, store compliance, support readiness and controlled rollout/rollback verified. |

Do not build future phases while the current vertical slice has a release-blocking failure. Record unrelated findings separately and return to them at the appropriate gate. Do not merge unverified code: review exact candidate changes, required CI and applicable acceptance evidence independently.

### KURA-05 activation and migration

Kura owns reader authentication. WordPress and WooCommerce retain commerce authority. A verified one-time store claim links a signed-in store account to a verified native login; matching an imported contact email alone never signs in or links an account. An unclaimed imported reader UUID can be activated by a fresh login, or an unlinked native UUID can claim an unused store identity. When two UUIDs exist, the customer must explicitly confirm the connection in the browser and in Kura with a fresh mailbox code. Only an active, unlinked native reader with no entitlement or ownership history may give up its Login to the active, eligible store reader with no Login. Both identities must be unambiguous. Disable the empty reader and revoke its sessions atomically with the Login change. Keep both histories and all grants, refunds and audit records on their original UUIDs. Issue a fresh session for the retained reader. Refer every other conflict to support.

A purchase before sign-in reserves the reader UUID for the verified store owner. A linked reader receives later purchases on the same UUID. Changing a store contact address leaves the Kura login unchanged. Changing a verified Kura address leaves store ownership unchanged. Store restriction or deletion blocks new claims and grants while preserving existing rights and Kura sessions. Confirmed refunds still remove the affected purchase rights.

Dry runs must be repeatable and reconcile eligible purchases, source identity, refunds and independent grants against source evidence. Record unresolved guests, missing mappings, identity conflicts and uncertain refunds as explicit exceptions. Preserve original purchase identities and other valid grants. Review exceptions and rollback before any production activation or migration. This specification does not authorize execution.

## 8. Open decisions and limitations

| Decision | Gate |
|---|---|
| Which Flutter/Readium package and PDF fallback; minimum supported OS versions | KURA-01 |
| Existing Bible navigation, bookmarks, notes and reading-progress continuity requirements | KURA-01 inventory; KURA-05 migration |
| Catalogue size/format limits and any additional protection required by publishing rights; clock anomaly UX and device protection evidence (30-day offline policy and baseline protection approved) | KURA-02/04; licensing compliance before release |
| Paid format/bundle mappings, free title rules and partial refund handling | KURA-02/03 |
| Guest purchase ownership evidence and support procedure | KURA-03/05 |
| Actual production catalogue size, reference devices, performance fixtures and network profile | KURA-01/04 |
| Existing app signing keys, package/bundle ID and store listing continuity | KURA-05/06 |
| Existing BookKart credential/password/encryption remediation | Separate urgent security workstream; not deferred until replacement |

The existing Kura GitHub repository was located; its metadata reports public visibility and size 0. These revised specifications have not been committed, and no infrastructure has been provisioned. Decisions beyond the accepted direction are proposed implementation defaults or gates, not evidence of a working system.

## 9. Revision and repository handling

- KURA-03A-R owner decision: native Kura email OTP replaces WordPress browser authentication; KURA-05 defines verified store claims and migration reconciliation.

Kura verification emails give the six-digit code and its five-minute lifetime in Afrikaans and English. Ask readers to keep the code private and ignore unsolicited messages. Omit links and promotions.

- Owner policy amendment, 2026-12-13 (v0.3.0 baseline): approved renewable 30-day offline authorization, permanent purchase ownership unless legitimately revoked, baseline OS-protected storage/account isolation/integrity subject to publishing rights, and 15-minute signed download URLs. No other policy or release approval implied.
- v0.3.0: backend implementation companion added; explicit durable receipt versus applied ownership; native Ash extensions and authentication decision gate clarified. No new v1 customer features or altered latency targets.
- v0.2.0: approved Kura name and existing repository; renumbered document IDs and delivery phases from `VR-*` to `KURA-*` one-for-one. Added backend bootstrap sub-slices without changing v1 customer scope.
- No new features, brand artwork, final app identifiers or public deployment URLs are approved by this revision. Existing app-store package/bundle identifiers must not be renamed automatically.
- The repository is currently public according to GitHub metadata. Before publishing, confirm intended visibility and remove or keep private any internal security review details, customer data, licensed content, credentials and operational secrets.

## 10. Product authority references

- [Apple App Review Guidelines, §3.1.3(a) Reader Apps](https://developer.apple.com/app-store/review/guidelines/)
- [Google Play payments policy guidance — consumption-only apps](https://support.google.com/googleplay/android-developer/answer/10281818?hl=en)
- [Existing BookKart source](https://github.com/Carpe-Diem-Media/voelgoed_bookkart) (private; selected files reviewed previously)

Store policies were checked on 2026-12-13 and must be checked again before submission. This document is the scope and customer-experience authority; the companion technical specification defines how the scope is implemented.
