defmodule Kura.Library.Publication do
  use Ash.Resource,
    otp_app: :kura,
    domain: Kura.Library,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshStateMachine]

  require Ash.Query

  postgres do
    table "publications"
    repo Kura.Repo

    check_constraints do
      check_constraint :title, "publication_title", check: "title ~ '[^[:space:]]'"

      check_constraint :status, "publication_status",
        check: """
        (status = 'draft' AND published_at IS NULL AND archived_at IS NULL) OR
        (status = 'published' AND published_at IS NOT NULL AND archived_at IS NULL) OR
        (status = 'archived' AND published_at IS NOT NULL AND archived_at IS NOT NULL)
        """
    end
  end

  state_machine do
    state_attribute :status
    initial_states [:draft]
    default_initial_state :draft

    transitions do
      transition :publish, from: :draft, to: :published
      transition :archive, from: :published, to: :archived
      transition :republish, from: :archived, to: :published
    end
  end

  actions do
    defaults [:read]

    create :create_draft do
      accept [:title, :author, :description, :cover_url, :language]
    end

    update :edit_metadata do
      accept [:title, :author, :description, :cover_url, :language]
    end

    for action <- [:publish, :republish] do
      update action do
        accept []
        change filter(expr(exists(scopes.files, status == :available)))
        change transition_state(:published)
        change set_attribute(:published_at, &DateTime.utc_now/0)
        change set_attribute(:archived_at, nil)
      end
    end

    update :archive do
      accept []
      require_atomic? false
      # Serialize against offer approval before reading its committed mappings.
      change get_and_lock_for_update()
      change transition_state(:archived, recheck?: true)

      change before_action(&check_withdrawals/2)
      change set_attribute(:archived_at, &DateTime.utc_now/0)
    end
  end

  policies do
    policy always() do
      authorize_if {Kura.Library.Actor, kinds: [:operator]}
    end
  end

  attributes do
    uuid_v7_primary_key :id
    attribute :title, :string, allow_nil?: false
    attribute :author, :string
    attribute :description, :string
    attribute :cover_url, :string
    attribute :language, :string, allow_nil?: false, default: "af"
    attribute :published_at, :utc_datetime_usec
    attribute :archived_at, :utc_datetime_usec
    timestamps()
  end

  relationships do
    has_many :scopes, Kura.Library.PublicationScope
  end

  defp check_withdrawals(changeset, _) do
    id = changeset.data.id

    blocking =
      Ash.Query.filter(
        Kura.Integrations.ProductMapping,
        scope.publication_id == ^id and
          (status == :active or withdrawal_confirmed == false)
      )

    case Ash.read_one(Ash.Query.limit(blocking, 1), authorize?: false) do
      {:ok, nil} ->
        changeset

      {:ok, row} ->
        Ash.Changeset.add_error(
          changeset,
          "Withdraw and confirm WooCommerce product #{row.wp_product_id}, variation #{row.wp_variation_id} before archiving"
        )

      {:error, error} ->
        Ash.Changeset.add_error(changeset, error)
    end
  end
end
