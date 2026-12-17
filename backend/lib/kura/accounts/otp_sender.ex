defmodule Kura.Accounts.OtpSender do
  @moduledoc "Native OTP delivery to isolated mailboxes or approved development recipients."
  use AshAuthentication.Sender

  alias Kura.Accounts.ElasticEmail

  def enabled? do
    case Application.get_env(:kura, :otp_delivery) do
      :elastic_email -> ElasticEmail.enabled?()
      mode -> mode in [:local, :test]
    end
  end

  def allowed?(login) do
    Application.get_env(:kura, :otp_delivery) != :elastic_email or
      ElasticEmail.allowed?(to_string(login.email))
  end

  def message(code) do
    %{
      subject: "Kura | Verifikasiekode / Verification code",
      body: """
      Kura

      #{code}

      Jou verifikasiekode is vyf minute geldig. Moet dit met niemand deel nie.
      Ignoreer hierdie e-pos as jy nie die kode aangevra het nie.

      Your verification code is valid for five minutes. Do not share it with anyone.
      If you did not request this code, ignore this email.
      """
    }
  end

  @impl true
  def send(login, code, opts) do
    result = deliver(login, code)

    # The strategy also returns :ok if token generation failed before calling us.
    if result == :ok and is_reference(opts[:source_context][:delivery_ref]) do
      send(self(), {:otp_accepted, opts[:source_context][:delivery_ref]})
    end

    result
  end

  defp deliver(login, code) do
    email = to_string(login.email)

    case Application.get_env(:kura, :otp_delivery) do
      :elastic_email ->
        ElasticEmail.deliver(email, message(code))

      :test ->
        send(self(), {:kura_otp, email, code})
        :ok

      :local ->
        Phoenix.PubSub.local_broadcast(Kura.PubSub, "mailbox:" <> email, {:kura_otp, code})

      _ ->
        {:error, :delivery_disabled}
    end
  end
end
