defmodule Kura.SyncApplyTest do
  use Kura.DataCase
  alias Kura.Accounts.{Native, Session, User, VerifiedEvent}
  alias Kura.TestClaim
  alias Kura.Integrations.{Corrections, IntegrationEvent, MappingRevision, Receipts, Worker}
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
      "refunded" => false,
      "refunds" => %{
        "complete" => true,
        "currency" => "USD",
        "order_total" => "20.00",
        "count" => 0,
        "items" => []
      },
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

  defp scope(product \\ 20) do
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
          object_key: "fixture/book/#{product}",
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
        wp_product_id: product,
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

  defp refund(data, quantity \\ -1) do
    data
    |> Map.put("refunded", true)
    |> Map.put("refunds", %{
      "complete" => true,
      "currency" => "USD",
      "order_total" => "20.00",
      "count" => 1,
      "items" => [
        %{
          "id" => 1,
          "parent_id" => 42,
          "amount" => "20.00",
          "currency" => "USD",
          "refunded_payment" => true,
          "line_count" => 1,
          "lines" => [
            %{
              "id" => 100,
              "type" => "line_item",
              "order_item_id" => 30,
              "quantity" => quantity,
              "total" => "-20.00",
              "tax" => "0"
            }
          ]
        }
      ]
    })
  end

  defp stub_order(data) do
    Req.Test.stub(Kura.Integrations.Snapshot, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      Req.Test.json(conn, Map.merge(Jason.decode!(body), data))
    end)
  end

  @tag :store_upgrade
  test "populated upgrade distinguishes a store disable from an ambiguous restriction" do
    # Only the old columns exist when hosted TEST reaches this point.
    [owner, active, ambiguous] =
      for wp_id <- [17, 18, 19] do
        [[id]] =
          Repo.query!(
            """
            INSERT INTO users (source_site, wp_user_id, last_security_revision)
            VALUES ('fixture', $1, 2) RETURNING id
            """,
            [wp_id]
          ).rows

        Ecto.UUID.load!(id)
      end

    scope = scope()
    attrs = %{user_id: owner, scope_id: scope, reason: "verified", correlation_ref: "original"}

    [purchase, returned] =
      for {order_id, item_id} <- [{42, 30}, {40, 28}] do
        Ash.create!(
          Entitlement,
          Map.merge(attrs, %{wp_order_id: order_id, wp_order_item_id: item_id}),
          action: :grant_purchase,
          actor: actor(:grant_purchase, :integration)
        )
      end

    Ash.update!(returned, %{reason: "verified refund", correlation_ref: "prior refund"},
      action: :revoke,
      actor: actor(:revoke, :integration)
    )

    manual =
      Ash.create!(Entitlement, Map.put(attrs, :source_ref, "gift"),
        action: :grant_manual,
        actor: actor(:grant_manual)
      )

    audit = Repo.query!("SELECT * FROM entitlement_changes ORDER BY id").rows
    assert length(audit) == 4

    reader = %User{id: owner, source_site: "fixture", wp_user_id: 17}

    {:ok, old, %{"jti" => jti}} =
      AshAuthentication.Jwt.token_for_user(
        reader,
        %{"kura_issuer" => "fixture", "kura_audience" => "reader-api"},
        purpose: :reader
      )

    :ok = Kura.Accounts.Token.revoke_all(reader)

    Repo.query!(
      """
      UPDATE users SET status = 'disabled', disabled_at = '2025-05-02 12:00:00.001',
        security_changed_at = '2025-05-02 12:00:00'
      WHERE id IN ($1, $2)
      """,
      [Ecto.UUID.dump!(owner), Ecto.UUID.dump!(ambiguous)]
    )

    Repo.query!("""
    INSERT INTO integration_events (source_site, external_event_id, event_type, wp_user_id,
      payload_hash, status, attempt_count, processed_at)
    VALUES ('fixture', gen_random_uuid(), 'account.changed', 17, repeat('a',64), 'applied', 1, '2025-05-02 12:00:01'),
           ('other', gen_random_uuid(), 'account.changed', 19, repeat('b',64), 'applied', 1, '2025-05-02 12:00:01')
    """)

    # The sandbox owns one connection. Ecto's usual separate lock connection
    # cannot be checked out here. Only this test runs during the upgrade.
    log =
      ExUnit.CaptureLog.capture_log(fn ->
        versions =
          Ecto.Migrator.run(Repo, :up, to: 20_261_214_124_342, migration_lock: false, log: false)

        assert 20_261_214_124_342 in versions
      end)

    assert log =~ "retained 1 disabled store reader"

    assert %{status: :active, store_disabled: false, wp_user_id: 18} =
             Ash.get!(User, active, authorize?: false)

    assert %{
             status: :disabled,
             disabled_at: ~U[2025-05-02 12:00:00.001000Z],
             legacy_store_disabled_at: nil
           } =
             Ash.get!(User, ambiguous, authorize?: false)

    assert %{
             status: :active,
             disabled_at: nil,
             store_disabled: true,
             last_security_revision: 2,
             security_changed_at: ~U[2025-05-02 12:00:00.000000Z],
             legacy_store_disabled_at: ~U[2025-05-02 12:00:00.001000Z],
             source_site: "fixture",
             wp_user_id: 17
           } = Ash.get!(User, owner, authorize?: false)

    assert audit == Repo.query!("SELECT * FROM entitlement_changes ORDER BY id").rows

    assert {:ok, %{account_id: ^active}} =
             TestClaim.claim(18, TestClaim.challenge("active@example.invalid"), 2)

    assert :error = TestClaim.claim(19, TestClaim.challenge("ambiguous@example.invalid"))
    assert :error = Session.authenticate(old)
    assert :error = TestClaim.claim(17)

    disabled = Map.merge(account(), %{"security_revision" => 2, "access" => "disabled"})

    assert event("account.changed", 17, %{"complete" => true, "account" => disabled}).status ==
             :applied

    reactivated =
      Map.merge(account(), %{"security_revision" => 3, "reactivated_at_revision" => 3})

    assert %{status: :rejected, last_error_code: "reactivation_not_verified"} =
             event("order.changed", 43, Map.put(order(scope), "account", reactivated))

    assert Repo.query!("SELECT count(*) FROM entitlements WHERE wp_order_id = 43").rows == [[0]]

    assert event("account.changed", 17, %{"complete" => true, "account" => reactivated}).status ==
             :applied

    assert {:ok, %{account_id: ^owner, access_token: token}} =
             TestClaim.claim(17, TestClaim.challenge("owner@example.invalid"), 3)

    assert {:ok, %{id: ^owner, last_security_revision: 3} = user} = Session.authenticate(token)
    assert :error = Session.authenticate(old)
    assert [["revocation"]] = Repo.query!("SELECT purpose FROM tokens WHERE jti = $1", [jti]).rows

    assert %{user_id: ^owner, status: :revoked, source_ref: "order:40:item:28"} =
             Ash.get!(Entitlement, returned.id, authorize?: false)

    assert %{user_id: ^owner, status: :active, source_ref: "order:42:item:30"} =
             Ash.get!(Entitlement, purchase.id, authorize?: false)

    assert event("order.changed", 42, refund(Map.put(order(scope), "account", reactivated))).status ==
             :applied

    assert %{user_id: ^owner, status: :revoked} =
             Ash.get!(Entitlement, purchase.id, authorize?: false)

    assert %{user_id: ^owner, status: :active} =
             Ash.get!(Entitlement, manual.id, authorize?: false)

    assert {:ok, %{publications: [_]}} = Kura.Library.Reader.snapshot(user)
  end

  test "native reauthentication reads a claimed purchase without WordPress and refund keeps the original owner" do
    scope = scope()
    assert event("order.changed", 42, order(scope)).status == :applied
    [%{user_id: owner, id: grant_id}] = Ash.read!(Entitlement, authorize?: false)
    {:ok, stranger} = Native.verify(TestClaim.challenge(account()["email"]))
    refute stranger.account_id == owner
    {:ok, %{account_id: ^owner}} = TestClaim.claim(17)

    Req.Test.stub(Kura.Accounts.Wordpress, fn _ -> flunk("unexpected store request") end)
    Req.Test.stub(Kura.Integrations.Snapshot, fn _ -> flunk("unexpected snapshot request") end)
    {:ok, session} = Native.verify(TestClaim.challenge("owner@example.invalid"))
    assert {:ok, %{id: ^owner} = user} = Session.authenticate(session.access_token)

    assert {:ok, %{publications: [%{scopes: [%{id: ^scope}]}]}} =
             Kura.Library.Reader.snapshot(user)

    {:ok, other} = Session.authenticate(stranger.access_token)
    assert {:ok, %{publications: []}} = Kura.Library.Reader.snapshot(other)
    [file] = Ash.read!(PublicationFile, authorize?: false)
    assert {:error, :denied} = Kura.Library.Reader.download(other, file.id)
    assert event("order.changed", 42, refund(order(scope))).status == :applied

    assert %{status: :revoked, user_id: ^owner, wp_order_item_id: 30} =
             Ash.get!(Entitlement, grant_id, authorize?: false)

    assert {:ok, %{publications: []}} = Kura.Library.Reader.snapshot(user)

    assert [:grant, :revoke] ==
             Enum.sort(
               Enum.map(Ash.read!(Kura.Library.EntitlementChange, authorize?: false), & &1.kind)
             )
  end

  test "verified line refund revokes only its purchase and explicit restore is audited" do
    id = scope()
    assert event("order.changed", 42, order(id)).status == :applied
    assert event("order.changed", 43, order(id)).status == :applied
    [first] = Enum.filter(Ash.read!(Entitlement, authorize?: false), &(&1.wp_order_id == 42))
    [user] = Ash.read!(User, authorize?: false)
    [file] = Ash.read!(PublicationFile, authorize?: false)
    assert {:ok, _} = Kura.Library.Reader.download(user, file.id)

    assert event("order.changed", 42, refund(order(id))).status == :applied
    assert %{status: :revoked} = Ash.get!(Entitlement, first.id, authorize?: false)
    assert {:ok, %{publications: [_]}} = Kura.Library.Reader.snapshot(user)
    assert {:ok, _} = Kura.Library.Reader.download(user, file.id)

    audit_before = Ash.read!(Kura.Library.EntitlementChange, authorize?: false)
    assert event("order.changed", 42, refund(order(id))).status == :applied

    assert length(Ash.read!(Kura.Library.EntitlementChange, authorize?: false)) ==
             length(audit_before)

    assert %{status: :rejected, last_error_code: "refund_review"} =
             event("order.changed", 42, order(id))

    assert length(Ash.read!(Kura.Library.EntitlementChange, authorize?: false)) ==
             length(audit_before)

    assert Ash.get!(Entitlement, first.id, authorize?: false).status == :revoked

    stub_order(order(id))
    correlation = Ecto.UUID.generate()

    assert :ok =
             Corrections.run(
               "fixture",
               42,
               :restore,
               "operator",
               "verified correction",
               correlation,
               30
             )

    assert Ash.get!(Entitlement, first.id, authorize?: false).status == :active

    assert Enum.any?(Ash.read!(Kura.Library.EntitlementChange, authorize?: false), fn change ->
             change.entitlement_id == first.id and change.kind == :restore and
               change.actor_kind == :operator and change.correlation_ref == correlation
           end)
  end

  test "a line refund leaves other reader and physical lines unchanged" do
    id = scope()
    reader = order(id)["lines"] |> hd() |> Map.put("id", 31)

    physical = %{
      "id" => 32,
      "product" => 21,
      "variation" => 0,
      "quantity" => 1,
      "state" => "non_reader",
      "revision" => nil,
      "scope_ids" => []
    }

    mixed =
      order(id) |> Map.put("line_count", 3) |> Map.update!("lines", &(&1 ++ [reader, physical]))

    mixed = put_in(mixed, ["refunds", "order_total"], "50.00")
    assert event("order.changed", 42, mixed).status == :applied
    returned = refund(mixed) |> put_in(["refunds", "order_total"], "50.00")
    assert event("order.changed", 42, returned).status == :applied
    grants = Ash.read!(Entitlement, authorize?: false)
    assert Enum.find(grants, &(&1.wp_order_item_id == 30)).status == :revoked
    assert Enum.find(grants, &(&1.wp_order_item_id == 31)).status == :active
    assert length(grants) == 2
    [user] = Ash.read!(User, authorize?: false)
    [file] = Ash.read!(PublicationFile, authorize?: false)
    assert {:ok, _} = Kura.Library.Reader.download(user, file.id)
  end

  test "cumulative complete quantity refunds revoke only after the full quantity is returned" do
    id = scope()
    purchased = put_in(order(id), ["lines", Access.at(0), "quantity"], 2)
    assert event("order.changed", 42, purchased).status == :applied

    partial =
      refund(purchased)
      |> put_in(["refunds", "items", Access.at(0), "amount"], "10.00")
      |> put_in(["refunds", "items", Access.at(0), "lines", Access.at(0), "total"], "-10.00")

    assert %{status: :rejected, last_error_code: "refund_review"} =
             event("order.changed", 42, partial)

    assert [%{status: :active}] = Ash.read!(Entitlement, authorize?: false)

    second =
      partial["refunds"]["items"]
      |> hd()
      |> Map.put("id", 2)
      |> put_in(["lines", Access.at(0), "id"], 101)

    complete =
      partial
      |> put_in(["refunds", "count"], 2)
      |> put_in(["refunds", "items"], partial["refunds"]["items"] ++ [second])

    assert event("order.changed", 42, complete).status == :applied
    assert [%{status: :revoked}] = Ash.read!(Entitlement, authorize?: false)
  end

  defp pair(id) do
    [first] = order(id)["lines"]

    order(id)
    |> Map.put("line_count", 2)
    |> Map.put("lines", [first, Map.put(first, "id", 31)])
    |> put_in(["refunds", "order_total"], "40.00")
  end

  defp adjusted(data, amount) do
    base = refund(data)
    [entry] = hd(base["refunds"]["items"])["lines"]

    adjustment = %{
      entry
      | "id" => 101,
        "order_item_id" => 31,
        "quantity" => 0,
        "total" => "-#{amount}"
    }

    base
    |> put_in(["refunds", "order_total"], "40.00")
    |> put_in(["refunds", "items", Access.at(0), "amount"], Integer.to_string(20 + amount))
    |> put_in(["refunds", "items", Access.at(0), "line_count"], 2)
    |> put_in(["refunds", "items", Access.at(0), "lines"], [entry, adjustment])
  end

  test "monetary adjustments preserve uncertain rights alongside a full line reversal" do
    id = scope()
    data = pair(id)
    event("order.changed", 42, data)
    event("order.changed", 43, order(id))

    assert %{status: :rejected, last_error_code: "refund_review"} =
             event("order.changed", 42, adjusted(data, 5))

    assert %{{42, 30} => :revoked, {42, 31} => :active, {43, 30} => :active} ==
             Map.new(
               Ash.read!(Entitlement, authorize?: false),
               &{{&1.wp_order_id, &1.wp_order_item_id}, &1.status}
             )
  end

  test "full order evidence can include a monetary-only entry, but not an empty adjustment" do
    data = pair(scope())
    event("order.changed", 42, data)
    assert event("order.changed", 42, adjusted(data, 0)).status == :rejected
    assert Enum.all?(Ash.read!(Entitlement, authorize?: false), &(&1.status == :active))
    full = adjusted(data, 20) |> Map.put("status", "refunded") |> Map.put("paid", false)
    assert event("order.changed", 42, full).status == :applied
    assert [%{status: :revoked}, %{status: :revoked}] = Ash.read!(Entitlement, authorize?: false)
  end

  defp restore(item, correlation) do
    Corrections.run(
      "fixture",
      42,
      :restore,
      "wp:9",
      "verified reversal correction",
      correlation,
      item
    )
  end

  for mixed <- [false, true] do
    test "release a withheld purchase through an audited receipt, existing grant #{mixed}" do
      id = scope()
      data = if unquote(mixed), do: pair(id), else: order(id)
      returned = put_in(refund(data), ["refunds", "order_total"], data["refunds"]["order_total"])
      assert event("order.changed", 42, returned).status == :applied
      original = Ash.read!(Entitlement, authorize?: false)
      assert length(original) == if(unquote(mixed), do: 1, else: 0)
      assert {:error, _} = restore(30, Ecto.UUID.generate())
      terminal = event("order.changed", 42, data)
      assert terminal.status == :rejected
      stub_order(data)
      assert {:error, _} = restore(31, Ecto.UUID.generate())
      correlation = Ecto.UUID.generate()
      assert {:ok, receipt} = restore(30, correlation)
      assert receipt.approved_by == "wp:9" and receipt.external_event_id == correlation
      assert receipt.operator_reason == "Release withheld item 30: verified reversal correction"
      assert {:error, _} = restore(30, correlation)

      assert :ok =
               Worker.perform(%Oban.Job{
                 id: receipt.job_id,
                 args: %{"event_id" => receipt.id},
                 attempt: 1
               })

      assert Ash.get!(IntegrationEvent, receipt.id, authorize?: false).status == :applied
      assert Ash.get!(IntegrationEvent, terminal.id, authorize?: false).status == :rejected
      assert event("order.changed", 42, data).status == :applied
      grants = Ash.read!(Entitlement, authorize?: false)
      assert length(grants) == length(original) + 1

      assert Enum.all?(original, fn old ->
               Enum.any?(grants, &(&1.id == old.id and &1.status == :active))
             end)

      assert Enum.any?(grants, &(&1.source_ref == "order:42:item:30" and &1.status == :active))
      changes = Ash.read!(Kura.Library.EntitlementChange, authorize?: false)
      assert length(changes) == length(grants)
      assert Enum.any?(changes, &(&1.kind == :grant and &1.correlation_ref == receipt.id))
    end
  end

  test "a refund confirmed again before recovery runs reinstates the hold without granting" do
    data = order(scope())
    assert event("order.changed", 42, refund(data)).status == :applied
    stub_order(data)
    assert {:ok, receipt} = restore(30, Ecto.UUID.generate())
    stub_order(refund(data))

    assert :ok =
             Worker.perform(%Oban.Job{
               id: receipt.job_id,
               args: %{"event_id" => receipt.id},
               attempt: 1
             })

    assert [%{withheld_items: [30]}] = Ash.read!(Kura.Integrations.OrderSync, authorize?: false)
    assert Ash.read!(Entitlement, authorize?: false) == []
    stub_order(data)
    assert {:error, _} = restore(30, receipt.external_event_id)
  end

  test "release one of two withheld lines while the other stays under review" do
    data = pair(scope())
    full = adjusted(data, 20) |> Map.put("status", "refunded")
    assert event("order.changed", 42, full).status == :applied
    stub_order(data)
    assert {:ok, receipt} = restore(30, Ecto.UUID.generate())

    assert :ok =
             Worker.perform(%Oban.Job{
               id: receipt.job_id,
               args: %{"event_id" => receipt.id},
               attempt: 1
             })

    assert [%{wp_order_item_id: 30, status: :active}] = Ash.read!(Entitlement, authorize?: false)
    assert [%{withheld_items: [31]}] = Ash.read!(Kura.Integrations.OrderSync, authorize?: false)

    assert %{status: :rejected, last_error_code: "refund_review"} =
             Ash.get!(IntegrationEvent, receipt.id, authorize?: false)
  end

  test "targeted restoration preserves a separate operator block" do
    data = pair(scope())
    event("order.changed", 42, data)
    [a, b] = Enum.sort_by(Ash.read!(Entitlement, authorize?: false), & &1.wp_order_item_id)

    for grant <- [a, b] do
      Ash.update!(grant, %{reason: "block", correlation_ref: Ecto.UUID.generate()},
        action: :revoke,
        actor: actor(:revoke)
      )
    end

    stub_order(data)
    assert {:error, _} = restore(nil, Ecto.UUID.generate())
    assert :ok = restore(30, Ecto.UUID.generate())
    assert Ash.get!(Entitlement, a.id, authorize?: false).status == :active

    assert %{status: :revoked, operator_block: true} =
             Ash.get!(Entitlement, b.id, authorize?: false)
  end

  test "a refund before delivery never grants the refunded line" do
    id = scope()
    assert event("order.changed", 42, refund(order(id))).status == :applied
    assert Ash.read!(Entitlement, authorize?: false) == []
    assert event("order.changed", 42, order(id)).status == :rejected
    assert Ash.read!(Entitlement, authorize?: false) == []
  end

  test "verified full order refund revokes all grants even without refund line items" do
    id = scope()
    assert event("order.changed", 42, order(id)).status == :applied

    full =
      refund(order(id))
      |> Map.put("status", "refunded")
      |> Map.put("paid", false)

    full =
      full
      |> put_in(["refunds", "items", Access.at(0), "lines"], [])
      |> put_in(["refunds", "items", Access.at(0), "line_count"], 0)

    assert event("order.changed", 42, full).status == :applied
    assert [%{status: :revoked}] = Ash.read!(Entitlement, authorize?: false)
    [user] = Ash.read!(User, authorize?: false)
    [file] = Ash.read!(PublicationFile, authorize?: false)
    assert {:ok, %{publications: []}} = Kura.Library.Reader.snapshot(user)
    assert {:error, :denied} = Kura.Library.Reader.download(user, file.id)
  end

  test "repair rediscovers a missed refund and leaves an unavailable order intact" do
    id = scope()
    for order <- [42, 43], do: assert(event("order.changed", order, order(id)).status == :applied)

    Repo.query!(
      "UPDATE order_syncs SET last_synced_at = now() - interval '2 days' WHERE source_site = 'fixture' AND wp_order_id IN (42,43)"
    )

    assert :ok = Worker.repair()

    pending =
      Enum.filter(Ash.read!(IntegrationEvent, authorize?: false), &(&1.status == :received))

    assert length(pending) == 2

    for receipt <- pending do
      stub_order(
        if receipt.wp_order_id == 42, do: refund(order(id)), else: %{"complete" => false}
      )

      result =
        Worker.perform(%Oban.Job{
          id: receipt.job_id,
          args: %{"event_id" => receipt.id},
          attempt: 1
        })

      if receipt.wp_order_id == 42,
        do: assert(result == :ok),
        else: assert(result == {:error, :snapshot_unavailable})
    end

    assert %{42 => :revoked, 43 => :active} ==
             Map.new(Ash.read!(Entitlement, authorize?: false), &{&1.wp_order_id, &1.status})
  end

  test "a rolled-back refund retains the original grant, audit and order evidence" do
    id = scope()
    assert event("order.changed", 42, order(id)).status == :applied
    [sync] = Ash.read!(Kura.Integrations.OrderSync, authorize?: false)

    assert {:error, :abort} =
             Repo.transaction(fn ->
               assert event("order.changed", 42, refund(order(id))).status == :applied
               assert [%{status: :revoked}] = Ash.read!(Entitlement, authorize?: false)
               Repo.rollback(:abort)
             end)

    assert [%{status: :active}] = Ash.read!(Entitlement, authorize?: false)
    assert [%{kind: :grant}] = Ash.read!(Kura.Library.EntitlementChange, authorize?: false)
    assert [original] = Ash.read!(Kura.Integrations.OrderSync, authorize?: false)
    assert original.last_synced_at == sync.last_synced_at and original.withheld_items == []
    assert [_] = Ash.read!(IntegrationEvent, authorize?: false)
  end

  test "ambiguous refunds do not revoke existing rights" do
    id = scope()
    assert event("order.changed", 42, order(id)).status == :applied

    invalid = [
      refund(order(id), 0),
      put_in(refund(order(id)), ["refunds", "items", Access.at(0), "amount"], "19.99"),
      put_in(refund(order(id)), ["refunds", "items", Access.at(0), "refunded_payment"], false),
      refund(order(id))
      |> put_in(["refunds", "items", Access.at(0), "amount"], "4.99")
      |> put_in(["refunds", "items", Access.at(0), "lines"], [])
      |> put_in(["refunds", "items", Access.at(0), "line_count"], 0),
      put_in(refund(order(id)), ["refunds", "complete"], false),
      put_in(refund(order(id)), ["refunds", "count"], 2),
      put_in(refund(order(id)), ["refunds", "items", Access.at(0), "parent_id"], 99),
      put_in(refund(order(id)), ["refunds", "items", Access.at(0), "currency"], "EUR")
    ]

    for snapshot <- invalid do
      assert event("order.changed", 42, snapshot).status == :rejected
      assert [%{status: :active}] = Ash.read!(Entitlement, authorize?: false)
    end
  end

  test "refund revokes a disabled reader's grant and correction cannot restore access" do
    id = scope()
    assert event("order.changed", 42, order(id)).status == :applied
    [user] = Ash.read!(User, authorize?: false)
    disabled = Map.merge(account(), %{"security_revision" => 2, "access" => "disabled"})

    assert event("account.changed", 17, %{"complete" => true, "account" => disabled}).status ==
             :applied

    Ash.update!(user, %{},
      action: :disable,
      actor: %Kura.Accounts.SecurityAction{user_id: user.id, action: :disable}
    )

    refunded = refund(order(id)) |> Map.put("account", disabled)
    assert event("order.changed", 42, refunded).status == :applied
    assert [%{status: :revoked}] = Ash.read!(Entitlement, authorize?: false)
    stub_order(Map.put(order(id), "account", disabled))

    assert {:error, _} =
             Corrections.run(
               "fixture",
               42,
               :restore,
               "operator",
               "verified correction",
               Ecto.UUID.generate(),
               30
             )

    assert [%{status: :revoked}] = Ash.read!(Entitlement, authorize?: false)
    assert {:error, :denied} = Kura.Library.Reader.snapshot(user)
  end

  test "verified owner correction moves existing purchase and does not clear an operator block" do
    id = scope()
    assert event("order.changed", 42, order(id)).status == :applied
    [grant] = Ash.read!(Entitlement, authorize?: false)
    old = Ash.get!(User, grant.user_id, authorize?: false)
    new = registered(18)

    Ash.update!(grant, %{reason: "support block", correlation_ref: "fixture"},
      action: :revoke,
      actor: actor(:revoke)
    )

    corrected = order(id) |> Map.put("wp_user_id", 18) |> Map.put("account", account(18))
    stub_order(corrected)
    correlation = Ecto.UUID.generate()

    assert :ok =
             Corrections.run(
               "fixture",
               42,
               :correct_owner,
               "operator",
               "verified transfer",
               correlation
             )

    assert %{user_id: new_id, status: :revoked, operator_block: true} =
             Ash.get!(Entitlement, grant.id, authorize?: false)

    assert new_id == new.id
    assert event("order.changed", 42, corrected).status == :applied
    assert event("order.changed", 42, order(id)).status == :rejected

    assert %{user_id: ^new_id, operator_block: true} =
             Ash.get!(Entitlement, grant.id, authorize?: false)

    assert {:ok, %{publications: []}} = Kura.Library.Reader.snapshot(old)
    assert {:ok, %{publications: []}} = Kura.Library.Reader.snapshot(new)

    assert Enum.any?(Ash.read!(Kura.Library.EntitlementChange, authorize?: false), fn change ->
             change.entitlement_id == grant.id and change.kind == :correct_owner and
               change.old_user_id == old.id and change.new_user_id == new.id and
               change.correlation_ref == correlation
           end)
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

  test "paid processing order grants the original scope" do
    id = scope()

    assert event("order.changed", 42, Map.put(order(id), "status", "processing")).status ==
             :applied

    assert [%{scope_id: ^id, status: :active}] = Ash.read!(Entitlement, authorize?: false)
  end

  test "unpaid order does not register a user" do
    id = scope()
    assert event("order.changed", 42, Map.put(order(id), "paid", false)).status == :rejected
    assert Ash.read!(User, authorize?: false) == []
  end

  test "store disable and reactivation require newer revisions and never change reader sessions" do
    scope = scope()
    assert event("order.changed", 42, order(scope)).status == :applied
    [user] = Ash.read!(User, authorize?: false)
    {:ok, %{access_token: old}} = TestClaim.claim(17)
    disabled = Map.merge(account(), %{"security_revision" => 2, "access" => "disabled"})

    assert event("account.changed", 17, %{"complete" => true, "account" => disabled}).status ==
             :applied

    assert %{store_disabled: true, status: :active} = Ash.get!(User, user.id, authorize?: false)
    assert {:ok, _} = Session.authenticate(old)
    assert :error = TestClaim.claim(17, TestClaim.challenge("other@example.invalid"))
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

    assert %{store_disabled: false, status: :active} = Ash.get!(User, user.id, authorize?: false)
    assert {:ok, _} = Session.authenticate(old)

    assert {:ok, %{access_token: token}} =
             Native.verify(TestClaim.challenge("owner@example.invalid"))

    assert {:ok, _} = Session.authenticate(token)
  end

  test "a store security revision gap cannot reset Kura credentials" do
    registered()
    {:ok, %{access_token: token}} = TestClaim.claim(17)
    assert {:ok, _} = Session.authenticate(token)
    newer = Map.put(account(), "security_revision", 3)

    assert event("account.changed", 17, %{"complete" => true, "account" => newer}).status ==
             :applied

    assert {:ok, %{last_security_revision: 3}} = Session.authenticate(token)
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

  test "an existing revision-zero reader can receive the first verified purchase" do
    actor = %VerifiedEvent{source_site: "fixture", wp_user_id: 17, action: :register_verified}

    %{id: id, last_security_revision: 0} =
      Ash.create!(User, %{}, action: :register_verified, actor: actor)

    assert event("order.changed", 42, order(scope())).status == :applied
    assert [%{user_id: ^id}] = Ash.read!(Entitlement, authorize?: false)
    assert Ash.get!(User, id, authorize?: false).last_security_revision == 1
  end

  test "a verified owner keeps the same UUID across subsequent purchases" do
    id = scope()
    {:ok, %{access_token: old_token}} = TestClaim.claim(17)
    {:ok, user} = Session.authenticate(old_token)
    assert user.last_security_revision == 1
    assert to_string(user.email) == "reader@example.test"
    assert event("order.changed", 42, order(id)).status == :applied
    assert Ash.get!(User, user.id, authorize?: false).last_security_revision == 1
    assert {:ok, _} = Session.authenticate(old_token)
    assert [%{user_id: user_id}] = Ash.read!(Entitlement, authorize?: false)
    assert user_id == user.id
    second = put_in(order(scope(21)), ["lines", Access.at(0), "product"], 21)
    assert event("order.changed", 43, second).status == :applied

    assert [^user_id, ^user_id] =
             Enum.map(Ash.read!(Entitlement, authorize?: false), & &1.user_id)
  end

  test "refunds, cancelled orders and guests cannot create users" do
    id = scope()

    for invalid <- [
          Map.put(order(id), "refunded", true),
          Map.put(order(id), "status", "pending"),
          Map.put(order(id), "status", "on-hold"),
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

    assert event("account.changed", 17, %{"complete" => true, "account" => profile}).status ==
             :applied

    contradictory = Map.put(profile, "access", "disabled")

    assert %{status: :rejected, last_error_code: "inconsistent_account"} =
             event("account.changed", 17, %{"complete" => true, "account" => contradictory})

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
    Req.Test.stub(Kura.Integrations.Snapshot, &Plug.Conn.send_resp(&1, 503, ""))
    assert :error = TestClaim.claim(17)
    assert Ash.read!(User, authorize?: false) == []

    disabled = Map.merge(account(), %{"security_revision" => 3, "access" => "disabled"})
    stub_account(early, disabled)
    assert :error = TestClaim.claim(17)
    assert Ash.read!(User, authorize?: false) == []

    current =
      Map.merge(account(), %{
        "security_revision" => 4,
        "reactivated_at_revision" => 4,
        "display_name" => "Current"
      })

    stub_account(early, current)
    assert {:ok, %{access_token: token}} = TestClaim.claim(17)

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

  defp start_connection(session) do
    {:ok, user} = Session.authenticate(session.access_token)

    {:ok, %{attempt: attempt, url: url}} =
      Native.connect(user, session.access_token, %{"action" => "start"})

    refute url =~ session.access_token
    refute url =~ "@"
    assert_receive {:kura_otp, _, otp}
    {user, %{"attempt" => attempt, "action" => "confirm", "otp" => otp}}
  end

  defp confirm_store(session) do
    {user, params} = start_connection(session)

    Req.Test.stub(Kura.Accounts.Wordpress, fn conn ->
      Req.Test.json(conn, %{site: "fixture", user_id: 17, account: account()})
    end)

    Native.connect(user, session.access_token, params)
  end

  test "a purchase before sign-in retains the original grants, refunds, audit and reader after reinstall" do
    scope = scope()
    assert event("order.changed", 42, order(scope)).status == :applied
    assert event("order.changed", 43, order(scope)).status == :applied
    assert event("order.changed", 42, refund(order(scope))).status == :applied
    [retained] = Ash.read!(User, authorize?: false)

    history = fn ->
      for table <- ~w(entitlements entitlement_changes integration_events),
          do: Repo.query!("SELECT * FROM " <> table <> " ORDER BY id").rows
    end

    before = history.()
    {:ok, native} = Native.verify(TestClaim.challenge("login@example.invalid"))
    assert {:ok, %{state: "connected", session: session}} = confirm_store(native)
    assert session.account_id == retained.id
    assert history.() == before
    assert :error = Session.authenticate(native.access_token)
    assert Ash.get!(User, native.account_id, authorize?: false).status == :disabled
    assert {:ok, reader} = Session.authenticate(session.access_token)
    assert {:ok, %{publications: [_]}} = Kura.Library.Reader.snapshot(reader)

    assert {:ok, %{state: "connected"}} =
             Native.connect(reader, session.access_token, %{"action" => "start"})

    {:ok, restored} = Native.verify(TestClaim.challenge("login@example.invalid"))
    assert restored.account_id == retained.id
  end

  test "link before purchase and change mailbox without changing ownership" do
    {:ok, session} = Native.verify(TestClaim.challenge("login@example.invalid"))
    assert {:ok, %{state: "connected"}} = confirm_store(session)
    assert event("order.changed", 42, order(scope())).status == :applied
    [grant] = Ash.read!(Entitlement, authorize?: false)
    assert grant.user_id == session.account_id
    {:ok, user} = Session.authenticate(session.access_token)
    params = %{"email" => "new@example.invalid"}
    :ok = Native.request_change(user, params)
    assert_receive {:kura_otp, "login@example.invalid", old}
    assert_receive {:kura_otp, "new@example.invalid", new}

    {:ok, fresh} =
      Native.change(
        user,
        session.access_token,
        Map.merge(params, %{"otp" => new, "old_otp" => old})
      )

    assert fresh.account_id == user.id
    assert {:ok, %{wp_user_id: 17, email: contact}} = Session.authenticate(fresh.access_token)
    assert to_string(contact) == account()["email"]
  end

  test "a purchase between sign-in and linking keeps its buyer UUID" do
    {:ok, session} = Native.verify(TestClaim.challenge("login@example.invalid"))
    assert event("order.changed", 42, order(scope())).status == :applied
    [grant] = Ash.read!(Entitlement, authorize?: false)
    assert {:ok, %{session: fresh}} = confirm_store(session)
    assert fresh.account_id == grant.user_id
  end

  test "a revoked manual grant still prevents recovery" do
    {:ok, session} = Native.verify(TestClaim.challenge("login@example.invalid"))
    registered()

    grant =
      Ash.create!(
        Entitlement,
        %{
          scope_id: scope(),
          user_id: session.account_id,
          source_ref: "gift",
          reason: "gift",
          correlation_ref: "gift"
        },
        action: :grant_manual,
        actor: actor(:grant_manual)
      )

    Ash.update!(grant, %{reason: "withdrawn", correlation_ref: "gift"},
      action: :revoke,
      actor: actor(:revoke)
    )

    assert {:ok, %{state: "support"}} = confirm_store(session)
    assert {:ok, %{wp_user_id: nil}} = Session.authenticate(session.access_token)
  end

  test "a claimed buyer cannot be taken over" do
    {:ok, original} = TestClaim.claim(17)
    {:ok, other} = Native.verify(TestClaim.challenge("other@example.invalid"))
    assert {:ok, %{state: "support"}} = confirm_store(other)
    assert {:ok, %{wp_user_id: 17}} = Session.authenticate(original.access_token)
    assert {:ok, %{wp_user_id: nil}} = Session.authenticate(other.access_token)
  end

  test "session issuance failure rolls back disable, token revocation and reassociation" do
    buyer = registered()

    Repo.query!(
      "UPDATE users SET security_changed_at = now() + interval '1 minute' WHERE wp_user_id = 17"
    )

    {:ok, native} = Native.verify(TestClaim.challenge("login@example.invalid"))
    assert :error = confirm_store(native)
    assert {:ok, %{wp_user_id: nil}} = Session.authenticate(native.access_token)
    assert [login] = Ash.read!(Kura.Accounts.Login, authorize?: false)
    assert login.user_id == native.account_id
    refute login.user_id == buyer.id
  end

  test "a different session, wrong code, cancellation and expiry cannot finish a connection" do
    {:ok, first} = Native.verify(TestClaim.challenge("login@example.invalid"))
    {:ok, other} = Native.verify(TestClaim.challenge("other@example.invalid"))
    {user, params} = start_connection(first)
    assert {:ok, %{state: "expired"}} = Native.connect(user, other.access_token, params)
    wrong = if params["otp"] == "000000", do: "111111", else: "000000"
    assert :error = Native.connect(user, first.access_token, %{params | "otp" => wrong})

    assert {:ok, %{state: "cancelled"}} =
             Native.connect(user, first.access_token, %{params | "action" => "cancel"})

    assert {:ok, %{state: "expired"}} = Native.connect(user, first.access_token, params)
    {user, params} = start_connection(first)
    Repo.query!("UPDATE logins SET requested_at = now() - interval '6 minutes'")
    assert {:ok, %{state: "expired"}} = Native.connect(user, first.access_token, params)
  end
end
