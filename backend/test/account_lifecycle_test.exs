defmodule Kura.AccountLifecycleTest do
  use ExUnit.Case, async: false

  alias Ecto.Adapters.SQL.Sandbox
  alias Kura.Accounts.{Session, User, VerifiedEvent}
  alias Kura.Repo
  alias Kura.TestClaim

  # The two writers must see the same committed account. Limit teardown to
  # this test's newly generated UUIDs and their framework token subjects.
  defp account do
    id = :rand.uniform(9_223_372_036_854_775_807)
    actor = %VerifiedEvent{source_site: "fixture", wp_user_id: id, action: :register_verified}
    user = Ash.create!(User, %{}, action: :register_verified, actor: actor)
    cleanup(user)
    {:ok, _, _} = AshAuthentication.Jwt.token_for_user(user)
    user
  end

  defp cleanup(user) do
    subject = AshAuthentication.user_to_subject(user)

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.query!("DELETE FROM tokens WHERE subject = $1", [subject])

        Repo.query!("UPDATE logins SET user_id = NULL WHERE user_id = $1", [
          Ecto.UUID.dump!(user.id)
        ])

        Repo.query!("DELETE FROM users WHERE id = $1", [Ecto.UUID.dump!(user.id)])
      end)
    end)
  end

  defp transition(user, action) do
    actor = %Kura.Accounts.SecurityAction{user_id: user.id, action: action}

    Ash.update(user, %{}, action: action, actor: actor)
  end

  defp persisted(user) do
    Repo.query!(
      """
      SELECT status, disabled_at, purpose FROM users JOIN tokens ON tokens.subject = $2
      WHERE users.id = $1
      """,
      [Ecto.UUID.dump!(user.id), AshAuthentication.user_to_subject(user)]
    ).rows
  end

  test "competing disable rechecks persisted state after the winning transaction commits" do
    Sandbox.unboxed_run(Repo, fn ->
      user = account()
      other = account()
      parent = self()

      {:ok, {disabled, loser}} =
        Repo.transaction(fn ->
          {:ok, disabled} = transition(user, :disable)

          loser =
            Task.async(fn ->
              Sandbox.unboxed_run(Repo, fn ->
                assert [["active", nil, "user"]] = persisted(user)
                [[pid]] = Repo.query!("SELECT pg_backend_pid()").rows
                send(parent, {:competing, pid})
                transition(user, :disable)
              end)
            end)

          assert_receive {:competing, pid}, 3000
          wait_for_blocked_update(pid, System.monotonic_time(:millisecond) + 3000)
          {disabled, loser}
        end)

      assert {:error, err} = Task.await(loser)
      assert [%Ash.Error.Changes.StaleRecord{}] = err.errors
      assert [["disabled", timestamp, "revocation"]] = persisted(user)
      assert timestamp == DateTime.to_naive(disabled.disabled_at)
      assert [["active", nil, "user"]] = persisted(other)
      assert {:ok, _} = transition(disabled, :reactivate)
      assert [["active", nil, "revocation"]] = persisted(user)
    end)
  end

  defp wait_for_blocked_update(
         pid,
         deadline,
         pattern \\ ~r/UPDATE .*"users".*WHERE [^;]*"status"[^;]*RETURNING/is
       ) do
    case Repo.query!("SELECT pg_backend_pid() = ANY(pg_blocking_pids($1))", [pid]).rows do
      [[true]] ->
        [[sql]] = Repo.query!("SELECT query FROM pg_stat_activity WHERE pid = $1", [pid]).rows
        assert sql =~ pattern

      [[false]] ->
        assert System.monotonic_time(:millisecond) < deadline
        Process.sleep(10)
        wait_for_blocked_update(pid, deadline, pattern)
    end
  end

  test "a token write failure rolls back disable and preserves the stored token" do
    Sandbox.unboxed_run(Repo, fn ->
      user = account()

      Repo.transaction(fn ->
        Repo.query!("SELECT jti FROM tokens WHERE subject = $1 FOR UPDATE", [
          AshAuthentication.user_to_subject(user)
        ])

        task =
          Task.async(fn ->
            Sandbox.unboxed_run(Repo, fn ->
              Repo.query!("SET lock_timeout = '300ms'")

              try do
                transition(user, :disable)
              after
                Repo.query!("RESET lock_timeout")
              end
            end)
          end)

        assert {:error, error} = Task.await(task)
        assert Exception.message(error) =~ "lock timeout"
      end)

      assert [["active", nil, "user"]] = persisted(user)
    end)
  end

  defp blocked_writer(fun, pattern) do
    parent = self()

    task =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          [[pid]] = Repo.query!("SELECT pg_backend_pid()").rows
          send(parent, {:writer, pid})
          fun.()
        end)
      end)

    assert_receive {:writer, pid}, 3000
    wait_for_blocked_update(pid, System.monotonic_time(:millisecond) + 3000, pattern)
    task
  end

  defp challenge do
    email = Ecto.UUID.generate() <> "@example.invalid"
    params = TestClaim.challenge(email)
    login = Ash.get!(Kura.Accounts.Login, [email: email], authorize?: false)
    subject = AshAuthentication.user_to_subject(login)

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.query!("DELETE FROM tokens WHERE subject = $1", [subject])
        Repo.query!("DELETE FROM logins WHERE id = $1", [Ecto.UUID.dump!(login.id)])
      end)
    end)

    params
  end

  test "competing claims for one store identity bind exactly one verified mailbox" do
    Sandbox.unboxed_run(Repo, fn ->
      id = :rand.uniform(9_223_372_036_854_775_807)
      first = challenge()
      second = challenge()

      {:ok, {user, task}} =
        Repo.transaction(fn ->
          {:ok, session} = TestClaim.claim(id, first)
          {:ok, user} = Session.authenticate(session.access_token)
          cleanup(user)
          {user, blocked_writer(fn -> TestClaim.claim(id, second) end, ~r/pg_advisory_xact_lock/)}
        end)

      assert :error = Task.await(task)

      assert Ash.get!(Kura.Accounts.Login, [email: first["email"]], authorize?: false).user_id ==
               user.id

      assert Ash.get!(Kura.Accounts.Login, [email: second["email"]], authorize?: false).user_id ==
               nil
    end)
  end

  test "two concurrent verifications of one OTP issue just one session" do
    Sandbox.unboxed_run(Repo, fn ->
      params = challenge()

      {:ok, task} =
        Repo.transaction(fn ->
          {:ok, session} = Kura.Accounts.Native.verify(params)
          {:ok, user} = Session.authenticate(session.access_token)
          cleanup(user)
          blocked_writer(fn -> Kura.Accounts.Native.verify(params) end, ~r/FOR UPDATE/i)
        end)

      assert :error = Task.await(task)
    end)
  end

  for action <- [:disable, :credential_reset] do
    test "#{action} wins before issuance and rejects the stale transaction" do
      Sandbox.unboxed_run(Repo, fn ->
        user = account()
        params = challenge()

        {:ok, task} =
          Repo.transaction(fn ->
            {:ok, _} = transition(user, unquote(action))
            blocked_writer(fn -> TestClaim.claim(user.wp_user_id, params) end, ~r/FOR UPDATE/i)
          end)

        assert :error = Task.await(task)
        assert [[_, _, "revocation"]] = persisted(user)
      end)
    end

    test "#{action} waiting on issuance revokes the newly committed session" do
      Sandbox.unboxed_run(Repo, fn ->
        user = account()

        params = challenge()

        {:ok, {token, task}} =
          Repo.transaction(fn ->
            {:ok, %{access_token: token}} = TestClaim.claim(user.wp_user_id, params)

            {token,
             blocked_writer(fn -> transition(user, unquote(action)) end, ~r/UPDATE .*"users"/is)}
          end)

        assert {:ok, _} = Task.await(task)
        assert :error = Session.authenticate(token)
      end)
    end
  end
end
