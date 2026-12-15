defmodule Kura.Accounts.Login do
  @moduledoc """
  A mailbox can receive challenges before it has an owner. Only a verified
  mailbox has a user_id. Imported store contacts never populate this table.
  """
  use Ash.Resource,
    otp_app: :kura,
    domain: Kura.Accounts,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshAuthentication]

  authentication do
    tokens do
      enabled? true
      token_resource Kura.Accounts.Token
      signing_secret Kura.Secrets
      token_lifetime {5, :minutes}
      store_all_tokens? true
      require_token_presence_for_authentication? true
    end

    strategies do
      otp do
        identity_field :email
        brute_force_strategy {:preparation, Kura.Accounts.OtpLimit}
        otp_lifetime {5, :minutes}
        otp_length 6
        otp_characters :digits_only
        single_use_token? true
        sender Kura.Accounts.OtpSender
      end
    end
  end

  postgres do
    table "logins"
    repo Kura.Repo
  end

  actions do
    defaults [:read]

    read :staff_login do
      argument :email, :ci_string, sensitive?: true
      argument :reader, :uuid

      filter expr(
               not is_nil(user_id) and
                 (is_nil(user.source_site) or user.source_site == ^actor(:source_site)) and
                 (user_id == ^arg(:reader) or email == ^arg(:email))
             )

      prepare build(select: [:user_id, :email])
      get? true
    end

    create :reserve do
      accept [:email]
      upsert? true
      upsert_identity :mailbox
      upsert_fields [:email]
    end

    update :challenge do
      accept [:window_start, :sends, :attempts, :requested_at, :change_id]
    end

    update :bind do
      accept [:user_id]
      change filter(expr(is_nil(user_id)))
      validate present(:user_id)
    end

    update :release do
      accept []
      change filter(expr(user_id == ^actor(:user_id)))
      change set_attribute(:user_id, nil)
    end
  end

  policies do
    policy action(:staff_login) do
      authorize_if {Kura.Library.Actor, kinds: [:operator]}
    end

    policy action([:get_by_email, :request_otp, :sign_in_with_otp]) do
      authorize_if AshAuthentication.Checks.AshAuthenticationInteraction
    end

    policy action(:release) do
      forbid_unless Kura.Accounts.SecurityAction
      authorize_if expr(user_id == ^actor(:user_id))
    end
  end

  attributes do
    uuid_v7_primary_key :id
    attribute :email, :ci_string, allow_nil?: false, sensitive?: true
    attribute :window_start, :utc_datetime_usec
    attribute :sends, :integer, allow_nil?: false, default: 0
    attribute :attempts, :integer, allow_nil?: false, default: 0
    attribute :requested_at, :utc_datetime_usec
    attribute :change_id, :uuid
    timestamps()
  end

  relationships do
    belongs_to :user, Kura.Accounts.User
  end

  identities do
    identity :mailbox, [:email]
    identity :one_login_per_reader, [:user_id]
  end
end
