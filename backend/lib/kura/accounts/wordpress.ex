defmodule Kura.Accounts.Wordpress do
  alias Kura.Accounts.{Session, VerifiedEvent}
  @client "kura-reader"

  def start(%{"challenge" => challenge}) do
    with {:ok, config} <- config(),
         true <- opaque?(challenge) do
      data = %{
        site: config.site,
        client: @client,
        callback: config.callback,
        challenge: challenge,
        started: System.system_time(:microsecond),
        nonce: encode(:crypto.strong_rand_bytes(32))
      }

      payload = encode(Jason.encode!(data))
      state = payload <> "." <> sign(config, "start", payload)

      {:ok,
       %{
         state: state,
         url: config.origin <> "/wp-admin/admin-post.php?action=kura_authorize&state=" <> state
       }}
    else
      _ -> :error
    end
  end

  def start(_), do: :error

  def exchange(%{"state" => state, "verifier" => verifier, "code" => code})
      when is_binary(state) and is_binary(verifier) do
    with {:ok, config} <- config(),
         true <- opaque?(code) and byte_size(state) <= 2048,
         true <- Regex.match?(~r/\A[A-Za-z0-9._~-]{43,128}\z/, verifier),
         [payload, mac] <- String.split(state, "."),
         true <- Plug.Crypto.secure_compare(mac, sign(config, "start", payload)),
         {:ok, json} <- Base.url_decode64(payload, padding: false),
         {:ok,
          %{
            "site" => site,
            "client" => @client,
            "callback" => callback,
            "started" => started,
            "challenge" => challenge
          }} <- Jason.decode(json),
         true <- site == config.site and callback == config.callback,
         true <- (System.system_time(:microsecond) - started) in 0..600_000_000,
         true <- Plug.Crypto.secure_compare(challenge, encode(:crypto.hash(:sha256, verifier))),
         {:ok, id} <- redeem(config, state, verifier, code) do
      Session.exchange(
        %VerifiedEvent{source_site: site, wp_user_id: id, action: :register_verified},
        started
      )
    else
      _ -> :error
    end
  end

  def exchange(_), do: :error

  defp redeem(config, state, verifier, code) do
    body =
      Jason.encode!(%{
        state: state,
        verifier: verifier,
        code: code,
        time: System.system_time(:second)
      })

    headers = [
      {"content-type", "application/json"},
      {"x-kura-signature", sign(config, "redeem", body)}
    ]

    opts = Application.get_env(:kura, :identity_http, [])

    case Req.post(
           config.origin <> "/wp-json/kura/v1/redeem",
           [body: body, headers: headers, retry: false, redirect: false, receive_timeout: 5000] ++
             opts
         ) do
      {:ok, %{status: 200, body: %{"site" => site, "user_id" => id}}}
      when site == config.site and is_integer(id) and id in 1..9_223_372_036_854_775_807 ->
        {:ok, id}

      _ ->
        :error
    end
  end

  defp config do
    with %{origin: "https://" <> _, callback: "https://" <> _, key: key} = config
         when is_binary(key) and byte_size(key) >= 32 <- Application.get_env(:kura, :identity),
         site when is_binary(site) and site != "" <- Application.get_env(:kura, :source_site) do
      {:ok, Map.put(config, :site, site)}
    else
      _ -> :error
    end
  end

  defp opaque?(value), do: is_binary(value) and Regex.match?(~r/\A[A-Za-z0-9_-]{43}\z/, value)
  defp encode(data), do: Base.url_encode64(data, padding: false)

  defp sign(config, purpose, data),
    do: encode(:crypto.mac(:hmac, :sha256, config.key, purpose <> "." <> data))
end
