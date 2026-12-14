defmodule Kura.AccountsTest do
  use Kura.DataCase, async: true
  alias Kura.Accounts.{User, Token, VerifiedEvent}
  alias AshAuthentication.TokenResource.Actions

  defp event(action, id \\ 5_000_000_000),
    do: %VerifiedEvent{source_site: "fixture", wp_user_id: id, action: action}

  defp register(id \\ 5_000_000_000) do
    Ash.create(User, %{email: "reader@example.invalid"},
      action: :register_verified,
      actor: event(:register_verified, id)
    )
  end

  defp transition(user, action),
    do:
      Ash.update(user, %{},
        action: action,
        actor: %Kura.Accounts.SecurityAction{user_id: user.id, action: action}
      )

  test "UUIDv7, signed bigint and database identity independent of email" do
    assert {:ok, %{id: id, status: :active}} = register()

    assert [[7, 5_000_000_000]] =
             Repo.query!("SELECT uuid_extract_version(id), wp_user_id FROM users WHERE id = $1", [
               Ecto.UUID.dump!(id)
             ]).rows

    assert {:ok, _} = register(9_223_372_036_854_775_807)
    assert {:error, %Ash.Error.Invalid{}} = register(0)
    assert {:error, %Ash.Error.Invalid{}} = register(9_223_372_036_854_775_808)
    assert {:error, %Ash.Error.Invalid{}} = register()
  end

  test "untrusted actors cannot read, register or change another account" do
    assert {:error, _} =
             Ash.create(User, %{},
               action: :register_verified,
               actor: Map.from_struct(event(:register_verified))
             )

    assert {:error, _} =
             Ash.create(User, %{},
               action: :register_verified,
               actor: %{event(:register_verified) | source_site: "other"}
             )

    {:ok, user} = register()
    assert {:error, %Ash.Error.Forbidden{}} = Ash.read(User)
    assert {:error, %Ash.Error.Forbidden{}} = Ash.read(Token)

    for actor <- [
          nil,
          user,
          event(:disable),
          event(:reactivate),
          %Kura.Accounts.SecurityAction{action: :disable, user_id: Ecto.UUID.generate()}
        ] do
      assert {:error, _} = Ash.update(user, %{}, action: :disable, actor: actor)
    end

    assert {:error, _} = transition(user, :reactivate)
    assert [["active"]] = Repo.query!("SELECT status FROM users").rows
  end

  test "disable rejects stale writes and permanently revokes only this subject's tokens" do
    assert AshAuthentication.Info.authentication_strategies(User) == []

    assert AshAuthentication.Info.authentication_tokens_require_token_presence_for_authentication?(
             User
           )

    {:ok, user} = register()
    {:ok, other} = register(2)
    subject = AshAuthentication.user_to_subject(user)
    user_id = user.id
    {:ok, token, %{"jti" => jti}} = AshAuthentication.Jwt.token_for_user(user)

    assert {:ok, %{"sub" => ^subject, "jti" => ^jti}, User} =
             AshAuthentication.Jwt.verify(token, User)

    assert {:ok, %{id: ^user_id}} = AshAuthentication.subject_to_user(subject, User)
    {:ok, _, %{"jti" => other_jti}} = AshAuthentication.Jwt.token_for_user(other)
    refute Actions.jti_revoked?(Token, jti)

    assert {:ok, %{status: :disabled, disabled_at: %DateTime{}} = disabled} =
             transition(user, :disable)

    assert {:error, _} = transition(user, :disable)
    assert {:error, _} = AshAuthentication.subject_to_user(subject, User)
    assert Actions.jti_revoked?(Token, jti)
    assert :error = AshAuthentication.Jwt.verify(token, User)
    refute Actions.jti_revoked?(Token, other_jti)
    assert {:ok, %{status: :active, disabled_at: nil}} = transition(disabled, :reactivate)
    assert {:error, _} = transition(disabled, :reactivate)
    assert {:ok, %{id: ^user_id}} = AshAuthentication.subject_to_user(subject, User)
    assert Actions.jti_revoked?(Token, jti)
    assert :error = AshAuthentication.Jwt.verify(token, User)
  end

  test "framework expiry cleanup preserves live tokens" do
    {:ok, user} = register()

    {:ok, _, _} =
      AshAuthentication.Jwt.token_for_user(user, %{"exp" => System.system_time(:second) - 60})

    {:ok, _, _} = AshAuthentication.Jwt.token_for_user(user)
    assert [[2]] = Repo.query!("SELECT count(*) FROM tokens").rows
    assert :ok = Actions.expunge_expired(Token)
    assert [[true]] = Repo.query!("SELECT expires_at > now() FROM tokens").rows
  end

  test "a competing registration waits on the uncommitted WordPress identity" do
    {:ok, _} = register(44)

    # A second sandbox transaction must wait for the first writer. Neither commits.
    result =
      Task.async(fn ->
        :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
        Repo.query!("SET LOCAL lock_timeout = '300ms'")
        register(44)
      end)
      |> Task.await()

    assert {:error, error} = result
    assert Exception.message(error) =~ "lock timeout"
  end
end
