defmodule Kura.Accounts.User do
  use Ash.Resource,
    otp_app: :kura,
    domain: Kura.Accounts,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshAuthentication, AshStateMachine]

  authentication do
    tokens do
      enabled? true
      token_lifetime {14, :days}
      token_resource Kura.Accounts.Token
      signing_secret Kura.Secrets
      store_all_tokens? true
      require_token_presence_for_authentication? true
    end
  end

  postgres do
    table "users"
    repo Kura.Repo
    migration_types wp_user_id: :bigint, last_security_revision: :bigint

    check_constraints do
      check_constraint :wp_user_id, "positive_wp_user_id", check: "wp_user_id > 0"

      check_constraint :status, "account_status",
        check:
          "(status = 'active' AND disabled_at IS NULL) OR (status = 'disabled' AND disabled_at IS NOT NULL)"
    end
  end

  state_machine do
    state_attribute :status
    initial_states [:active]
    default_initial_state :active

    transitions do
      transition :disable, from: :active, to: :disabled
      transition :reactivate, from: :disabled, to: :active
    end
  end

  actions do
    defaults [:read]

    read :get_by_subject do
      argument :subject, :string, allow_nil?: false
      filter expr(status == :active)
      prepare AshAuthentication.Preparations.FilterBySubject
      get? true
    end

    read :for_session do
      get? true
      filter expr(source_site == ^actor(:source_site) and wp_user_id == ^actor(:wp_user_id))
      prepare build(lock: "FOR UPDATE")
    end

    create :register_verified do
      accept [:email, :display_name, :last_security_revision]
      change set_attribute(:source_site, actor(:source_site))
      change set_attribute(:wp_user_id, actor(:wp_user_id))
    end

    update :sync_profile do
      accept [:email, :display_name, :last_security_revision]
    end

    for action <- [:disable, :credential_reset] do
      update action do
        require_atomic? false
        accept []
        change set_attribute(:security_changed_at, &DateTime.utc_now/0)

        if action == :disable do
          change filter(expr(status == :active))
          change transition_state(:disabled)
          change set_attribute(:disabled_at, &DateTime.utc_now/0)
        end

        change after_action(fn _changeset, user, _context ->
                 subject = AshAuthentication.user_to_subject(user)

                 case Ash.bulk_update(
                        Kura.Accounts.Token,
                        :revoke_all_stored_for_subject,
                        %{subject: subject},
                        strategy: [:atomic],
                        context: %{private: %{ash_authentication?: true}},
                        return_errors?: true
                      ) do
                   %{status: :success} -> {:ok, user}
                   %{errors: errors} -> {:error, errors}
                 end
               end)
      end
    end

    update :reactivate do
      accept []
      change filter(expr(status == :disabled))
      change transition_state(:active)
      change set_attribute(:security_changed_at, &DateTime.utc_now/0)
      change set_attribute(:disabled_at, nil)
    end
  end

  policies do
    policy action(:get_by_subject) do
      authorize_if AshAuthentication.Checks.AshAuthenticationInteraction
    end

    policy action([:register_verified, :for_session]) do
      authorize_if Kura.Accounts.VerifiedEvent
    end

    policy action([:disable, :reactivate, :credential_reset, :sync_profile]) do
      forbid_unless Kura.Accounts.VerifiedEvent
      authorize_if expr(wp_user_id == ^actor(:wp_user_id) and source_site == ^actor(:source_site))
    end
  end

  attributes do
    uuid_v7_primary_key :id
    attribute :source_site, :string, allow_nil?: false

    attribute :wp_user_id, :integer,
      allow_nil?: false,
      constraints: [min: 1, max: 9_223_372_036_854_775_807]

    attribute :email, :ci_string, sensitive?: true
    attribute :display_name, :string, sensitive?: true
    attribute :security_changed_at, :utc_datetime_usec

    attribute :last_security_revision, :integer,
      allow_nil?: false,
      default: 0,
      constraints: [min: 0, max: 9_223_372_036_854_775_807]

    attribute :disabled_at, :utc_datetime_usec
    timestamps()
  end

  relationships do
    has_many :entitlements, Kura.Library.Entitlement
  end

  identities do
    identity :wordpress_identity, [:source_site, :wp_user_id]
  end
end
