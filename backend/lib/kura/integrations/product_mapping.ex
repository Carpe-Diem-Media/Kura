defmodule Kura.Integrations.ProductMapping do
  use Ash.Resource,
    otp_app: :kura,
    domain: Kura.Integrations,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshStateMachine]

  alias Kura.Integrations.MappingRevision
  alias Kura.Library.{Actor, Publication, PublicationScope}
  require Ash.Query

  postgres do
    table "product_mappings"
    repo Kura.Repo

    custom_indexes do
      index [:source_site, :wp_product_id, :wp_variation_id, :status]
    end

    check_constraints do
      check_constraint :wp_product_id, "valid_offer",
        check: "wp_product_id > 0 AND wp_variation_id >= 0 AND source_site ~ '[^[:space:]]'"

      check_constraint :status, "mapping_status", check: "status IN ('active','inactive')"
    end
  end

  state_machine do
    state_attribute :status
    initial_states [:active]
    default_initial_state :active

    transitions do
      transition :deactivate, from: :active, to: :inactive
      transition :reactivate, from: :inactive, to: :active
    end
  end

  actions do
    defaults [:read]
    # Row actions have no standalone authorization. Only the scoped offer commands invoke them.
    create :create_mapping do
      accept [:source_site, :wp_product_id, :wp_variation_id, :scope_id]
    end

    update :deactivate do
      accept []
      change transition_state(:inactive)
      change set_attribute(:withdrawal_confirmed, false)
    end

    update :confirm_withdrawal do
      accept []
      change filter(expr(status == :inactive))
      change set_attribute(:withdrawal_confirmed, true)
    end

    update :reactivate do
      accept []
      change transition_state(:active)
      change set_attribute(:withdrawal_confirmed, false)
    end

    for name <- [:inspect_offer, :replace_offer, :confirm_offer] do
      action name, :map do
        argument :wp_product_id, :integer,
          allow_nil?: false,
          constraints: [min: 1, max: 9_223_372_036_854_775_807]

        argument :wp_variation_id, :integer,
          allow_nil?: false,
          constraints: [min: 0, max: 9_223_372_036_854_775_807]

        if name != :inspect_offer do
          transaction? true

          argument :scope_ids, {:array, :uuid},
            allow_nil?: false,
            constraints: [nil_items?: false]

          argument :expected_revision, :integer, allow_nil?: false, constraints: [min: 0]
        end

        if name == :replace_offer do
          argument :reason, :string,
            allow_nil?: false,
            constraints: [min_length: 1, max_length: 500]
        end

        run fn input, context -> offer(input.arguments, context.actor) end
      end
    end
  end

  policies do
    policy action(:read) do
      forbid_unless {Kura.Library.Actor, kinds: [:operator]}
      authorize_if expr(source_site == ^actor(:source_site))
    end

    policy action([:inspect_offer, :replace_offer, :confirm_offer]) do
      authorize_if {Actor, kinds: [:operator]}
    end
  end

  attributes do
    uuid_v7_primary_key :id
    attribute :source_site, :string, allow_nil?: false
    attribute :wp_product_id, :integer, allow_nil?: false
    attribute :wp_variation_id, :integer, allow_nil?: false, default: 0
    attribute :withdrawal_confirmed, :boolean, allow_nil?: false, default: false
    timestamps()
  end

  relationships do
    belongs_to :scope, PublicationScope, allow_nil?: false
  end

  identities do
    identity :offer_scope, [:source_site, :wp_product_id, :wp_variation_id, :scope_id]
  end

  defp offer(args, actor) do
    key =
      Map.take(args, [:wp_product_id, :wp_variation_id])
      |> Map.put(:source_site, actor.source_site)

    if actor.action != :inspect_offer do
      # Serialize first publication too, when there are no mapping rows to lock.
      Kura.Repo.query!("SELECT pg_advisory_xact_lock(303, $1::int)", [:erlang.phash2(key)])
    end

    latest =
      MappingRevision
      |> Ash.Query.filter(^Map.to_list(key))
      |> Ash.Query.sort(revision: :desc)
      |> Ash.Query.limit(1)
      |> Ash.read_one!(authorize?: false)

    current =
      Map.merge(
        key,
        if(latest,
          do: Map.take(latest, [:revision, :scope_ids]),
          else: %{revision: 0, scope_ids: []}
        )
      )

    pending =
      __MODULE__
      |> Ash.Query.filter(^Map.to_list(key))
      |> Ash.Query.filter(status == :inactive and withdrawal_confirmed == false)

    case actor.action do
      :confirm_offer ->
        if current.revision > 0 and args.expected_revision == current.revision and
             Enum.sort(args.scope_ids) == current.scope_ids do
          for row <- Ash.read!(pending, authorize?: false) do
            Ash.update!(row, %{}, action: :confirm_withdrawal, authorize?: false)
          end

          {:ok, Map.put(current, :withdrawal_pending, false)}
        else
          {:error, "checkout does not match the approved revision"}
        end

      :inspect_offer ->
        scopes =
          PublicationScope
          |> Ash.Query.filter(publication.status == :published)
          |> Ash.read!(load: [:publication], authorize?: false)

        options =
          Enum.map(
            scopes,
            &%{id: &1.id, title: &1.publication.title, key: &1.key, format: &1.format}
          )

        {:ok,
         Map.merge(current, %{
           options: options,
           withdrawal_pending: Ash.exists?(pending, authorize?: false)
         })}

      :replace_offer ->
        ids = Enum.sort(args.scope_ids)

        cond do
          args.expected_revision != current.revision ->
            {:error, "stale revision"}

          ids != Enum.uniq(ids) or not eligible?(ids) ->
            {:error, "invalid or unpublished scope"}

          true ->
            replace_rows(key, ids)
            result = Map.merge(key, %{revision: current.revision + 1, scope_ids: ids})

            Ash.create!(
              MappingRevision,
              Map.merge(result, %{operator: actor.ref, reason: args.reason}),
              action: :record,
              authorize?: false
            )

            {:ok, Map.put(result, :withdrawal_pending, Ash.exists?(pending, authorize?: false))}
        end
    end
  end

  defp eligible?(ids) do
    scopes = PublicationScope |> Ash.Query.filter(id in ^ids) |> Ash.read!(authorize?: false)
    parents = Enum.map(scopes, & &1.publication_id) |> Enum.uniq()

    published =
      Publication
      |> Ash.Query.filter(id in ^parents and status == :published)
      |> Ash.Query.sort(:id)
      |> Ash.read!(lock: :for_update, authorize?: false)

    length(scopes) == length(ids) and length(published) == length(parents)
  end

  defp replace_rows(key, ids) do
    rows = __MODULE__ |> Ash.Query.filter(^Map.to_list(key)) |> Ash.read!(authorize?: false)

    for row <- rows do
      cond do
        row.status == :active and row.scope_id not in ids ->
          Ash.update!(row, %{}, action: :deactivate, authorize?: false)

        row.status == :inactive and row.scope_id in ids ->
          Ash.update!(row, %{}, action: :reactivate, authorize?: false)

        true ->
          :ok
      end
    end

    for id <- ids -- Enum.map(rows, & &1.scope_id) do
      Ash.create!(__MODULE__, Map.put(key, :scope_id, id),
        action: :create_mapping,
        authorize?: false
      )
    end
  end
end
