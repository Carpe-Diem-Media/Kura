defmodule Kura.AccountLifecycleTest do
  use ExUnit.Case, async: false

  alias Ecto.Adapters.SQL.Sandbox
  alias Kura.Accounts.{User, VerifiedEvent}
  alias Kura.Repo

  # The two writers must see the same committed account. Limit teardown to
  # this test's newly generated UUIDs and their framework token subjects.
  defp account do
    id = :rand.uniform(9_223_372_036_854_775_807)
    actor = %VerifiedEvent{source_site: "fixture", wp_user_id: id, action: :register_verified}
    user = Ash.create!(User, %{}, action: :register_verified, actor: actor)
    subject = AshAuthentication.user_to_subject(user)

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.query!("DELETE FROM tokens WHERE subject = $1", [subject])
        Repo.query!("DELETE FROM users WHERE id = $1", [Ecto.UUID.dump!(user.id)])
      end)
    end)

    {:ok, _, _} = AshAuthentication.Jwt.token_for_user(user)
    user
  end

  defp transition(user, action) do
    actor = %VerifiedEvent{
      source_site: user.source_site,
      wp_user_id: user.wp_user_id,
      action: action
    }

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

  defp wait_for_blocked_update(pid, deadline) do
    case Repo.query!("SELECT pg_backend_pid() = ANY(pg_blocking_pids($1))", [pid]).rows do
      [[true]] ->
        [[sql]] = Repo.query!("SELECT query FROM pg_stat_activity WHERE pid = $1", [pid]).rows
        assert sql =~ ~r/UPDATE .*"users".*WHERE [^;]*"status"[^;]*RETURNING/is

      [[false]] ->
        assert System.monotonic_time(:millisecond) < deadline
        Process.sleep(10)
        wait_for_blocked_update(pid, deadline)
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
end
