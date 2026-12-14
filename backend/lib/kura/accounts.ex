defmodule Kura.Accounts do
  use Ash.Domain,
    otp_app: :kura

  resources do
    resource Kura.Accounts.Login
    resource Kura.Accounts.Token
    resource Kura.Accounts.User
  end
end
