defmodule Kura.Integrations.IntegrationEvent do
  use Ash.Resource,
    otp_app: :kura,
    domain: Kura.Integrations,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshStateMachine]

  postgres do
    table "integration_events"
    repo Kura.Repo
    migration_types wp_order_id: :bigint, wp_user_id: :bigint, job_id: :bigint

    custom_indexes do
      index [:status, :inserted_at]
      index [:source_site, :wp_order_id]
    end

    check_constraints do
      check_constraint :event_type, "typed_subject",
        check: """
        (event_type = 'order.changed' AND wp_order_id IS NOT NULL AND wp_order_id > 0 AND wp_user_id IS NULL)
        OR (event_type = 'account.changed' AND wp_user_id IS NOT NULL AND wp_user_id > 0 AND wp_order_id IS NULL)
        """

      check_constraint :status, "event_lifecycle",
        check: """
        attempt_count BETWEEN 0 AND 6 AND payload_hash ~ '^[0-9a-f]{64}$' AND
        ((status IN ('received','retryable') AND processed_at IS NULL) OR
         (status IN ('applied','rejected','exhausted') AND processed_at IS NOT NULL))
        """
    end
  end

  state_machine do
    state_attribute :status
    initial_states [:received]
    default_initial_state :received

    transitions do
      transition :apply, from: [:received, :retryable], to: :applied
      transition :record_retry, from: [:received, :retryable], to: :retryable
      transition :reject, from: [:received, :retryable], to: :rejected
      transition :exhaust, from: [:received, :retryable], to: :exhausted
    end
  end

  actions do
    defaults [:read]

    create :receive do
      accept [
        :source_site,
        :external_event_id,
        :event_type,
        :wp_order_id,
        :wp_user_id,
        :payload_hash,
        :replay_of_id,
        :approved_by,
        :operator_reason
      ]
    end

    update :schedule do
      accept [:job_id]
      change filter(expr(status in [:received, :retryable]))
    end

    for {action, target} <- [
          apply: :applied,
          record_retry: :retryable,
          reject: :rejected,
          exhaust: :exhausted
        ] do
      update action do
        accept [:attempt_count, :last_error_code]
        change transition_state(target)

        if target != :retryable do
          change set_attribute(:processed_at, &DateTime.utc_now/0)
        end
      end
    end
  end

  policies do
    policy action(:read) do
      forbid_unless {Kura.Library.Actor, kinds: [:operator]}
      authorize_if expr(source_site == ^actor(:source_site))
    end
  end

  attributes do
    uuid_v7_primary_key :id
    attribute :source_site, :string, allow_nil?: false
    attribute :external_event_id, :uuid, allow_nil?: false
    attribute :event_type, :string, allow_nil?: false
    attribute :wp_order_id, :integer
    attribute :wp_user_id, :integer
    attribute :payload_hash, :string, allow_nil?: false
    attribute :attempt_count, :integer, allow_nil?: false, default: 0
    attribute :last_error_code, :string
    attribute :processed_at, :utc_datetime_usec
    attribute :job_id, :integer
    attribute :approved_by, :string
    attribute :operator_reason, :string
    timestamps()
  end

  relationships do
    belongs_to :replay_of, __MODULE__
  end

  identities do
    identity :source_event, [:source_site, :external_event_id]
  end
end
