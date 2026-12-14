defmodule Kura.Library.Catalogue do
  @moduledoc "Signed staff operations on the single Kura catalogue."
  alias Kura.Library.{Actor, Publication, PublicationFile, PublicationScope, Verification}
  require Ash.Query
  require Logger

  @metadata ~w(title author description language cover_url)
  @transitions %{"publish" => :publish, "archive" => :archive, "republish" => :republish}
  @fields %{
    "create" => @metadata,
    "edit" => ["id" | @metadata],
    "scope" => ~w(publication_id key format),
    "register" => ~w(scope_id size_bytes),
    "check" => ["id"],
    "release" => ["id"],
    "replace" => ["id"],
    "publish" => ["id"],
    "archive" => ["id"],
    "republish" => ["id"]
  }

  def run(actor, "list", input, _) when map_size(input) == 0 do
    query =
      Publication |> Ash.Query.select([:title, :status]) |> Ash.Query.sort(title: :asc, id: :asc)

    with {:ok, rows} <- Ash.read(query, actor: actor) do
      {:ok, %{publications: Enum.map(rows, &Map.take(&1, [:id, :title, :status]))}}
    else
      _ -> {:error, :read_failed}
    end
  end

  def run(actor, "details", %{"id" => id} = input, _)
      when map_size(input) == 1 and is_binary(id) do
    files = Ash.Query.sort(PublicationFile, version: :desc)

    with {:ok, pub} <- Ash.get(Publication, id, actor: actor, load: [scopes: [files: files]]) do
      scopes =
        for scope <- pub.scopes do
          versions =
            Enum.map(scope.files, &Map.take(&1, [:id, :version, :size_bytes, :status, :sha256]))

          Map.put(Map.take(scope, [:id, :key, :format]), :files, versions)
        end

      {:ok,
       Map.put(
         Map.take(pub, [:id, :title, :author, :description, :language, :cover_url, :status]),
         :scopes,
         scopes
       )}
    else
      _ -> {:error, :read_failed}
    end
  end

  def run(%Actor{kind: :operator} = actor, command, input, reason) do
    with fields when is_list(fields) <- @fields[command],
         true <- Map.keys(input) -- fields == [],
         true <- Enum.all?(Map.drop(input, ["size_bytes"]), fn {_, value} -> is_binary(value) end),
         true <- is_binary(reason) and byte_size(reason) <= 500 and String.trim(reason) != "",
         {:ok, record} <- mutate(actor, command, input, reason) do
      result = Map.take(record, [:id, :status, :scope_id, :publication_id, :version])

      Logger.info(fn ->
        Jason.encode!(%{
          catalogue: command,
          operator: actor.ref,
          site: actor.source_site,
          reason: reason,
          target: result,
          at: DateTime.utc_now()
        })
      end)

      {:ok, Map.take(record, [:id, :status, :upload_url])}
    else
      {:error, code} when is_atom(code) -> {:error, code}
      _ -> {:error, :invalid_operation}
    end
  end

  defp mutate(actor, command, %{"title" => title} = input, _)
       when command in ["create", "edit"] and is_binary(title) do
    attrs = Map.take(input, @metadata)

    with true <-
           String.trim(title) != "" and String.trim(Map.get(input, "language", "af")) != "" and
             valid_cover?(attrs["cover_url"]) do
      if command == "create" do
        Ash.create(Publication, attrs,
          action: :create_draft,
          actor: %{actor | action: :create_draft}
        )
      else
        with {:ok, id} <- Map.fetch(input, "id"),
             {:ok, pub} <- Ash.get(Publication, id, actor: actor) do
          Ash.update(pub, attrs, action: :edit_metadata, actor: %{actor | action: :edit_metadata})
        end
      end
    end
  end

  defp mutate(actor, "scope", input, _) do
    Ash.create(PublicationScope, input,
      action: :create_scope,
      actor: %{actor | action: :create_scope}
    )
  end

  defp mutate(actor, command, %{"id" => id}, _) when is_map_key(@transitions, command) do
    action = @transitions[command]

    with {:ok, pub} <- Ash.get(Publication, id, actor: actor) do
      Ash.update(pub, %{}, action: action, actor: %{actor | action: action})
    end
  end

  defp mutate(actor, "register", %{"scope_id" => id, "size_bytes" => size}, _)
       when is_integer(size) and size > 0 do
    if size <= Verification.max_bytes() do
      Kura.Repo.transact(fn ->
        with {:ok, scope} <- Ash.get(PublicationScope, id, actor: actor, lock: :for_update),
             {:ok, last} <-
               Ash.max(Ash.Query.filter(PublicationFile, scope_id == ^scope.id), :version,
                 actor: actor
               ) do
          version = (last || 0) + 1

          key =
            "publications/#{scope.publication_id}/#{scope.id}/#{version}/#{Ecto.UUID.generate()}.#{scope.format}"

          attrs = %{
            scope_id: scope.id,
            version: version,
            size_bytes: size,
            object_key: key,
            mime_type: Verification.mime_type(scope.format)
          }

          with {:ok, %{url: url}} <- Kura.Storage.R2.sign_upload(key, size),
               {:ok, file} <-
                 Ash.create(PublicationFile, attrs,
                   action: :create_upload,
                   actor: %{actor | action: :create_upload}
                 ) do
            {:ok, Map.put(file, :upload_url, url)}
          end
        end
      end)
    else
      {:error, :too_large}
    end
  end

  defp mutate(actor, "check", %{"id" => id}, _) do
    # Only the stored pending file goes to the verifier. No caller supplies verification evidence.
    with {:ok, %{status: :pending}} <- Ash.get(PublicationFile, id, actor: actor) do
      case Kura.Library.verify_object(id, actor: %{actor | kind: :system, action: :verify_object}) do
        {:ok, file} -> {:ok, file}
        _ -> {:error, :verification_unavailable}
      end
    else
      _ -> {:error, :invalid_operation}
    end
  end

  defp mutate(actor, command, %{"id" => id}, reason) when command in ["release", "replace"] do
    with {:ok, file} <- Ash.get(PublicationFile, id, actor: actor) do
      if command == "release" do
        Ash.update(file, %{}, action: :release, actor: %{actor | action: :release})
      else
        Kura.Library.replace_file(file.scope_id, file.id, reason,
          actor: %{actor | action: :replace_file}
        )
      end
    end
  end

  defp mutate(_, _, _, _), do: {:error, :invalid_operation}

  defp valid_cover?(url) when url in [nil, ""], do: true

  defp valid_cover?(url) when is_binary(url) do
    match?(
      %URI{scheme: "https", host: host, userinfo: nil} when host not in [nil, ""],
      URI.parse(url)
    )
  end

  defp valid_cover?(_), do: false
end
