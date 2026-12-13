defmodule Kura.SyncApplyTest do
  use Kura.DataCase
  alias Kura.Accounts.{Session, User, VerifiedEvent}
  alias Kura.Integrations.{IntegrationEvent, MappingRevision, Receipts, Worker}
  alias Kura.Library.{Actor, Entitlement, Publication, PublicationFile, PublicationScope}

  defp actor(action, kind \\ :operator),
    do: %Actor{action: action, kind: kind, ref: "fixture", source_site: "fixture"}

  defp account(id \\ 17),
    do: %{
      "wp_user_id" => id,
      "email" => "reader@example.test",
      "display_name" => "Reader",
      "security_revision" => 1,
      "access" => "active",
      "reactivated_at_revision" => 0
    }

  defp event(type, subject, snapshot) do
    key = if type == "order.changed", do: "wp_order_id", else: "wp_user_id"

    message = %{
      "event_id" => Ecto.UUID.generate(),
      "source_site" => "fixture",
      "type" => type,
      key => subject
    }

    Req.Test.stub(Kura.Integrations.Snapshot, fn conn ->
      Req.Test.json(conn, Map.merge(message |> Map.delete("event_id"), snapshot))
    end)

    {:ok, event} = Receipts.receive_event(Jason.encode!(message))
    :ok = Worker.perform(%Oban.Job{id: event.job_id, args: %{"event_id" => event.id}, attempt: 1})
    Ash.get!(IntegrationEvent, event.id, authorize?: false)
  end

  defp registered(id \\ 17) do
    actor = %VerifiedEvent{source_site: "fixture", wp_user_id: id, action: :register_verified}
    Ash.create!(User, %{last_security_revision: 1}, action: :register_verified, actor: actor)
  end

  defp order(scope) do
    %{
      "complete" => true,
      "wp_user_id" => 17,
      "account" => account(),
      "status" => "completed",
      "paid" => true,
      "settled" => true,
      "refunded" => false,
      "line_count" => 1,
      "lines" => [
        %{
          "id" => 30,
          "product" => 20,
          "variation" => 0,
          "quantity" => 1,
          "state" => "reader",
          "revision" => 1,
          "scope_ids" => [scope]
        }
      ]
    }
  end

  defp scope do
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

    file =
      Ash.create!(
        PublicationFile,
        %{
          scope_id: scope.id,
          version: 1,
          object_key: "fixture/book",
          mime_type: "application/pdf",
          size_bytes: 1
        },
        action: :create_upload,
        actor: actor(:create_upload)
      )

    file =
      Ash.update!(file, %{sha256: String.duplicate("a", 64)}, action: :verify, authorize?: false)

    Ash.update!(file, %{}, action: :release, actor: actor(:release))
    Ash.update!(draft, %{}, action: :publish, actor: actor(:publish))

    Ash.create!(
      MappingRevision,
      %{
        source_site: "fixture",
        wp_product_id: 20,
        wp_variation_id: 0,
        revision: 1,
        scope_ids: [scope.id],
        operator: "fixture",
        reason: "fixture"
      },
      action: :record,
      authorize?: false
    )

    scope.id
  end

  test "only the recorded scope is granted and replay does not duplicate it" do
    id = scope()
    assert event("order.changed", 42, order(id)).status == :applied
    assert event("order.changed", 42, order(id)).status == :applied
    assert [%{scope_id: ^id, status: :active}] = Ash.read!(Entitlement, authorize?: false)
    rebuilt = put_in(order(id), ["lines", Access.at(0), "id"], 31)
    assert event("order.changed", 42, rebuilt).status == :rejected
    assert length(Ash.read!(Entitlement, authorize?: false)) == 1
  end

  test "unpaid order does not register a user" do
    id = scope()
    assert event("order.changed", 42, Map.put(order(id), "paid", false)).status == :rejected
    assert Ash.read!(User, authorize?: false) == []
  end

  test "account disable and explicit reactivation require newer security revisions" do
    scope = scope()
    assert event("order.changed", 42, order(scope)).status == :applied
    [user] = Ash.read!(User, authorize?: false)
    actor = %VerifiedEvent{source_site: "fixture", wp_user_id: 17, action: :register_verified}
    started = System.system_time(:microsecond)
    {:ok, old} = Session.issue(actor, started)
    disabled = Map.merge(account(), %{"security_revision" => 2, "access" => "disabled"})

    assert event("account.changed", 17, %{"complete" => true, "account" => disabled}).status ==
             :applied

    assert Ash.get!(User, user.id, authorize?: false).status == :disabled
    assert :error = Session.authenticate(old)
    assert [%{status: :active}] = Ash.read!(Entitlement, authorize?: false)
    assert event("order.changed", 43, order(scope)).status == :rejected

    assert event("account.changed", 17, %{
             "complete" => true,
             "account" => Map.put(account(), "security_revision", 3)
           }).status == :rejected

    stale = Map.merge(account(), %{"security_revision" => 2, "reactivated_at_revision" => 2})

    assert event("account.changed", 17, %{"complete" => true, "account" => stale}).status ==
             :rejected

    active = Map.merge(account(), %{"security_revision" => 3, "reactivated_at_revision" => 3})

    assert event("account.changed", 17, %{"complete" => true, "account" => active}).status ==
             :applied

    assert Ash.get!(User, user.id, authorize?: false).status == :active
    actor = %VerifiedEvent{source_site: "fixture", wp_user_id: 17, action: :register_verified}
    assert :error = Session.authenticate(old)
    assert {:error, :denied} = Session.issue(actor, started)
    assert {:ok, token} = Session.issue(actor, System.system_time(:microsecond))
    assert {:ok, _} = Session.authenticate(token)
  end

  test "a missed security change revokes existing sessions without issuing a new one" do
    registered()
    actor = %VerifiedEvent{source_site: "fixture", wp_user_id: 17, action: :register_verified}
    {:ok, token} = Session.issue(actor, System.system_time(:microsecond))
    assert {:ok, _} = Session.authenticate(token)
    newer = Map.put(account(), "security_revision", 3)

    assert event("account.changed", 17, %{"complete" => true, "account" => newer}).status ==
             :applied

    assert :error = Session.authenticate(token)
  end

  test "historical mapping mismatches and owner reassignment are rejected" do
    id = scope()
    mismatch = put_in(order(id), ["lines", Access.at(0), "revision"], 2)
    assert event("order.changed", 42, mismatch).status == :rejected
    assert event("order.changed", 42, order(id)).status == :applied
    reassigned = order(id) |> Map.put("wp_user_id", 18) |> Map.put("account", account(18))
    assert event("order.changed", 42, reassigned).status == :rejected
    assert [%{user_id: owner}] = Ash.read!(Entitlement, authorize?: false)
    assert Ash.get!(User, owner, authorize?: false).wp_user_id == 17
  end

  test "a signed-in owner at revision zero can receive an eligible purchase" do
    id = scope()
    actor = %VerifiedEvent{source_site: "fixture", wp_user_id: 17, action: :register_verified}
    user = Ash.create!(User, %{}, action: :register_verified, actor: actor)
    {:ok, old_token} = Session.issue(actor, System.system_time(:microsecond))
    assert event("order.changed", 42, order(id)).status == :applied
    assert Ash.get!(User, user.id, authorize?: false).last_security_revision == 1
    assert :error = Session.authenticate(old_token)
    assert [%{user_id: user_id}] = Ash.read!(Entitlement, authorize?: false)
    assert user_id == user.id
  end

  test "refunds, cancelled orders and guests cannot create users" do
    id = scope()

    for invalid <- [
          Map.put(order(id), "refunded", true),
          Map.put(order(id), "settled", false),
          Map.put(order(id), "status", "failed"),
          Map.put(order(id), "line_count", 2),
          Map.put(order(id), "source_site", "wrong"),
          put_in(order(id), ["lines", Access.at(0), "scope_ids"], [Ecto.UUID.generate()]),
          Map.merge(order(id), %{
            "line_count" => 2,
            "lines" => order(id)["lines"] ++ order(id)["lines"]
          }),
          Map.put(order(id), "status", "cancelled"),
          Map.put(order(id), "wp_user_id", 0)
        ] do
      assert event("order.changed", 42, invalid).status == :rejected
    end

    assert Ash.read!(User, authorize?: false) == []
  end

  test "ordinary synchronization never restores revoked grants or removes operator blocks" do
    id = scope()

    for {order_id, kind} <- [{42, :operator}, {43, :integration}] do
      assert event("order.changed", order_id, order(id)).status == :applied
      grant = Enum.find(Ash.read!(Entitlement, authorize?: false), &(&1.wp_order_id == order_id))

      Ash.update!(grant, %{reason: "verified revocation", correlation_ref: "fixture"},
        action: :revoke,
        actor: actor(:revoke, kind)
      )

      assert event("order.changed", order_id, order(id)).status == :applied
      revoked = Ash.get!(Entitlement, grant.id, authorize?: false)
      assert revoked.status == :revoked
      assert revoked.operator_block == (kind == :operator)
    end
  end

  test "account profile updates require current verified security evidence" do
    user = registered()
    profile = Map.merge(account(), %{"display_name" => "Updated", "security_revision" => 2})

    assert event("account.changed", 17, %{"complete" => true, "account" => profile}).status ==
             :applied

    assert %{display_name: "Updated", email: email, last_security_revision: 2} =
             Ash.get!(User, user.id, authorize?: false)

    assert to_string(email) == "reader@example.test"

    assert event("account.changed", 17, %{"complete" => true, "account" => account()}).status ==
             :rejected

    assert Ash.get!(User, user.id, authorize?: false).display_name == "Updated"
  end

  test "a failed second grant rolls back the owner, first grant, audit and order metadata" do
    first = scope()
    scopes = [first, Ecto.UUID.generate()]

    Ash.create!(
      MappingRevision,
      %{
        source_site: "fixture",
        wp_product_id: 20,
        wp_variation_id: 0,
        revision: 2,
        scope_ids: scopes,
        operator: "fixture",
        reason: "unavailable second scope"
      },
      action: :record,
      authorize?: false
    )

    data =
      order(first)
      |> put_in(["lines", Access.at(0), "revision"], 2)
      |> put_in(["lines", Access.at(0), "scope_ids"], scopes)

    raw =
      Jason.encode!(%{
        event_id: Ecto.UUID.generate(),
        type: "order.changed",
        source_site: "fixture",
        wp_order_id: 42
      })

    {:ok, receipt} = Receipts.receive_event(raw)

    Req.Test.stub(Kura.Integrations.Snapshot, fn conn ->
      Req.Test.json(conn, Map.merge(Receipts.message(receipt), data))
    end)

    assert {:error, :apply_failed} =
             Worker.perform(%Oban.Job{
               id: receipt.job_id,
               args: %{"event_id" => receipt.id},
               attempt: 1
             })

    assert Ash.get!(IntegrationEvent, receipt.id, authorize?: false).status == :retryable

    for resource <- [
          User,
          Entitlement,
          Kura.Library.EntitlementChange,
          Kura.Integrations.OrderSync
        ] do
      assert [] == Ash.read!(resource, authorize?: false)
    end
  end

  test "early account changes converge at first verified sign-in without reopening receipts" do
    early = event("account.changed", 17, %{"complete" => true, "account" => account()})
    unrelated = event("account.changed", 18, %{"complete" => true, "account" => account(18)})
    assert early.status == :rejected and early.last_error_code == "unknown_reader"
    assert Ash.read!(User, authorize?: false) == []
    actor = %VerifiedEvent{source_site: "fixture", wp_user_id: 17, action: :register_verified}
    Req.Test.stub(Kura.Integrations.Snapshot, &Plug.Conn.send_resp(&1, 503, ""))
    assert {:error, :denied} = Session.issue(actor, System.system_time(:microsecond))
    assert Ash.read!(User, authorize?: false) == []

    disabled = Map.merge(account(), %{"security_revision" => 3, "access" => "disabled"})
    stub_account(early, disabled)
    assert {:error, :denied} = Session.issue(actor, System.system_time(:microsecond))
    assert Ash.read!(User, authorize?: false) == []

    current =
      Map.merge(account(), %{
        "security_revision" => 4,
        "reactivated_at_revision" => 4,
        "display_name" => "Current"
      })

    stub_account(early, current)
    assert {:ok, token} = Session.issue(actor, System.system_time(:microsecond))

    assert {:ok, %{last_security_revision: 4, display_name: "Current", wp_user_id: 17}} =
             Session.authenticate(token)

    assert [_] = Ash.read!(User, authorize?: false)

    assert event("account.changed", 17, %{"complete" => true, "account" => current}).status ==
             :applied

    assert {:ok, %{last_security_revision: 4}} = Session.authenticate(token)

    for receipt <- [early, unrelated] do
      assert Ash.get!(IntegrationEvent, receipt.id, authorize?: false).status == :rejected
    end
  end

  defp stub_account(receipt, account) do
    Req.Test.stub(Kura.Integrations.Snapshot, fn conn ->
      Req.Test.json(
        conn,
        Map.merge(Receipts.message(receipt), %{complete: true, account: account})
      )
    end)
  end

  test "purchase enrollment checks the early account change even when the order read is older" do
    id = scope()
    early = event("account.changed", 17, %{"complete" => true, "account" => account()})
    assert early.status == :rejected
    latest = Map.merge(account(), %{"security_revision" => 5, "email" => "latest@example.test"})

    raw =
      Jason.encode!(%{
        event_id: Ecto.UUID.generate(),
        type: "order.changed",
        source_site: "fixture",
        wp_order_id: 42
      })

    {:ok, receipt} = Receipts.receive_event(raw)

    Req.Test.stub(Kura.Integrations.Snapshot, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      message = Jason.decode!(body)

      data =
        case message["type"] do
          "order.changed" -> order(id)
          "account.changed" -> %{"account" => latest, "complete" => true}
        end

      Req.Test.json(conn, Map.merge(message, data))
    end)

    assert :ok =
             Worker.perform(%Oban.Job{
               id: receipt.job_id,
               args: %{"event_id" => receipt.id},
               attempt: 1
             })

    assert [%{last_security_revision: 5, email: email}] = Ash.read!(User, authorize?: false)
    assert to_string(email) == "latest@example.test"
    assert [_] = Ash.read!(Entitlement, authorize?: false)
    assert [] == Ash.read!(Kura.Accounts.Token, authorize?: false)
  end
end
