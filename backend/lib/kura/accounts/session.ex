defmodule Kura.Accounts.Session do
  alias AshAuthentication.{Jwt, TokenResource.Actions}
  alias Kura.Accounts.{Token, User, VerifiedEvent}
  alias Kura.Repo

  def issue(actor, started) do
    with {:ok, session} <- exchange(actor, started), do: {:ok, session.access_token}
  end

  def exchange(
        %VerifiedEvent{action: :register_verified, source_site: site, wp_user_id: id} = actor,
        started
      ) do
    Repo.transaction(fn ->
      # Serialize absent identities as well as existing rows. Security updates
      # take the same user row lock before revoking the subject's tokens.
      Repo.query!("SELECT pg_advisory_xact_lock($1::bigint)", [id])
      reader = %{actor | action: :for_session}

      with {:ok, existing} <- Ash.read_one(User, action: :for_session, actor: reader),
           {:ok, %User{status: :active} = user} <- resolve(existing, actor),
           true <-
             is_nil(user.security_changed_at) or
               DateTime.to_unix(user.security_changed_at, :microsecond) < started,
           {:ok, token, %{"exp" => expires}} <-
             Jwt.token_for_user(user, %{"kura_issuer" => site, "kura_audience" => "reader-api"},
               purpose: :reader
             ) do
        %{access_token: token, token_type: "Bearer", account_id: user.id, expires_at: expires}
      else
        _ -> Repo.rollback(:denied)
      end
    end)
  end

  defp resolve(nil, actor), do: Kura.Integrations.Apply.register(actor)
  defp resolve(user, _), do: {:ok, user}

  def authenticate(token) do
    site = Application.fetch_env!(:kura, :source_site)

    with {:ok,
          %{
            "purpose" => "reader",
            "kura_issuer" => ^site,
            "kura_audience" => "reader-api",
            "sub" => sub,
            "jti" => jti
          }, User} <- Jwt.verify(token, User),
         {:ok, [%{subject: ^sub}]} <- Actions.get_token(Token, %{jti: jti, purpose: "reader"}),
         {:ok, %User{source_site: ^site, status: :active} = user} <-
           AshAuthentication.subject_to_user(sub, User) do
      {:ok, user}
    else
      _ -> :error
    end
  end

  def logout(token), do: Actions.revoke(Token, token, store_all_tokens?: true)
end
