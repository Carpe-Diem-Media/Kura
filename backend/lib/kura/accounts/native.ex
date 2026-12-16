defmodule Kura.Accounts.Native do
  @moduledoc "Mailbox verification and explicit activation of a stable reader UUID."
  require Ash.Query
  alias AshAuthentication.{Info, Jwt, Strategy}
  alias Kura.Accounts.{Login, Session, Token, User, VerifiedEvent, Wordpress}
  alias Kura.Repo

  def request(%{"email" => value}) do
    with {:ok, email} <- normalize(value) do
      transaction(fn -> request_code(reserve(email), nil) end)
    end
  end

  def request(_), do: :error

  def verify(%{"email" => value, "otp" => otp} = params) do
    with {:ok, email} <- normalize(value),
         true <- valid_code?(otp),
         {:ok, requested} <- attempt(fn -> mailbox(email) end, :login) do
      transaction(fn ->
        with %Login{requested_at: ^requested, change_id: nil} = login <- mailbox(email),
             :ok <- verify_code(login, otp),
             {:ok, user} <- owner(login, params["store_claim"]),
             :ok <- bind(login, user),
             :ok <- maybe_revoke(user, params["recover"] == true) do
          issue(user, login)
        else
          _ -> Repo.rollback(:denied)
        end
      end)
    else
      _ -> :error
    end
  end

  def verify(_), do: :error

  def request_change(user, %{"email" => value}) do
    with {:ok, email} <- normalize(value) do
      transaction(fn ->
        change_id = Ecto.UUID.generate()

        with %Login{} = current <- current_login(user),
             %Login{user_id: nil} = target <- reserve(email),
             # Check the second budget before delivering anything to the first mailbox.
             true <- Kura.Accounts.OtpLimit.available?(target),
             :ok <- request_code(current, change_id),
             :ok <- request_code(target, change_id) do
          :ok
        else
          _ -> Repo.rollback(:denied)
        end
      end)
    end
  end

  def request_change(_, _), do: :error

  def change(user, token, %{"email" => value, "old_otp" => old, "otp" => new}) do
    with {:ok, email} <- normalize(value),
         true <- valid_code?(old) and valid_code?(new),
         {:ok, requested} <- attempt(fn -> current_login(user) end, :change) do
      transaction(fn ->
        with %Login{requested_at: ^requested, change_id: id} = current when not is_nil(id) <-
               current_login(user),
             %Login{user_id: nil, change_id: ^id} = target <- mailbox(email),
             %Login{} = target <- count_attempt(target),
             :ok <- verify_code(current, old),
             :ok <- verify_code(target, new),
             %User{status: :active} = reader <- lock_user(user.id),
             {:ok, %{id: reader_id}} when reader_id == reader.id <- Session.authenticate(token) do
          actor = %Kura.Accounts.SecurityAction{user_id: reader.id, action: :release}
          Ash.update!(current, %{}, action: :release, actor: actor)
          :ok = bind(target, reader)
          :ok = Token.revoke_all(reader)
          issue(reader, current)
        else
          _ -> Repo.rollback(:denied)
        end
      end)
    else
      _ -> :error
    end
  end

  def change(_, _, _), do: :error

  # A failed AshAuthentication read rolls back its enclosing transaction.
  # Charge the attempt first, then recheck the exact challenge under lock.
  # For a paired change, both proofs share the current mailbox's budget.
  defp attempt(fetch, purpose) do
    transaction(fn ->
      with %Login{requested_at: %DateTime{} = requested} = login <- fetch.(),
           true <- is_nil(login.change_id) == (purpose == :login),
           %Login{} <- count_attempt(login) do
        {:ok, requested}
      else
        _ -> :error
      end
    end)
  end

  defp count_attempt(%Login{attempts: n} = login) when n < 5 do
    Ash.update!(login, %{attempts: n + 1}, action: :challenge, authorize?: false)
  end

  defp count_attempt(_), do: :error

  defp transaction(fun) do
    with delivery when delivery in [:test, :local] <- Application.get_env(:kura, :otp_delivery),
         {:ok, result} <- Repo.transaction(fun) do
      result
    else
      _ -> :error
    end
  end

  defp normalize(value) when is_binary(value) and byte_size(value) <= 254 do
    email = value |> String.trim() |> String.downcase()

    if Regex.match?(~r/\A[^\s@\p{C}]+@[^\s@\p{C}]+\.[^\s@\p{C}]+\z/u, email),
      do: {:ok, email},
      else: :error
  end

  defp normalize(_), do: :error

  defp valid_code?(otp), do: is_binary(otp) and Regex.match?(~r/\A[0-9]{6}\z/, otp)

  # The upsert locks new and existing addresses, including concurrent first requests.
  defp reserve(email),
    do: Ash.create!(Login, %{email: email}, action: :reserve, authorize?: false)

  defp mailbox(email), do: Login |> Ash.Query.filter(email == ^email) |> lock()
  defp current_login(user), do: Login |> Ash.Query.filter(user_id == ^user.id) |> lock()
  defp lock_user(id), do: User |> Ash.Query.filter(id == ^id) |> lock()
  defp lock(query), do: query |> Ash.Query.lock("FOR UPDATE") |> Ash.read_one!(authorize?: false)

  defp request_code(login, change_id) do
    Strategy.action(Info.strategy!(Login, :otp), :request, %{email: login.email},
      actor: login,
      context: %{change_id: change_id}
    )
  end

  defp verify_code(login, code) do
    with {:ok, %Login{id: id}} when id == login.id <-
           Strategy.action(
             Info.strategy!(Login, :otp),
             :sign_in,
             %{email: login.email, otp: code},
             actor: login
           ) do
      :ok
    else
      _ -> :error
    end
  end

  defp owner(%Login{user_id: nil}, nil),
    do: Ash.create(User, %{}, action: :activate, authorize?: false)

  defp owner(login, nil), do: {:ok, lock_user(login.user_id)}

  defp owner(login, code) do
    with {:ok, actor, account} <- Wordpress.redeem(code, to_string(login.email)) do
      claim(actor, account, login.user_id)
    end
  end

  # Commerce registration takes this same lock, including when no user exists yet.
  defp claim(%VerifiedEvent{action: :register_verified} = actor, account, native_id) do
    Repo.query!("SELECT pg_advisory_xact_lock($1::bigint)", [actor.wp_user_id])

    with {:ok, imported} <-
           Ash.read_one(User, action: :for_session, actor: %{actor | action: :for_session}) do
      case {imported, native_id && lock_user(native_id)} do
        {nil, nil} ->
          Kura.Integrations.Apply.register(actor, account)

        {nil, %User{wp_user_id: nil, status: :active} = user} ->
          Kura.Integrations.Apply.register(actor, account, user)

        {%User{status: :active, store_disabled: false} = user, nil} ->
          if Ash.exists?(Ash.Query.filter(Login, user_id == ^user.id), authorize?: false),
            do: :error,
            else: Kura.Integrations.Apply.apply_account(user, account, actor.source_site, true)

        _ ->
          :error
      end
    end
  end

  defp bind(%Login{user_id: nil} = login, user) do
    Ash.update!(login, %{user_id: user.id}, action: :bind, authorize?: false)
    :ok
  end

  defp bind(%Login{user_id: id}, %User{id: id}), do: :ok

  defp maybe_revoke(user, true), do: Token.revoke_all(user)
  defp maybe_revoke(_, false), do: :ok

  defp issue(%User{status: :active} = user, login) do
    started = DateTime.to_unix(login.requested_at, :microsecond)

    with true <-
           is_nil(user.security_changed_at) or
             DateTime.to_unix(user.security_changed_at, :microsecond) < started,
         {:ok, token, %{"exp" => expires}} <-
           Jwt.token_for_user(user, %{"kura_issuer" => "kura", "kura_audience" => "reader-api"},
             purpose: :reader
           ) do
      {:ok,
       %{access_token: token, token_type: "Bearer", account_id: user.id, expires_at: expires}}
    else
      _ -> Repo.rollback(:denied)
    end
  end

  defp issue(_, _), do: Repo.rollback(:denied)
end
