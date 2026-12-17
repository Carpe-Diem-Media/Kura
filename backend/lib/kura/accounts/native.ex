defmodule Kura.Accounts.Native do
  @moduledoc "Mailbox verification and explicit activation of a stable reader UUID."
  require Ash.Query
  alias AshAuthentication.{Info, Jwt, Strategy}
  alias Kura.Accounts.{Login, OtpLimit, OtpSender, Session, Token, User, VerifiedEvent, Wordpress}
  alias Kura.Repo

  def request(%{"email" => value}) do
    with {:ok, email} <- normalize(value) do
      request_codes(fn -> {[reserve(email)], nil, :ok} end)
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

  def connect(%User{wp_user_id: id}, _, %{"action" => "start"}) when not is_nil(id),
    do: {:ok, %{state: "connected"}}

  def connect(user, token, %{"action" => "start"}) do
    request_codes(fn ->
      id = Ecto.UUID.generate()

      with %Login{} = login <- current_login(user),
           {:ok, launch} <- Wordpress.launch(login, id, token) do
        {[login], id, {:ok, launch}}
      else
        _ -> Repo.rollback(:denied)
      end
    end)
  end

  def connect(user, token, %{"action" => "cancel", "attempt" => attempt}) do
    transaction(fn ->
      with %Login{} = login <- current_login(user),
           true <- Wordpress.matches?(login, token, attempt) do
        :ok = Token.revoke_all(login)
        close_attempt(login)
      end

      {:ok, %{state: "cancelled"}}
    end)
  end

  def connect(user, token, %{"action" => "confirm", "attempt" => attempt, "otp" => otp}) do
    with true <- valid_code?(otp),
         {:ok, requested} <-
           transaction(fn ->
             with %Login{} = login <- current_login(user),
                  true <- Wordpress.matches?(login, token, attempt),
                  %Login{} <- count_attempt(login) do
               {:ok, login.requested_at}
             else
               _ -> :error
             end
           end) do
      transaction(fn ->
        with %Login{requested_at: ^requested} = login <- current_login(user),
             true <- Wordpress.matches?(login, token, attempt),
             :ok <- verify_code(login, otp),
             {:ok, actor, account} <- Wordpress.redeem_browser(login),
             true <- DateTime.diff(DateTime.utc_now(), requested) < 300 do
          close_attempt(login)
          connect_owner(login, token, actor, account)
        else
          :unconfirmed ->
            close_attempt(current_login(user))
            {:ok, %{state: "expired"}}

          _ ->
            Repo.rollback(:denied)
        end
      end)
    else
      _ -> {:ok, %{state: "expired"}}
    end
  end

  def connect(_, _, _), do: :error

  defp close_attempt(login) do
    Ash.update!(login, %{requested_at: nil, change_id: nil},
      action: :challenge,
      authorize?: false
    )
  end

  defp connect_owner(login, token, actor, account) do
    Repo.query!("SELECT pg_advisory_xact_lock($1::bigint)", [actor.wp_user_id])
    native = lock_user(login.user_id)

    with {:ok, %{id: id}} when id == native.id <- Session.authenticate(token),
         {:ok, imported} <-
           Ash.read_one(User, action: :for_session, actor: %{actor | action: :for_session}) do
      case {native, imported} do
        {%User{wp_user_id: nil}, nil} ->
          case Kura.Integrations.Apply.register(actor, account, native) do
            {:ok, _} -> {:ok, %{state: "connected"}}
            _ -> Repo.rollback(:denied)
          end

        {%User{wp_user_id: nil}, %User{status: :active, store_disabled: false} = retained} ->
          recover_empty(login, native, retained, actor, account)

        {_, %User{id: ^id, store_disabled: false}} ->
          {:ok, %{state: "connected"}}

        _ ->
          {:ok, %{state: "support"}}
      end
    else
      _ -> Repo.rollback(:denied)
    end
  end

  defp recover_empty(login, native, retained, actor, account) do
    alias Kura.Library.{Entitlement, EntitlementChange}
    alias Kura.Accounts.SecurityAction

    history =
      Ash.Query.filter(EntitlementChange, old_user_id == ^native.id or new_user_id == ^native.id)

    if Ash.exists?(Ash.Query.filter(Login, user_id == ^retained.id), authorize?: false) or
         Ash.exists?(Ash.Query.filter(Entitlement, user_id == ^native.id), authorize?: false) or
         Ash.exists?(history, authorize?: false) do
      {:ok, %{state: "support"}}
    else
      with {:ok, reader} <-
             Kura.Integrations.Apply.apply_account(retained, account, actor.source_site, true),
           {:ok, _} <-
             Ash.update(native, %{},
               action: :disable,
               actor: %SecurityAction{action: :disable, user_id: native.id}
             ),
           {:ok, released} <-
             Ash.update(login, %{},
               action: :release,
               actor: %SecurityAction{action: :release, user_id: native.id}
             ),
           :ok <- bind(released, reader),
           {:ok, session} <- issue(reader, login) do
        {:ok, %{state: "connected", session: session}}
      else
        _ -> Repo.rollback(:denied)
      end
    end
  end

  def request_change(user, %{"email" => value}) do
    with {:ok, email} <- normalize(value) do
      request_codes(fn ->
        with %Login{} = current <- current_login(user),
             %Login{user_id: nil} = target <- reserve(email) do
          {[current, target], Ecto.UUID.generate(), :ok}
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
    with true <- OtpSender.enabled?(),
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

  # Commit both budgets and supersede previous challenges before any network I/O.
  # A failed second send rolls back both new tokens, never the send charges.
  defp request_codes(prepare) do
    reservation =
      transaction(fn ->
        {logins, change_id, result} = prepare.()
        unless Enum.all?(logins, &OtpSender.allowed?/1), do: Repo.rollback(:denied)
        {Enum.map(logins, &OtpLimit.charge/1), change_id, result}
      end)

    with {charged, change_id, result} <- reservation do
      transaction(fn ->
        logins = Enum.map(charged, &lock_reservation/1)
        Enum.each(logins, &request_code(&1, change_id))
        result
      end)
    end
  end

  defp lock_reservation(login) do
    %{sends: sends, window_start: start, user_id: owner} = login

    case mailbox(login.email) do
      %Login{sends: ^sends, window_start: ^start, user_id: ^owner, requested_at: nil} = locked ->
        locked

      _ ->
        Repo.rollback(:superseded)
    end
  end

  defp request_code(login, change_id) do
    ref = make_ref()

    case Strategy.action(Info.strategy!(Login, :otp), :request, %{email: login.email},
           actor: login,
           context: %{change_id: change_id, delivery_ref: ref}
         ) do
      :ok ->
        receive do
          {:otp_accepted, ^ref} -> :ok
        after
          0 -> Repo.rollback(:delivery_failed)
        end

      _ ->
        Repo.rollback(:delivery_failed)
    end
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
       %{
         access_token: token,
         token_type: "Bearer",
         account_id: user.id,
         connected: not is_nil(user.wp_user_id),
         expires_at: expires
       }}
    else
      _ -> Repo.rollback(:denied)
    end
  end

  defp issue(_, _), do: Repo.rollback(:denied)
end
