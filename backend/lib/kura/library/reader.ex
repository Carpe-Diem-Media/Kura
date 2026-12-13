defmodule Kura.Library.Reader do
  alias Kura.Accounts.User
  alias Kura.Library
  alias Kura.Library.PublicationFile
  require Ash.Query

  def snapshot(%User{id: id} = actor) when is_binary(id) do
    Kura.Repo.transact(fn ->
      # Keep the account, rights and releases at the same point in time.
      unless Application.get_env(:kura, Kura.Repo)[:pool] == Ecto.Adapters.SQL.Sandbox,
        do: Kura.Repo.query!("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ", [])

      with {:ok, scopes} <- Library.owned_scopes(actor: actor, query: [sort: [id: :asc]]),
           {:ok, true} <- active_customer(scopes, id),
           {:ok, loaded} <- load_owned(scopes) do
        {:ok, %{complete: true, publications: publications(loaded)}}
      else
        {:ok, false} -> {:error, :denied}
        {:error, _} -> {:error, :unavailable}
      end
    end)
  rescue
    DBConnection.ConnectionError -> {:error, :unavailable}
  end

  def snapshot(_), do: {:error, :denied}

  # A nonempty owned query already proved the account is active.
  defp active_customer([_ | _], _id), do: {:ok, true}

  defp active_customer([], id) do
    User |> Ash.Query.filter(id == ^id and status == :active) |> Ash.exists(authorize?: false)
  end

  # Only expand rows returned by the customer policy. Related resources
  # otherwise require an operator and must never be serialized directly.
  defp load_owned(scopes) do
    files =
      PublicationFile
      |> Ash.Query.filter(status == :available)
      |> Ash.Query.select([:version, :size_bytes, :sha256, :mime_type, :scope_id])

    Ash.load(scopes, [:publication, files: files], authorize?: false)
  end

  defp publications(scopes) do
    scopes
    |> Enum.group_by(& &1.publication)
    |> Enum.map(fn {publication, owned} ->
      publication
      |> Map.take([:id, :title, :author, :description, :language, :cover_url, :status])
      |> Map.put(:scopes, Enum.map(owned, &scope/1))
    end)
    |> Enum.sort_by(& &1.id)
  end

  defp scope(scope) do
    base = Map.take(scope, [:id, :format, :key])

    case scope.files do
      [] -> Map.merge(base, %{availability: :unavailable, file: nil})
      [file] -> Map.merge(base, %{availability: :available, file: metadata(file, :id)})
    end
  end

  def download(%User{} = actor, id) do
    with {:ok, uuid} <- Ecto.UUID.cast(id),
         {:ok, %PublicationFile{} = file} <- Library.authorize_download(uuid, actor: actor) do
      with {:ok, link} <- Kura.Storage.R2.sign(file.object_key) do
        {:ok, Map.merge(metadata(file, :file_id), link)}
      end
    else
      {:error, %Ash.Error.Unknown{}} -> {:error, :unavailable}
      _ -> {:error, :denied}
    end
  end

  def download(_, _), do: {:error, :denied}

  defp metadata(file, id_field) do
    file |> Map.take([:version, :size_bytes, :sha256, :mime_type]) |> Map.put(id_field, file.id)
  end
end
