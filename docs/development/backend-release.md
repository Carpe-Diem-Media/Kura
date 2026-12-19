# Backend release package

Build from the repository root with Docker. The build uses the locked production dependencies and Elixir 1.19.3 on OTP 28. The image includes the publication validation tools required by the backend.

```sh
docker build -t kura-backend:local backend
```

Inject `DATABASE_URL`, `PHX_HOST`, `SECRET_KEY_BASE` and `TOKEN_SIGNING_SECRET` through the deployment's secret configuration. The production repository requires TLS. Supply the R2 and site settings only for an approved environment. Do not put credentials in the image or command history. Production email delivery and store integration remain disabled.

Run migrations explicitly as a separate operator action after reviewing the target database, migration files, backup and rollback compatibility. Use the same image and injected environment as the service:

```sh
/app/bin/kura eval 'Kura.Release.migrate()'
```

The normal container command starts the release and does not run migrations. The image runs as an unprivileged user. Its health check queries `/health/live` on the configured `PORT`; `/health/ready` also checks the database. The TLS proxy must supply the correct forwarded protocol for external requests.

This package does not authorize deployment or production activation. Before release, complete the security and recovery tests, staging and physical-device acceptance, reconciliation, privacy and store checks, backup retention and restore tests, monitoring ownership, and controlled rollout and rollback described in the product and technical specifications. Establish separate staging and production databases, secrets and R2 resources.

## Request limits and monitoring

Set these positive integers for both service and operator commands. Choose values from staging traffic, the mail provider's limits and the expected WooCommerce delivery burst.

| Requests | All callers per minute | Per direct peer per minute |
| --- | --- | --- |
| Sign-in and linking codes, email changes | `KURA_MAIL_PER_MINUTE` | `KURA_MAIL_PER_PEER` |
| WooCommerce events | `KURA_EVENTS_PER_MINUTE` | `KURA_EVENTS_PER_PEER` |
| Authenticated download authorizations | `KURA_DOWNLOADS_PER_MINUTE` | `KURA_DOWNLOADS_PER_PEER` |

Each limit covers one service instance in a fixed 60-second window. Counters reset on restart. Email changes reserve two slots. Allow at least two slots at both levels for that operation. Mailbox limits still apply. Rejected requests return HTTP 429 with `Retry-After`. WordPress keeps unacknowledged events in its existing bounded retry queue.

The service ignores client-supplied forwarding headers for these limits. Behind a proxy, requests sharing a proxy peer also share its allowance. Check the observed topology in staging and configure source limits at the trusted edge if necessary. Multiple instances need a shared upstream ceiling before scaling out.

Use request IDs and the `reader` logs to track library and download status and duration by route template. The `sync` log reports received, retryable and exhausted event counts and the oldest pending age every ten seconds. Watch for missing samples, rising delay, exhausted events, repeated 429s and errors. Check WordPress scheduled actions as well. An undelivered event is invisible to Phoenix. Keep request bodies, full paths, authorization headers, signed links and customer details out of proxy and application logs.

## Before routing traffic

1. Record the reviewed commit, image digest, effective host, database and bucket identities, last compatible image and migration plan. Verify the TLS boundary and isolate direct service access. Confirm the on-call owner, backup retention and alert destinations.
2. Back up PostgreSQL, private publication originals with their version and digest manifest, and the WordPress plugin configuration. Confirm automatic backups are running. Restore into an isolated target with outbound delivery disabled. Compare purchase and refund source keys, grant counts, audit history and file digests. Record restore duration and any discrepancies privately.
3. Rehearse the explicit migration and rollback on that copy. Check live and ready endpoints, then verify sign-in, account linking, library, authorized download, revocation and event replay with approved synthetic fixtures. Readiness only checks database connectivity. It cannot confirm provider configuration or publication rights.
4. Obtain independent release acceptance and explicit deployment approval. Start with the approved cohort. Keep the old reader available and reconcile orders and refunds across the rollout window. Pause expansion on missing rights, incorrect access or failed delivery. Stop affected traffic on a privacy incident and contact the incident owner.
5. For rollback, stop the rollout, preserve the event queues and switch back to the recorded compatible image. If schema compatibility fails, isolate writes and engage the database owner for the rehearsed recovery procedure. Reconcile changes since the backup before resuming writes. Never restore over live customer history or rerun grants blindly.

For a missing purchase, authenticate the requester through support and use the existing integration screen to trace the order item, captured scope, latest canonical state, delivery attempts and account link. Check independent grants and refunds before requesting a repair. Retry eligible failures through the existing action and verify the resulting audit entry. Escalate disputed ownership, ambiguous refunds and mismatched identities. Never ask for an OTP or move ownership by matching email.
