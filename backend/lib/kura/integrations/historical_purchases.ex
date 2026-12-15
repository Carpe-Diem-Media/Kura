defmodule Kura.Integrations.HistoricalPurchases do
  @moduledoc """
  Offline comparison of synthetic order snapshots and synthetic Kura evidence.
  Each input covers the same inventory window. See Technical Specification §10.
  """
  alias Kura.Integrations.{Apply, Refunds}

  def reconcile(_orders, _users, _entitlements, :unavailable),
    do: {:error, :hold_evidence_unavailable}

  def reconcile(orders, users, entitlements, {:complete, order_syncs}) do
    owners = Enum.group_by(users, &{&1.source_site, &1.wp_user_id})
    identities = Enum.frequencies_by(users, & &1.id)

    grants =
      entitlements
      |> Enum.filter(&(&1.source_kind == :purchase))
      |> Enum.group_by(&{&1.source_site, &1.wp_order_id, &1.wp_order_item_id})

    sources =
      orders
      |> Enum.group_by(&{&1["source_site"], &1["wp_order_id"]})
      |> Enum.flat_map(fn {key, copies} ->
        compare_order(key, copies, owners, identities, grants)
      end)
      |> Map.new()
      |> apply_holds(order_syncs)

    rows =
      (Map.keys(sources) ++ Map.keys(grants))
      |> Enum.uniq()
      |> Enum.sort()
      |> Enum.map(fn key ->
        Map.put(Map.get(sources, key, review(:target_only)), :source, key)
      end)

    %{
      source_lines: Enum.reduce(orders, 0, &(length(&1["lines"]) + &2)),
      exceptions: Enum.frequencies(Enum.flat_map(rows, & &1.reasons)),
      counts: Enum.frequencies_by(rows, & &1.status),
      eligible: Enum.count(rows, & &1.eligible),
      rows: rows
    }
  end

  # A refund can precede the first grant. Its hold survives a later refund-free snapshot.
  defp apply_holds(sources, order_syncs) do
    for sync <- order_syncs, item <- sync.withheld_items, reduce: sources do
      rows ->
        key = {sync.source_site, sync.wp_order_id, item}

        Map.update(rows, key, review(:unmatched_hold), fn
          %{status: :refunded} = row ->
            row

          row ->
            reasons = [:withheld_item | List.delete(row.reasons, :missing_entitlement)]
            row |> Map.delete(:missing) |> Map.merge(result(:review, reasons))
        end)
    end
  end

  defp compare_order({site, order}, copies, owners, identities, grants) do
    lines = Enum.flat_map(copies, & &1["lines"])
    grouped = Enum.group_by(lines, & &1["id"])
    customers = copies |> Enum.map(& &1["wp_user_id"]) |> Enum.uniq() |> Enum.sort()
    snapshot = hd(copies)
    owner = Map.get(owners, {site, snapshot["wp_user_id"]}, [])
    complete = snapshot["complete"] == true and snapshot["line_count"] == length(lines)

    # A repeated item makes refund allocation unsafe for the other lines too.
    refund =
      if length(copies) == 1 and complete and map_size(grouped) == length(lines),
        do: Refunds.classify(snapshot, lines),
        else: {:error, :refund_review}

    # Keep empty snapshots visible even when there is no item reference.
    items = if lines == [], do: [{nil, []}], else: grouped

    for {item, versions} <- items do
      key = {site, order, item}

      result =
        cond do
          length(copies) > 1 ->
            duplicate(copies)

          length(versions) > 1 ->
            duplicate(versions)

          versions == [] or not complete ->
            review(:incomplete_order)

          true ->
            compare(snapshot, hd(versions), refund, owner, identities, Map.get(grants, key, []))
        end

      {key, Map.put(result, :wp_user_ids, customers)}
    end
  end

  defp duplicate(records) do
    if length(Enum.uniq(records)) == 1,
      do: review(:duplicate_source),
      else: review(:contradictory_source)
  end

  defp compare(order, line, refund, owners, identities, grants) do
    item = line["id"]
    scopes = historical_scopes(line)
    customer = order["wp_user_id"]
    account = order["account"] || %{}

    confirmed =
      case refund do
        {:ok, ids, _} -> item in ids
        _ -> false
      end

    cond do
      not (is_binary(order["source_site"]) and order["source_site"] != "" and
             positive?(order["wp_order_id"]) and positive?(item) and positive?(line["quantity"]) and
             positive?(line["product"]) and is_integer(line["variation"]) and
               line["variation"] >= 0) ->
        review(:invalid_line)

      scopes == :non_reader and grants == [] ->
        result(:non_reader)

      scopes == :non_reader ->
        review(:unexpected_grant)

      confirmed ->
        reasons =
          if Enum.any?(grants, &(&1.status == :active)), do: [:active_after_refund], else: []

        result(:refunded, reasons)

      not positive?(customer) ->
        review(:guest)

      order["payment"] == :manual_eft ->
        review(:manual_eft)

      not match?({:ok, _, false}, refund) ->
        review(:ambiguous_refund)

      account["wp_user_id"] != customer ->
        review(:identity_conflict)

      account["access"] != "active" ->
        review(:restricted_account)

      order["payment"] != :verified or not Apply.eligible?(order, account) ->
        review(:unverified_settlement)

      is_atom(scopes) ->
        review(scopes)

      true ->
        compare_owner(owners, identities, scopes, grants)
    end
  end

  defp compare_owner([], _, _, _), do: review(:unmatched_identity)

  defp compare_owner([user], identities, scopes, grants) do
    cond do
      not uuid?(user.id) or identities[user.id] != 1 or
          Enum.any?(grants, &(&1.user_id != user.id)) ->
        review(:identity_conflict)

      user.status != :active or user.store_disabled ->
        review(:restricted_account)

      true ->
        rights(user, scopes, grants)
    end
  end

  defp compare_owner(_, _, _, _), do: review(:identity_conflict)

  defp historical_scopes(%{"historical" => :non_reader}), do: :non_reader

  defp historical_scopes(%{
         "product" => product,
         "variation" => variation,
         "historical" => {:reviewed, product, variation, scopes}
       })
       when is_list(scopes) and scopes != [] do
    if Enum.all?(scopes, &uuid?/1) and Enum.uniq(scopes) == scopes,
      do: Enum.sort(scopes),
      else: :ambiguous_ownership
  end

  defp historical_scopes(%{"historical" => {:reviewed, _, _, _}}), do: :ambiguous_ownership
  defp historical_scopes(_), do: :missing_historical_mapping

  defp rights(user, scopes, grants) do
    existing = Enum.map(grants, & &1.scope_id)
    missing = scopes -- existing
    extra = Enum.sort(existing -- scopes)
    blocked = for g <- grants, g.operator_block, do: g.scope_id
    revoked = for g <- grants, g.status == :revoked, do: g.scope_id

    reasons =
      for {reason, ids} <- [
            unexpected_scope: extra,
            operator_block: blocked,
            revoked: revoked,
            missing_entitlement: missing
          ],
          ids != [],
          do: reason

    status =
      case reasons do
        [] -> :represented
        [:missing_entitlement] -> :missing
        _ -> :review
      end

    %{
      status: status,
      eligible: true,
      reasons: reasons,
      user_id: user.id,
      scopes: scopes,
      missing: missing,
      extra: extra,
      blocked: Enum.sort(blocked),
      revoked: Enum.sort(revoked)
    }
  end

  defp review(reason), do: result(:review, [reason])
  defp result(status, reasons \\ []), do: %{status: status, eligible: false, reasons: reasons}
  defp positive?(id), do: is_integer(id) and id > 0
  defp uuid?(id), do: is_binary(id) and Ecto.UUID.cast(id) == {:ok, id}
end
