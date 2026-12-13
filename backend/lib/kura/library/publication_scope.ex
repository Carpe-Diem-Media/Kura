defmodule Kura.Library.PublicationScope do
  use Ash.Resource,
    otp_app: :kura,
    domain: Kura.Library,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "publication_scopes"
    repo Kura.Repo

    check_constraints do
      check_constraint :format, "scope_format", check: "format IN ('epub','pdf','mp3')"
    end
  end

  actions do
    defaults [:read]

    create :create_scope do
      accept [:publication_id, :key, :format]
    end

    read :owned do
      filter expr(
               exists(
                 entitlements,
                 user_id == ^actor(:id) and user.status == :active and status == :active
               )
             )
    end
  end

  policies do
    policy action([:read, :create_scope]) do
      authorize_if {Kura.Library.Actor, kinds: [:operator]}
    end

    policy action(:owned) do
      authorize_if actor_attribute_equals(:__struct__, Kura.Accounts.User)
    end
  end

  attributes do
    uuid_v7_primary_key :id
    attribute :key, :string, allow_nil?: false
    attribute :format, :atom, allow_nil?: false, constraints: [one_of: [:epub, :pdf, :mp3]]
    timestamps()
  end

  relationships do
    belongs_to :publication, Kura.Library.Publication, allow_nil?: false
    has_many :files, Kura.Library.PublicationFile, destination_attribute: :scope_id
    has_many :entitlements, Kura.Library.Entitlement, destination_attribute: :scope_id
    has_many :product_mappings, Kura.Integrations.ProductMapping, destination_attribute: :scope_id
  end

  identities do
    identity :publication_key, [:publication_id, :key]
  end
end
