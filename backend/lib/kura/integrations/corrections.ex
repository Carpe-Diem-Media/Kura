defmodule Kura.Integrations.Corrections do
  @moduledoc false
  require Ash.Query
  alias Kura.Accounts.{User, VerifiedEvent}
  alias Kura.Integrations.{Apply, IntegrationEvent, Receipts, Refunds, Snapshot, Worker}
  alias Kura.Library.{Actor, EntitlementChange}
  alias Kura.Repo

  def run(site, order, action, ref, reason, correlation, item \\ nil) do
    actor = %Actor{kind: :operator, ref: ref, source_site: site, action: action}

    if (action == :correct_owner or (action == :restore and is_integer(item) and item > 0)) and
         is_integer(order) and order > 0 and
         Actor.match?(actor, %{action: %{name: action}}, kinds: [:operator]) and
         is_binary(reason) and String.trim(reason) != "" and
         Ecto.UUID.cast(correlation) == {:ok, correlation} do
      event = %{
        source_site: site,
        wp_order_id: order,
        event_type: "order.changed",
        external_event_id: correlation
      }

      attrs = %{reason: reason, correlation_ref: correlation}

      case Worker.transaction(fn -> correct(event, actor, attrs, item) end) do
        {:ok, result} -> result
        {:error, _} -> {:error, :unverified_correction}
      end
    else
      {:error, :denied}
    end
  rescue
    _ -> {:error, :correction_failed}
  end

  defp correct(event, actor, attrs, item) do
    sync = Worker.serialize(event)
    expected = sync.corrected_hash || sync.last_snapshot_hash
    correlation = attrs.correlation_ref

    with false <-
           Ash.exists?(Ash.Query.filter(EntitlementChange, correlation_ref == ^correlation),
             authorize?: false
           ),
         false <-
           Ash.exists?(
             Ash.Query.filter(
               IntegrationEvent,
               source_site == ^event.source_site and external_event_id == ^correlation
             ),
             authorize?: false
           ),
         {:ok, snapshot} <- Snapshot.fetch(event),
         {:ok, account, lines, hash} <- Apply.evidence(event, snapshot),
         true <- Apply.eligible?(snapshot, account),
         {:ok, [], false} <- Refunds.classify(snapshot, lines),
         grants = Apply.grants(event),
         true <- Apply.matching_sources?(grants, lines),
         true <- valid_target?(actor.action, item, lines, grants, hash, expected),
         user <- reader(actor.source_site, account),
         true <- eligible_owner?(user, account, grants, actor.action),
         {:ok, result} <-
           change(actor, grants, attrs, user, sync, item) do
      changes =
        case actor.action do
          :correct_owner -> %{corrected_hash: hash}
          :restore -> %{withheld_items: List.delete(sync.withheld_items, item)}
        end

      Ash.update!(sync, Map.put(changes, :last_synced_at, DateTime.utc_now()),
        action: :record_applied,
        authorize?: false
      )

      if result == :completed, do: :ok, else: {:ok, result}
    else
      _ -> Repo.rollback(:unverified_correction)
    end
  end

  defp valid_target?(:restore, item, lines, _, hash, expected) do
    hash == expected and Enum.any?(lines, &(&1["id"] == item and &1["state"] == "reader"))
  end

  defp valid_target?(:correct_owner, _, lines, [first | _] = grants, _, expected) do
    old = Ash.get!(User, first.user_id, authorize?: false)

    Enum.all?(grants, &(&1.user_id == first.user_id)) and
      Apply.snapshot_hash(old.wp_user_id, lines) == expected
  end

  defp valid_target?(_, _, _, _, _, _), do: false

  # First enrollment belongs to the normal purchase worker after a hold is released.
  defp eligible_owner?(nil, _, [], :restore), do: true

  defp eligible_owner?(
         %User{status: :active, store_disabled: false} = user,
         account,
         grants,
         action
       ) do
    user.last_security_revision <= account["security_revision"] and
      (action == :correct_owner or Enum.all?(grants, &(&1.user_id == user.id)))
  end

  defp eligible_owner?(_, _, _, _), do: false

  defp reader(site, account) do
    actor = %VerifiedEvent{
      action: :for_session,
      source_site: site,
      wp_user_id: account["wp_user_id"]
    }

    Ash.read_one!(User, action: :for_session, actor: actor)
  end

  defp change(%{action: :correct_owner} = actor, grants, attrs, user, _, _) do
    for grant <- grants do
      Ash.update!(grant, Map.put(attrs, :new_user_id, user.id),
        action: :correct_owner,
        actor: actor
      )
    end

    {:ok, :completed}
  end

  defp change(%{action: :restore} = actor, grants, attrs, _, sync, item) do
    case Enum.filter(grants, &(&1.wp_order_item_id == item)) do
      [] ->
        if item in sync.withheld_items do
          # Queue and release in one transaction. The worker re-reads canonical
          # evidence before issuing any grant and links its audit to this receipt.
          Receipts.reconcile(
            sync.wp_order_id,
            %{actor | action: :reconcile},
            "Release withheld item #{item}: #{attrs.reason}",
            attrs.correlation_ref
          )
        else
          :denied
        end

      selected ->
        revoked = Enum.filter(selected, &(&1.status == :revoked))
        for grant <- revoked, do: Ash.update!(grant, attrs, action: :restore, actor: actor)
        if revoked != [], do: {:ok, :completed}, else: :unchanged
    end
  end
end
