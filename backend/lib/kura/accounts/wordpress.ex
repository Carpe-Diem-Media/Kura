defmodule Kura.Accounts.Wordpress do
  @moduledoc "Redeem an explicit ownership claim. The store cannot issue Kura sessions."
  alias Kura.Accounts.VerifiedEvent

  # The launch envelope cannot redeem a claim. The app needs the originating
  # reader session and a fresh mailbox proof to redeem the separate claim.
  def launch(login, id, token) do
    with %{origin: "https://" <> _ = origin, key: key} when byte_size(key) >= 32 <-
           Application.get_env(:kura, :identity) do
      iv = :crypto.strong_rand_bytes(12)

      payload =
        Jason.encode!(%{
          id: id,
          email: to_string(login.email),
          expires: System.system_time(:second) + 300
        })

      {cipher, tag} =
        :crypto.crypto_one_time_aead(
          :aes_256_gcm,
          :crypto.hash(:sha256, key),
          iv,
          payload,
          "connect." <> Application.fetch_env!(:kura, :source_site),
          true
        )

      ticket = Base.url_encode64(iv <> tag <> cipher, padding: false)

      {:ok,
       %{
         state: "pending",
         attempt: mac("attempt." <> login.user_id <> id <> token),
         url: origin <> "/wp-admin/admin-post.php?action=kura_connect&ticket=" <> ticket
       }}
    else
      _ -> :error
    end
  end

  def matches?(%{change_id: id, requested_at: at} = login, token, attempt)
      when is_binary(id) and is_binary(attempt) do
    DateTime.diff(DateTime.utc_now(), at) < 300 and
      Plug.Crypto.secure_compare(mac("attempt." <> login.user_id <> id <> token), attempt)
  end

  def matches?(_, _, _), do: false

  def redeem_browser(login),
    do: redeem(mac("browser." <> login.change_id), to_string(login.email))

  defp mac(data),
    do:
      Base.url_encode64(
        :crypto.mac(:hmac, :sha256, Application.fetch_env!(:kura, :identity).key, data),
        padding: false
      )

  def redeem(code, email) when is_binary(code) and is_binary(email) do
    with true <- Regex.match?(~r/\A[A-Za-z0-9_-]{43}\z/, code),
         %{origin: "https://" <> _ = origin, key: key}
         when is_binary(key) and byte_size(key) >= 32 <-
           Application.get_env(:kura, :identity),
         site when is_binary(site) and site != "" <- Application.get_env(:kura, :source_site),
         body = Jason.encode!(%{email: email, code: code, time: System.system_time(:second)}),
         signature =
           Base.url_encode64(:crypto.mac(:hmac, :sha256, key, "redeem." <> body), padding: false),
         headers = [{"content-type", "application/json"}, {"x-kura-signature", signature}],
         opts = [
           body: body,
           headers: headers,
           retry: false,
           redirect: false,
           receive_timeout: 5000,
           connect_options: [timeout: 2000],
           finch: [pool_timeout: 1000, request_timeout: 5000]
         ],
         {:ok, %{status: 200, body: %{"site" => ^site, "user_id" => id, "account" => account}}}
         when is_integer(id) and id in 1..9_223_372_036_854_775_807 <-
           Req.post(
             origin <> "/wp-json/kura/v1/redeem",
             opts ++ Application.get_env(:kura, :identity_http, [])
           ),
         {:ok, %{"access" => "active"}} <- Kura.Integrations.Apply.account(account, id) do
      {:ok, %VerifiedEvent{source_site: site, wp_user_id: id, action: :register_verified},
       account}
    else
      {:ok, %{status: 401}} -> :unconfirmed
      _ -> :error
    end
  end

  def redeem(_, _), do: :error
end
