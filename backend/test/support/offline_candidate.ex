defmodule Kura.OfflineCandidate do
  @moduledoc "Fixture-only proof of the approved 30-day offline policy."
  def issue(user, installation, now, private_key) do
    with {:ok, catalogue} <- Kura.Library.Reader.snapshot(user) do
      {:ok, Kura.Library.Offline.sign(catalogue, user.id, installation, now, private_key)}
    end
  end

  def allows?({payload, signature}, public_key, account, installation, now, file) do
    with true <- :crypto.verify(:eddsa, :none, payload, signature, [public_key, :ed25519]),
         {:ok,
          %{
            "sub" => ^account,
            "installation" => ^installation,
            "iat" => issued,
            "exp" => expiry,
            "catalogue" => %{"publications" => publications}
          }} <- Jason.decode(payload),
         true <- issued <= now and now < expiry do
      publications
      |> Enum.flat_map(& &1["scopes"])
      |> Enum.any?(fn scope ->
        scope["id"] == file.scope_id and
          Map.take(scope["file"] || %{}, ["id", "version", "sha256"]) == %{
            "id" => file.id,
            "version" => file.version,
            "sha256" => file.sha256
          }
      end)
    else
      _ -> false
    end
  end
end
