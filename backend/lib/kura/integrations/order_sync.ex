defmodule Kura.Integrations.OrderSync do
  use Ash.Resource,
    otp_app: :kura,
    domain: Kura.Integrations,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "order_syncs"
    repo Kura.Repo
    migration_types wp_order_id: :bigint

    check_constraints do
      check_constraint :wp_order_id, "positive_order", check: "wp_order_id > 0"
    end
  end

  actions do
    defaults [:read]

    create :ensure_order do
      accept [:source_site, :wp_order_id]
      upsert? true
      upsert_identity :source_order
      upsert_fields []
    end

    update :record_applied do
      accept [:last_snapshot_hash, :last_synced_at, :corrected_hash, :withheld_items]
    end
  end

  policies do
    policy always() do
      forbid_if always()
    end
  end

  attributes do
    uuid_v7_primary_key :id
    attribute :source_site, :string, allow_nil?: false
    attribute :wp_order_id, :integer, allow_nil?: false
    attribute :last_snapshot_hash, :string
    attribute :corrected_hash, :string
    attribute :withheld_items, {:array, :integer}, allow_nil?: false, default: []
    attribute :last_synced_at, :utc_datetime_usec
    timestamps()
  end

  identities do
    identity :source_order, [:source_site, :wp_order_id]
  end
end
