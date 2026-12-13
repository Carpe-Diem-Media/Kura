defmodule Kura.OfflineCandidate do
  @moduledoc "Fixture-only proof of the proposed 30-day offline policy."
  @validity 30 * 86400

  def issue(user, installation, now, private_key) do
    with {:ok, %{complete: true, publications: publications}} <-
           Kura.Library.Reader.snapshot(user) do
      scopes =
        for publication <- publications, scope <- publication.scopes do
          %{id: scope.id, file: scope.file && Map.take(scope.file, [:id, :version, :sha256])}
        end

      payload =
        Jason.encode!(%{
          sub: user.id,
          installation: installation,
          iat: now,
          exp: now + @validity,
          scopes: scopes
        })

      {:ok, {payload, :crypto.sign(:eddsa, :none, payload, [private_key, :ed25519])}}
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
            "scopes" => scopes
          }} <- Jason.decode(payload),
         true <- issued <= now and now < expiry do
      Enum.any?(scopes, fn scope ->
        scope["id"] == file.scope_id and
          scope["file"] == %{"id" => file.id, "version" => file.version, "sha256" => file.sha256}
      end)
    else
      _ -> false
    end
  end
end
