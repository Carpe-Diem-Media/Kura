defmodule Kura.Repo.Migrations.PreserveStoreRestrictions do
  use Ecto.Migration
  require Logger

  def up do
    alter table(:users) do
      add :legacy_store_disabled_at, :utc_datetime_usec
    end

    # Before native logins, only a verified account event could disable a reader.
    # The worker recorded its receipt in the same transaction, after the change.
    # An order receipt or matching contact address proves no such transition.
    execute("""
    UPDATE users AS u
       SET store_disabled = true, legacy_store_disabled_at = disabled_at,
           status = 'active', disabled_at = NULL
     WHERE u.status = 'disabled' AND NOT u.store_disabled
       AND u.last_security_revision > 0 AND u.security_changed_at IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM logins WHERE user_id = u.id)
       AND EXISTS (
         SELECT 1 FROM integration_events AS e
          WHERE e.source_site = u.source_site AND e.wp_user_id = u.wp_user_id
            AND e.event_type = 'account.changed' AND e.status = 'applied'
            AND e.processed_at >= u.disabled_at AND e.processed_at >= u.security_changed_at
            AND e.processed_at < (SELECT inserted_at FROM schema_migrations WHERE version = 20261214120905)
       )
    """)

    flush()

    [[count]] =
      repo().query!("""
      SELECT count(*) FROM users
       WHERE status = 'disabled' AND wp_user_id IS NOT NULL
         AND NOT EXISTS (SELECT 1 FROM logins WHERE user_id = users.id)
      """).rows

    if count > 0 do
      Logger.warning(
        "KURA-03A-R: retained #{count} disabled store reader(s) without a native login. Review restriction provenance before activation."
      )
    end
  end

  def down do
    execute("""
    UPDATE users SET status = 'disabled', disabled_at = legacy_store_disabled_at,
                     store_disabled = false
     WHERE legacy_store_disabled_at IS NOT NULL AND store_disabled AND status = 'active'
    """)

    alter table(:users) do
      remove :legacy_store_disabled_at
    end
  end
end
