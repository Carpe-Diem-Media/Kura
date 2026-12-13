defmodule Kura.Accounts do
  use Ash.Domain,
    otp_app: :kura

  resources do
    resource Kura.Accounts.Token
    resource Kura.Accounts.User
  end
end
