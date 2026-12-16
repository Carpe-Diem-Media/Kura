defmodule Kura.Library.Offline do
  @moduledoc "Sign the exact complete reader snapshot with the development fixture key."

  def library(user, [installation]) when is_binary(installation) do
    if Regex.match?(~r/\A[A-Za-z0-9_-]{43}\z/, installation) do
      with {:ok, catalogue} <- Kura.Library.Reader.snapshot(user),
           {:ok, seed} <- signing_key() do
        catalogue = Map.put(catalogue, :connected, not is_nil(user.wp_user_id))

        {payload, signature} =
          sign(catalogue, user.id, installation, System.system_time(:second), seed)

        {:ok,
         Map.put(catalogue, :offline_authorization, %{
           payload: Base.encode64(payload),
           signature: Base.encode64(signature)
         })}
      end
    else
      {:error, :invalid_installation}
    end
  end

  def library(_, _), do: {:error, :invalid_installation}

  defp signing_key do
    with encoded when is_binary(encoded) <- Application.get_env(:kura, :offline_fixture_seed),
         {:ok, <<_::256>> = seed} <- Base.decode64(encoded) do
      {:ok, seed}
    else
      _ -> {:error, :unavailable}
    end
  end

  def sign(catalogue, account, installation, now, seed) do
    payload =
      Jason.encode!(%{
        sub: account,
        installation: installation,
        iat: now,
        exp: now + 30 * 86400,
        catalogue: catalogue
      })

    {payload, :crypto.sign(:eddsa, :none, payload, [seed, :ed25519])}
  end
end
