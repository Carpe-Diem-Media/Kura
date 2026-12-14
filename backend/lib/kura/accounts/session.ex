defmodule Kura.Accounts.Session do
  alias AshAuthentication.{Jwt, TokenResource.Actions}
  alias Kura.Accounts.{Token, User}

  def authenticate(token) do
    with {:ok,
          %{
            "purpose" => "reader",
            "kura_issuer" => "kura",
            "kura_audience" => "reader-api",
            "sub" => sub,
            "jti" => jti
          }, User} <- Jwt.verify(token, User),
         {:ok, [%{subject: ^sub}]} <- Actions.get_token(Token, %{jti: jti, purpose: "reader"}),
         {:ok, %User{status: :active} = user} <-
           AshAuthentication.subject_to_user(sub, User) do
      {:ok, user}
    else
      _ -> :error
    end
  end

  def logout(token), do: Actions.revoke(Token, token, store_all_tokens?: true)
end
