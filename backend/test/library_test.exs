defmodule Kura.LibraryTest do
  use ExUnit.Case
  alias Kura.Repo
  alias Ecto.Adapters.SQL.Sandbox
  alias Kura.Accounts.{User, VerifiedEvent}

  alias Kura.Library.{
    Actor,
    Publication,
    PublicationScope,
    PublicationFile,
    Entitlement,
    EntitlementChange
  }

  defp actor(action, kind \\ :operator),
    do: %Actor{action: action, kind: kind, ref: "fixture", source_site: "fixture"}

  defp user(id) do
    event = %VerifiedEvent{action: :register_verified, source_site: "fixture", wp_user_id: id}
    Ash.create!(User, %{}, action: :register_verified, actor: event)
  end

  defp update(record, action, attrs \\ %{}, kind \\ :operator),
    do: Ash.update(record, attrs, action: action, actor: actor(action, kind))

  defp upload(scope, version) do
    Ash.create!(
      PublicationFile,
      %{
        scope_id: scope.id,
        version: version,
        object_key: "#{scope.id}/#{version}",
        mime_type: "application/pdf",
        size_bytes: 5_000_000_000
      },
      action: :create_upload,
      actor: actor(:create_upload)
    )
  end

  defp verify(file), do: update(file, :verify, %{sha256: String.duplicate("a", 64)}, :system)

  defp replace(scope, file) do
    Kura.Library.replace_file(scope.id, file.id, "correction", actor: actor(:replace_file))
  end

  defp owned(user), do: Kura.Library.owned_scopes!(actor: user)
  defp evidence, do: %{reason: "verified evidence", correlation_ref: "fixture-1"}

  defp purchase(scope, user, item \\ 1) do
    attrs =
      Map.merge(evidence(), %{
        scope_id: scope.id,
        user_id: user.id,
        wp_order_id: 5_000_000_000,
        wp_order_item_id: item
      })

    Ash.create(Entitlement, attrs,
      action: :grant_purchase,
      actor: actor(:grant_purchase, :integration)
    )
  end

  defp audit, do: Ash.read!(EntitlementChange, actor: actor(:read))

  setup tags do
    if tags[:unboxed] do
      Sandbox.unboxed_run(Repo, &catalogue/0)
    else
      Kura.DataCase.setup_sandbox(tags)
      catalogue()
    end
  end

  defp catalogue do
    draft =
      Ash.create!(Publication, %{title: "Fixture"},
        action: :create_draft,
        actor: actor(:create_draft)
      )

    scope =
      Ash.create!(PublicationScope, %{publication_id: draft.id, key: "book", format: :pdf},
        action: :create_scope,
        actor: actor(:create_scope)
      )

    %{draft: draft, scope: scope}
  end

  defp publish(%{scope: scope, draft: draft}) do
    {:ok, file} = verify(upload(scope, 1))
    {:ok, current} = update(file, :release)
    {:ok, published} = update(draft, :publish)
    %{current: current, published: published}
  end

  test "only verified versions can be released, and failed replacement rolls back", ctx do
    assert {:error, _} = update(ctx.draft, :publish)
    assert {:error, _} = purchase(ctx.scope, user(1))
    %{current: current, published: published} = publish(ctx)
    pending = upload(ctx.scope, 2)
    assert {:error, _} = replace(ctx.scope, pending)
    assert Ash.get!(PublicationFile, current.id, actor: actor(:read)).status == :available
    assert {:ok, verified} = verify(pending)
    assert {:ok, %{status: :available}} = replace(ctx.scope, verified)
    retired = Ash.get!(PublicationFile, current.id, actor: actor(:read))
    assert retired.status == :retired and retired.retirement_reason == "correction"
    assert {:error, _} = update(retired, :release)
    assert {:ok, archived} = update(published, :archive)
    assert {:ok, %{status: :published}} = update(archived, :republish)
  end

  test "rejected uploads are terminal and identity is immutable", %{scope: scope} do
    file = upload(scope, 1)
    assert {:error, _} = update(file, :verify, %{sha256: "wrong"}, :system)
    assert {:ok, rejected} = update(file, :reject, %{}, :system)
    assert {:error, _} = verify(rejected)
    assert {:error, _} = verify(file)

    for resource <- [PublicationScope, EntitlementChange] do
      refute Enum.any?(Ash.Resource.Info.actions(resource), &(&1.type in [:update, :destroy]))
    end

    assert {:error, _} =
             update(
               upload(scope, 2),
               :verify,
               %{sha256: String.duplicate("a", 64), version: 9},
               :system
             )
  end

  test "the database rejects a second current version", ctx do
    publish(ctx)
    {:ok, verified} = verify(upload(ctx.scope, 2))
    assert {:error, error} = update(verified, :release)

    assert Exception.message(error) =~ "one_available_file" or
             Exception.message(error) =~ "already been taken"
  end

  @tag :unboxed
  test "two transactions granting one purchase return one grant and write one audit", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      a = user(:rand.uniform(9_223_372_036_854_775_807))
      scope = Ecto.UUID.dump!(ctx.scope.id)

      on_exit(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.query!(
            "DELETE FROM entitlement_changes WHERE entitlement_id IN (SELECT id FROM entitlements WHERE scope_id = $1)",
            [scope]
          )

          Repo.query!("DELETE FROM entitlements WHERE scope_id = $1", [scope])
          Repo.query!("DELETE FROM publication_files WHERE scope_id = $1", [scope])
          Repo.query!("DELETE FROM publication_scopes WHERE id = $1", [scope])
          Repo.query!("DELETE FROM publications WHERE id = $1", [Ecto.UUID.dump!(ctx.draft.id)])
          Repo.query!("DELETE FROM users WHERE id = $1", [Ecto.UUID.dump!(a.id)])
        end)
      end)

      publish(ctx)

      tasks =
        for _ <- 1..2 do
          Task.async(fn -> Sandbox.unboxed_run(Repo, fn -> purchase(ctx.scope, a) end) end)
        end

      assert [{:ok, %{id: id}}, {:ok, %{id: id}}] = Task.await_many(tasks)

      assert [[1]] =
               Repo.query!("SELECT count(*) FROM entitlement_changes WHERE entitlement_id = $1", [
                 Ecto.UUID.dump!(id)
               ]).rows
    end)
  end

  describe "published rights" do
    setup :publish

    test "correction uses the locked owner even when the requested owner matches the stale record",
         %{scope: scope} do
      a = user(1)
      b = user(2)
      {:ok, original} = purchase(scope, a)

      for {from, to, ref} <- [{a, b, "to-b"}, {b, a, "back-to-a"}] do
        assert {:ok, corrected} =
                 Kura.Library.correct_owner(original, to.id, "verified transfer", ref,
                   actor: actor(:correct_owner)
                 )

        assert corrected.user_id == to.id
        assert Ash.get!(Entitlement, original.id, actor: actor(:read)).user_id == to.id
        assert [] = owned(from)
        assert [%{id: id}] = owned(to)
        assert id == scope.id
        assert [change] = Enum.filter(audit(), &(&1.correlation_ref == ref))

        assert {change.kind, change.old_user_id, change.new_user_id} ==
                 {:correct_owner, from.id, to.id}
      end
    end

    test "only an operator can restore a block added since the supplied revocation", %{
      scope: scope
    } do
      {:ok, grant} = purchase(scope, user(1))
      {:ok, stale} = update(grant, :revoke, evidence(), :integration)
      {:ok, active} = update(stale, :restore, evidence(), :integration)
      {:ok, blocked} = update(active, :revoke, evidence())
      assert blocked.operator_block
      assert {:error, _} = update(stale, :restore, evidence(), :integration)
      assert Ash.get!(Entitlement, grant.id, actor: actor(:read)).operator_block
      assert {:ok, restored} = update(stale, :restore, evidence())
      assert restored.status == :active
      refute restored.operator_block
      assert is_nil(restored.revoked_at) and is_nil(restored.revocation_reason)
      assert Ash.get!(Entitlement, grant.id, actor: actor(:read)).status == :active
    end

    test "a rejected audit insert rolls back the entitlement update", %{scope: scope} do
      {:ok, grant} = purchase(scope, user(1))
      # The sandbox rolls this constraint back with the test.
      Repo.query!(
        "ALTER TABLE entitlement_changes ADD CONSTRAINT reject_test_revoke CHECK (kind <> 'revoke') NOT VALID"
      )

      assert {:error, error} = update(grant, :revoke, evidence())
      assert Exception.message(error) =~ "reject_test_revoke"
      assert Ash.get!(Entitlement, grant.id, actor: actor(:read)).status == :active
      assert [%{kind: :grant}] = audit()
    end

    test "manual and free sources are independent and an aborted change rolls back its audit", %{
      scope: scope
    } do
      a = user(1)
      attrs = Map.merge(evidence(), %{scope_id: scope.id, user_id: a.id, source_ref: "gift"})
      manual = Ash.create!(Entitlement, attrs, action: :grant_manual, actor: actor(:grant_manual))
      Ash.create!(Entitlement, attrs, action: :grant_free, actor: actor(:grant_free, :system))
      assert {:error, _} = update(manual, :revoke, evidence(), :integration)

      changeset =
        manual
        |> Ash.Changeset.for_update(:revoke, evidence(), actor: actor(:revoke))
        |> Ash.Changeset.after_action(fn _, _ ->
          assert length(audit()) == 3
          {:error, "abort after audit"}
        end)

      assert {:error, _} = Ash.update(changeset)
      assert length(audit()) == 2
      assert Ash.get!(Entitlement, manual.id, actor: actor(:read)).status == :active
    end

    test "duplicate purchase is a no-op, independent grants survive refund and archive", ctx do
      a = user(1)
      b = user(2)
      assert {:ok, first} = purchase(ctx.scope, a)
      assert first.source_ref == "order:5000000000:item:1"
      assert {:ok, duplicate} = purchase(ctx.scope, a)
      assert first.id == duplicate.id
      assert {:error, _} = purchase(ctx.scope, b)
      assert [entry] = audit()

      forged =
        Map.take(entry, [
          :entitlement_id,
          :new_user_id,
          :new_status,
          :kind,
          :actor_kind,
          :actor_ref,
          :correlation_ref,
          :reason
        ])

      assert {:error, %Ash.Error.Forbidden{}} =
               Ash.create(EntitlementChange, forged,
                 action: :record_change,
                 actor: actor(:record_change)
               )

      assert {:ok, _} = update(ctx.published, :archive)
      assert {:ok, second} = purchase(ctx.scope, a, 2)
      assert [_] = owned(a)
      assert [] = owned(b)
      assert {:ok, revoked} = update(first, :revoke, evidence(), :integration)
      assert [_] = owned(a)
      assert {:ok, _} = update(second, :revoke, evidence(), :integration)
      assert [] = owned(a)
      assert {:ok, %{status: :revoked}} = purchase(ctx.scope, a)
      assert {:ok, _} = update(revoked, :restore, evidence(), :integration)
      assert [_] = owned(a)
      assert length(audit()) == 5
    end

    test "operator block survives replay and audited owner correction", %{scope: scope} do
      a = user(1)
      b = user(2)
      {:ok, grant} = purchase(scope, a)
      assert {:ok, blocked} = update(grant, :revoke, evidence())
      assert blocked.operator_block
      assert {:error, _} = update(grant, :revoke, evidence(), :integration)
      assert {:error, _} = update(blocked, :restore, evidence(), :integration)
      assert {:ok, %{operator_block: true}} = purchase(scope, a)

      assert {:ok, moved} =
               Kura.Library.correct_owner(blocked, b.id, "verified transfer", "fixture-2",
                 actor: actor(:correct_owner)
               )

      assert moved.operator_block
      assert {:ok, _} = update(moved, :restore, evidence())
      assert [] = owned(a)
      assert [_] = owned(b)
      correction = Enum.find(audit(), &(&1.kind == :correct_owner))

      assert {correction.old_user_id, correction.new_user_id, correction.old_status,
              correction.new_status} == {a.id, b.id, :revoked, :revoked}
    end

    test "unknown actors and other customers have no authority, disabled accounts lose access", %{
      scope: scope
    } do
      a = user(1)
      {:ok, grant} = purchase(scope, a)

      for actor <- [nil, %{id: a.id}, user(2)] do
        assert {:error, _} = Ash.update(grant, evidence(), action: :revoke, actor: actor)

        assert {:ok, []} = Ash.read(Entitlement, actor: actor)
        assert {:ok, []} = Ash.read(PublicationFile, actor: actor)
      end

      assert {:ok, []} = Ash.read(PublicationScope, action: :owned, actor: %{id: a.id})
      assert [_] = owned(a)
      event = %VerifiedEvent{source_site: "fixture", wp_user_id: 1, action: :disable}
      Ash.update!(a, %{}, action: :disable, actor: event)
      assert [] = owned(a)
    end
  end
end
