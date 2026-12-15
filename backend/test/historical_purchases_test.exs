defmodule Kura.HistoricalPurchasesTest do
  use ExUnit.Case, async: true
  alias Kura.Integrations.HistoricalPurchases

  @epub "11111111-1111-4111-8111-111111111111"
  @mp3 "22222222-2222-4222-8222-222222222222"
  @pdf "33333333-3333-4333-8333-333333333333"
  @user %{
    source_site: "fixture",
    wp_user_id: 17,
    id: "44444444-4444-4444-8444-444444444444",
    status: :active,
    store_disabled: false
  }
  @grant %{
    source_site: "fixture",
    wp_order_id: 1,
    wp_order_item_id: 30,
    source_kind: :purchase,
    user_id: @user.id,
    scope_id: @epub,
    status: :active,
    operator_block: false
  }
  @line %{
    "id" => 30,
    "product" => 20,
    "variation" => 2,
    "quantity" => 1,
    "historical" => {:reviewed, 20, 2, [@epub]}
  }
  @order %{
    "source_site" => "fixture",
    "wp_order_id" => 1,
    "wp_user_id" => 17,
    "account" => %{"wp_user_id" => 17, "access" => "active"},
    "payment" => :verified,
    "complete" => true,
    "line_count" => 1,
    "lines" => [@line],
    "status" => "completed",
    "paid" => true,
    "settled" => true,
    "refunded" => false,
    "refunds" => %{
      "complete" => true,
      "currency" => "ZAR",
      "order_total" => "20.00",
      "count" => 0,
      "items" => []
    }
  }

  defp run(orders, grants \\ [], users \\ [@user]),
    do: HistoricalPurchases.reconcile(orders, users, grants, {:complete, []})

  defp with_line(line), do: %{@order | "lines" => [line]}

  defp refund(order, lines \\ []) do
    full = lines == []

    item = %{
      "id" => 80,
      "parent_id" => order["wp_order_id"],
      "currency" => "ZAR",
      "amount" => if(full, do: "20.00", else: "10.00"),
      "refunded_payment" => true,
      "line_count" => length(lines),
      "lines" => lines
    }

    %{
      order
      | "status" => if(full, do: "refunded", else: "completed"),
        "refunded" => true,
        "refunds" => %{order["refunds"] | "count" => 1, "items" => [item]}
    }
  end

  def example do
    audio = %{@line | "id" => 31, "variation" => 3, "historical" => {:reviewed, 20, 3, [@mp3]}}

    HistoricalPurchases.reconcile(
      [
        %{@order | "lines" => [@line, audio], "line_count" => 2},
        refund(%{@order | "wp_order_id" => 2}),
        %{@order | "wp_order_id" => 3, "payment" => :manual_eft},
        %{@order | "wp_order_id" => 4, "lines" => [%{@line | "historical" => :non_reader}]},
        %{@order | "wp_order_id" => 5}
      ],
      [@user],
      [@grant],
      {:complete, [%{source_site: "fixture", wp_order_id: 5, withheld_items: [30]}]}
    )
  end

  test "separate formats, independent refunded purchase, EFT and ordinary goods" do
    report = example()
    assert report == example()
    assert report.source_lines == 6
    assert report.eligible == 2
    assert report.counts == %{represented: 1, missing: 1, refunded: 1, review: 2, non_reader: 1}

    assert [
             %{status: :represented, scopes: [@epub]},
             %{missing: [@mp3]},
             %{status: :refunded},
             %{reasons: [:manual_eft]},
             %{status: :non_reader},
             %{reasons: [:withheld_item]}
           ] = report.rows

    refute inspect(report) =~ "20.00"
  end

  test "a refund before delivery leaves a hold even when the refund disappears" do
    holds = {:complete, [%{source_site: "fixture", wp_order_id: 1, withheld_items: [30]}]}

    assert [%{status: :refunded, reasons: []}] =
             HistoricalPurchases.reconcile([refund(@order)], [@user], [], holds).rows

    for grants <- [[], [@grant]] do
      report = HistoricalPurchases.reconcile([@order], [@user], grants, holds)
      assert report.eligible == 0
      assert [%{status: :review, reasons: [:withheld_item]}] = report.rows
    end
  end

  test "only the exact site, order and item are held and unmatched holds stay visible" do
    holds =
      {:complete,
       [
         %{source_site: "fixture", wp_order_id: 1, withheld_items: [30, 32]},
         %{source_site: "other", wp_order_id: 2, withheld_items: [30]}
       ]}

    pair = %{@order | "lines" => [@line, %{@line | "id" => 31}], "line_count" => 2}
    independent = %{@order | "wp_order_id" => 2}
    report = HistoricalPurchases.reconcile([pair, independent], [@user], [], holds)
    assert report.eligible == 2

    assert [
             %{source: {"fixture", 1, 30}, reasons: [:withheld_item]},
             %{source: {"fixture", 1, 31}, status: :missing},
             %{source: {"fixture", 1, 32}, reasons: [:unmatched_hold]},
             %{source: {"fixture", 2, 30}, status: :missing},
             %{source: {"other", 2, 30}, reasons: [:unmatched_hold]}
           ] = report.rows
  end

  test "unavailable hold evidence cannot certify an empty hold inventory" do
    assert {:error, :hold_evidence_unavailable} =
             HistoricalPurchases.reconcile([@order], [@user], [], :unavailable)

    assert run([@order]).eligible == 1
  end

  test "bundle compares exact historical rights, independent of current offer or quantity" do
    order =
      with_line(%{@line | "quantity" => 2, "historical" => {:reviewed, 20, 2, [@mp3, @epub]}})

    grants = [@grant, %{@grant | scope_id: @pdf}]
    report = run([Map.put(order, "current_scopes", [@pdf])], grants)
    assert [%{extra: [@pdf], missing: [@mp3], status: :review, user_id: id}] = report.rows
    assert id == @user.id
    assert report == run([order], Enum.reverse(grants))
    assert [%{status: :represented}] = run([order], [@grant, %{@grant | scope_id: @mp3}]).rows
  end

  test "duplicates never count as independent rights and contradictions have no winner" do
    assert run([@order, @order]).exceptions == %{duplicate_source: 1}
    changed = %{@order | "wp_user_id" => 18}
    report = run([@order, changed])
    assert report == run([changed, @order])
    assert report.exceptions == %{contradictory_source: 1}
    assert run([%{@order | "lines" => [@line, @line], "line_count" => 2}]).eligible == 0
  end

  test "confirmed line reversal, ambiguous quantity and full refund with active target" do
    entry = %{
      "id" => 90,
      "type" => "line_item",
      "order_item_id" => 30,
      "quantity" => -1,
      "total" => "-10.00",
      "tax" => "0"
    }

    order = %{@order | "lines" => [@line, %{@line | "id" => 31}], "line_count" => 2}

    assert [
             %{source: {"fixture", 1, 30}, status: :refunded},
             %{source: {"fixture", 1, 31}, missing: [@epub]}
           ] =
             run([refund(order, [entry])]).rows

    partial = refund(with_line(%{@line | "quantity" => 2}), [entry])
    assert run([partial]).exceptions == %{ambiguous_refund: 1}
    assert run([refund(@order)], [@grant]).exceptions == %{active_after_refund: 1}
    assert run([refund(@order)], [%{@grant | status: :revoked}]).exceptions == %{}
  end

  test "revocations, blocks and independent free/manual sources survive comparison" do
    for kind <- [:manual, :free] do
      assert run([@order], [%{@grant | source_kind: kind}]).counts == %{missing: 1}
    end

    protected = %{@grant | status: :revoked, operator_block: true}

    assert [%{blocked: [@epub], revoked: [@epub], missing: [], status: :review}] =
             run([@order], [protected]).rows

    assert run([], [@grant]).exceptions == %{target_only: 1}
  end

  test "site and UUID must agree, even with matching contact details" do
    other = %{@user | id: @pdf}
    order = Map.put(@order, "email", "private@example.invalid")
    report = run([order], [], [Map.put(@user, :email, order["email"]), other])
    refute inspect(report) =~ "private"
    assert report.exceptions == %{identity_conflict: 1}
    assert run([order], [@grant], [other]).exceptions == %{identity_conflict: 1}

    assert run([order], [], [%{@user | source_site: "other"}]).exceptions == %{
             unmatched_identity: 1
           }

    assert run([order], [], [%{@user | store_disabled: true}]).exceptions == %{
             restricted_account: 1
           }

    assert run([%{order | "wp_user_id" => 0}]).exceptions == %{guest: 1}
  end

  test "incomplete evidence cannot qualify a purchase" do
    for order <- [
          %{@order | "settled" => false},
          %{@order | "status" => "pending"},
          Map.delete(@order, "payment")
        ] do
      assert run([order]).exceptions == %{unverified_settlement: 1}
    end

    assert run([with_line(Map.delete(@line, "historical"))]).exceptions == %{
             missing_historical_mapping: 1
           }

    assert run([with_line(%{@line | "variation" => 4})]).exceptions == %{ambiguous_ownership: 1}
    assert run([%{@order | "lines" => []}]).exceptions == %{incomplete_order: 1}
    assert run([Map.delete(@order, "refunds")]).exceptions == %{ambiguous_refund: 1}
  end
end
