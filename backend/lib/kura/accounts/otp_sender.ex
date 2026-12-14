defmodule Kura.Accounts.OtpSender do
  @moduledoc "Isolated mailbox delivery. No production mail transport is configured."
  use AshAuthentication.Sender

  @impl true
  def send(login, code, _opts) do
    email = to_string(login.email)

    case Application.get_env(:kura, :otp_delivery) do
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
