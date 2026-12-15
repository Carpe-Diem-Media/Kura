defmodule Kura.Library.Entitlement do
  use Ash.Resource,
    otp_app: :kura,
    domain: Kura.Library,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshStateMachine]

  alias Kura.Library.{Actor, GrantChange}

  postgres do
    table "entitlements"
    repo Kura.Repo
    migration_types wp_order_id: :bigint, wp_order_item_id: :bigint

    custom_indexes do
      index [:user_id, :status, :scope_id]
      index [:source_site, :wp_order_id]
    end

    check_constraints do
      check_constraint :source_kind, "grant_source",
        check: """
        (source_kind = 'purchase' AND wp_order_id IS NOT NULL AND wp_order_id > 0
          AND wp_order_item_id IS NOT NULL AND wp_order_item_id > 0
          AND source_ref = 'order:' || wp_order_id || ':item:' || wp_order_item_id) OR
        (source_kind IN ('manual','free') AND wp_order_id IS NULL AND wp_order_item_id IS NULL)
        """

      check_constraint :status, "grant_status",
        check: """
        (status = 'active' AND revoked_at IS NULL AND revocation_reason IS NULL AND NOT operator_block) OR
        (status = 'revoked' AND revoked_at IS NOT NULL AND revocation_reason IS NOT NULL)
        """
    end
  end

  state_machine do
    state_attribute :status
    initial_states [:active]
    default_initial_state :active

    transitions do
      transition :revoke, from: :active, to: :revoked
      transition :restore, from: :revoked, to: :active
    end
  end

  actions do
    defaults [:read]

    read :staff_grants do
      argument :reader, :uuid, allow_nil?: false
      filter expr(user_id == ^arg(:reader) and source_site == ^actor(:source_site))
      prepare build(sort: [granted_at: :desc])
    end

    for {name, kind} <- [grant_purchase: :purchase, grant_manual: :manual, grant_free: :free] do
      create name do
        accept if(kind == :purchase,
                 do: [:user_id, :scope_id, :wp_order_id, :wp_order_item_id],
                 else: [:user_id, :scope_id, :source_ref]
               )

        argument :reason, :string, allow_nil?: false
        argument :correlation_ref, :string, allow_nil?: false
        change set_attribute(:source_kind, kind)
        change set_attribute(:source_site, actor(:source_site))
        change set_attribute(:granted_at, &DateTime.utc_now/0)
        change GrantChange
        upsert? true
        upsert_identity :source_scope
        upsert_fields []
        # A conflict must return the existing grant without changing its owner or state.
        upsert_condition expr(is_nil(id))
        return_skipped_upsert? true
      end
    end

    for name <- [:revoke, :restore, :correct_owner] do
      update name do
        require_atomic? false
        accept []
        argument :reason, :string, allow_nil?: false
        argument :correlation_ref, :string, allow_nil?: false
        change get_and_lock_for_update()

        case name do
          :correct_owner ->
            argument :new_user_id, :uuid, allow_nil?: false

          :revoke ->
            change transition_state(:revoked, recheck?: true)
            change set_attribute(:revoked_at, &DateTime.utc_now/0)
            change set_attribute(:revocation_reason, arg(:reason))

          :restore ->
            change transition_state(:active, recheck?: true)
        end

        change GrantChange
      end
    end
  end

  policies do
    policy action(:staff_grants) do
      authorize_if {Kura.Library.Actor, kinds: [:operator]}
    end

    policy action([:read, :grant_manual, :correct_owner]) do
      authorize_if {Actor, kinds: [:operator]}
    end

    policy action(:grant_purchase) do
      authorize_if {Actor, kinds: [:integration]}
    end

    policy action(:grant_free) do
      authorize_if {Actor, kinds: [:operator, :system]}
    end

    policy action([:revoke, :restore]) do
      authorize_if {Actor, kinds: [:operator, :integration]}
    end
  end

  attributes do
    uuid_v7_primary_key :id
    attribute :source_site, :string, allow_nil?: false

    attribute :source_kind, :atom,
      allow_nil?: false,
      constraints: [one_of: [:purchase, :manual, :free]]

    attribute :source_ref, :string, allow_nil?: false
    attribute :wp_order_id, :integer, constraints: [min: 1, max: 9_223_372_036_854_775_807]
    attribute :wp_order_item_id, :integer, constraints: [min: 1, max: 9_223_372_036_854_775_807]
    attribute :granted_at, :utc_datetime_usec, allow_nil?: false
    attribute :revoked_at, :utc_datetime_usec
    attribute :revocation_reason, :string
    attribute :operator_block, :boolean, allow_nil?: false, default: false
    timestamps()
  end

  relationships do
    belongs_to :user, Kura.Accounts.User, allow_nil?: false
    belongs_to :scope, Kura.Library.PublicationScope, allow_nil?: false
    has_many :changes, Kura.Library.EntitlementChange
  end

  identities do
    identity :source_scope, [:source_site, :source_kind, :source_ref, :scope_id]
  end
end
