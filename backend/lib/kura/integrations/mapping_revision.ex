defmodule Kura.Integrations.MappingRevision do
  @moduledoc "Immutable approval history, including withdrawals (empty scope lists)."
  use Ash.Resource,
    otp_app: :kura,
    domain: Kura.Integrations,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "mapping_revisions"
    repo Kura.Repo

    check_constraints do
      check_constraint :revision, "valid_revision",
        check:
          "revision > 0 AND wp_product_id > 0 AND wp_variation_id >= 0 AND reason ~ '[^[:space:]]'"
    end
  end

  actions do
    defaults [:read]

    create :record do
      accept [
        :source_site,
        :wp_product_id,
        :wp_variation_id,
        :revision,
        :scope_ids,
        :operator,
        :reason
      ]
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
    attribute :wp_product_id, :integer, allow_nil?: false
    attribute :wp_variation_id, :integer, allow_nil?: false
    attribute :revision, :integer, allow_nil?: false
    attribute :scope_ids, {:array, :uuid}, allow_nil?: false
    attribute :operator, :string, allow_nil?: false
    attribute :reason, :string, allow_nil?: false
    create_timestamp :inserted_at
  end

  identities do
    identity :offer_revision, [:source_site, :wp_product_id, :wp_variation_id, :revision]
  end
end
