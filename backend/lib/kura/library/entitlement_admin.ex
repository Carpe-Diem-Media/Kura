defmodule Kura.Library.EntitlementAdmin do
  alias Kura.Accounts.{Login, User}
  alias Kura.Library.{Entitlement, EntitlementChange, PublicationScope}
  require Ash.Query

  def run(actor, "lookup", %{"identity" => value} = input, _)
      when map_size(input) == 1 and is_binary(value) do
    with {:ok, id, login} <- identify(actor, String.trim(value)),
         {:ok, %User{} = user} <- reader(actor, id),
         {:ok, grants} <- grants(actor, id) |> Ash.read(),
         {:ok, rows} <-
           Ash.load(
             grants,
             [
               scope: :publication,
               changes:
                 Ash.Query.sort(EntitlementChange, inserted_at: :desc) |> Ash.Query.limit(10)
             ],
             actor: actor
           ),
         {:ok, scopes} <-
           Ash.read(Ash.Query.filter(PublicationScope, publication.status == :published),
             load: :publication,
             actor: actor
           ) do
      active =
        for g <- rows,
            g.status == :active and user.status == :active,
            into: MapSet.new(),
            do: g.scope_id

      {:ok,
       %{
         id: id,
         email: login && to_string(login.email),
         status: user.status,
         store_id: user.wp_user_id,
         store_disabled: user.store_disabled,
         grants: Enum.map(rows, &grant_info(&1, active)),
         scopes: scopes |> Enum.map(&scope_info/1) |> Enum.sort_by(& &1.title)
       }}
    else
      {:ok, nil} -> {:error, :not_found}
      _ -> {:error, :read_failed}
    end
  end

  def run(
        actor,
        command,
        %{"reader" => reader, "target" => target, "operation" => operation} = input,
        reason
      )
      when command in ["grant", "revoke"] and map_size(input) == 3 and is_binary(reason) and
             byte_size(reason) <= 500 do
    with true <- String.trim(reason) != "",
         {:ok, id} <- uuid(reader),
         {:ok, target} <- uuid(target),
         {:ok, ref} <- uuid(operation),
         {:ok, %User{}} <- reader(actor, id),
         attrs = %{reason: reason, correlation_ref: "staff:" <> ref},
         {:ok, %Entitlement{} = grant} <- change(actor, command, id, target, attrs) do
      {:ok, Map.take(grant, [:id, :status])}
    else
      _ -> {:error, :invalid_operation}
    end
  end

  def run(_, _, _, _), do: {:error, :invalid_operation}

  defp uuid(value) when byte_size(value) == 36, do: Ecto.UUID.cast(value)
  defp uuid(_), do: :error

  defp identify(actor, value) do
    case uuid(value) do
      {:ok, id} ->
        with {:ok, login} <- login(actor, %{reader: id}), do: {:ok, id, login}

      :error ->
        with {:ok, %Login{} = login} <- login(actor, %{email: value}),
             do: {:ok, login.user_id, login}
    end
  end

  defp login(actor, args),
    do:
      Login
      |> Ash.Query.for_read(:staff_login, args, actor: %{actor | action: :staff_login})
      |> Ash.read_one()

  defp reader(actor, id),
    do:
      User
      |> Ash.Query.for_read(:staff_reader, %{reader: id}, actor: %{actor | action: :staff_reader})
      |> Ash.read_one()

  defp grants(actor, id),
    do:
      Ash.Query.for_read(Entitlement, :staff_grants, %{reader: id},
        actor: %{actor | action: :staff_grants}
      )

  defp change(actor, "grant", id, scope, attrs) do
    Ash.create(
      Entitlement,
      Map.merge(attrs, %{user_id: id, scope_id: scope, source_ref: attrs.correlation_ref}),
      action: :grant_manual,
      actor: %{actor | action: :grant_manual}
    )
  end

  defp change(actor, "revoke", id, target, attrs) do
    with {:ok, %Entitlement{} = grant} <-
           grants(actor, id) |> Ash.Query.filter(id == ^target) |> Ash.read_one() do
      grant
      |> Ash.Changeset.for_update(:revoke, attrs, actor: %{actor | action: :revoke})
      |> Ash.Changeset.filter(user_id: id)
      |> Ash.update()
    end
  end

  defp scope_info(scope),
    do: %{id: scope.id, title: scope.publication.title, format: scope.format, key: scope.key}

  defp grant_info(grant, active) do
    history = Enum.map(grant.changes, &Map.take(&1, [:kind, :actor_ref, :reason, :inserted_at]))

    grant
    |> Map.take([:id, :source_kind, :status, :granted_at, :revoked_at, :operator_block])
    |> Map.merge(%{
      scope: scope_info(grant.scope),
      effective: MapSet.member?(active, grant.scope_id),
      history: history
    })
  end
end
