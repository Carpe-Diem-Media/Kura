defmodule Kura.Library.EntitlementChange do
  use Ash.Resource,
    otp_app: :kura,
    domain: Kura.Library,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "entitlement_changes"
    repo Kura.Repo

    custom_indexes do
      index [:entitlement_id, :inserted_at]
    end

    check_constraints do
      check_constraint :kind, "change_kind",
        check: "kind IN ('grant','revoke','restore','correct_owner')"

      check_constraint :actor_kind, "change_actor",
        check: "actor_kind IN ('integration','operator','system')"

      check_constraint :new_status, "change_status",
        check: "new_status IN ('active','revoked') AND old_status IN ('active','revoked')"
    end
  end

  actions do
    defaults [:read]

    create :record_change do
      accept [
        :entitlement_id,
        :kind,
        :actor_kind,
        :actor_ref,
        :reason,
        :correlation_ref,
        :old_user_id,
        :new_user_id,
        :old_status,
        :new_status
      ]
    end
  end

  policies do
    policy action(:read) do
      authorize_if {Kura.Library.Actor, kinds: [:operator]}
    end
  end

  attributes do
    uuid_v7_primary_key :id

    attribute :kind, :atom,
      allow_nil?: false,
      constraints: [one_of: [:grant, :revoke, :restore, :correct_owner]]

    attribute :actor_kind, :atom,
      allow_nil?: false,
      constraints: [one_of: [:integration, :operator, :system]]

    attribute :actor_ref, :string, allow_nil?: false
    attribute :reason, :string, allow_nil?: false
    attribute :correlation_ref, :string, allow_nil?: false
    attribute :old_status, :atom, constraints: [one_of: [:active, :revoked]]
    attribute :new_status, :atom, allow_nil?: false, constraints: [one_of: [:active, :revoked]]
    timestamps()
  end

  relationships do
    belongs_to :entitlement, Kura.Library.Entitlement, allow_nil?: false
    belongs_to :old_user, Kura.Accounts.User
    belongs_to :new_user, Kura.Accounts.User, allow_nil?: false
  end
end
