defmodule Kura.Secrets do
  use AshAuthentication.Secret

  def secret_for([:authentication, :tokens, :signing_secret], resource, _opts, _context)
      when resource in [Kura.Accounts.User, Kura.Accounts.Login] do
    Application.fetch_env(:kura, :token_signing_secret)
  end
end
