defmodule Kura.Integrations.Corrections do
  @moduledoc false
  require Ash.Query
  alias Kura.Accounts.{User, VerifiedEvent}
  alias Kura.Integrations.{Apply, Refunds, Snapshot, Worker}
  alias Kura.Library.{Actor, EntitlementChange}
  alias Kura.Repo

  def run(site, order, action, ref, reason, correlation) do
    actor = %Actor{kind: :operator, ref: ref, source_site: site, action: action}

    if action in [:restore, :correct_owner] and is_integer(order) and order > 0 and
         Actor.match?(actor, %{action: %{name: action}}, kinds: [:operator]) and
         is_binary(reason) and String.trim(reason) != "" and
         Ecto.UUID.cast(correlation) == {:ok, correlation} do
      event = %{
        source_site: site,
        wp_order_id: order,
        event_type: "order.changed",
        external_event_id: correlation
      }

      case Worker.transaction(fn ->
             sync = Worker.serialize(event)
             attrs = %{reason: reason, correlation_ref: correlation}

             with false <-
                    Ash.exists?(
                      Ash.Query.filter(EntitlementChange, correlation_ref == ^correlation),
                      authorize?: false
                    ),
                  {:ok, snapshot} <- Snapshot.fetch(event),
                  {:ok, account, lines, hash} <- Apply.evidence(event, snapshot),
                  true <- Apply.eligible?(snapshot, account),
                  {:ok, [], false} <- Refunds.classify(snapshot, lines),
                  [first | _] = grants <- Apply.grants(event),
                  true <- Apply.matching_sources?(grants, lines),
                  true <- Enum.all?(grants, &(&1.user_id == first.user_id)),
                  old <- Ash.get!(User, first.user_id, authorize?: false),
                  true <-
                    Apply.snapshot_hash(old.wp_user_id, lines) ==
                      (sync.corrected_hash || sync.last_snapshot_hash),
                  %User{status: :active} = user <- reader(site, account),
                  true <- user.last_security_revision <= account["security_revision"],
                  :ok <- change(actor, grants, attrs, user) do
               Ash.update!(
                 sync,
                 %{
                   corrected_hash: hash,
                   last_synced_at: DateTime.utc_now(),
                   withheld_items: if(action == :restore, do: [], else: sync.withheld_items)
                 },
                 action: :record_applied,
                 authorize?: false
               )
             else
               _ -> Repo.rollback(:unverified_correction)
             end
           end) do
        {:ok, _} -> :ok
        {:error, _} -> {:error, :unverified_correction}
      end
    else
      {:error, :denied}
    end
  rescue
    _ -> {:error, :correction_failed}
  end

  defp reader(site, account) do
    actor = %VerifiedEvent{
      action: :for_session,
      source_site: site,
      wp_user_id: account["wp_user_id"]
    }

    Ash.read_one!(User, action: :for_session, actor: actor)
  end

  defp change(%{action: :correct_owner} = actor, grants, attrs, user) do
    for grant <- grants do
      Ash.update!(grant, Map.put(attrs, :new_user_id, user.id),
        action: :correct_owner,
        actor: actor
      )
    end

    :ok
  end

  defp change(%{action: :restore} = actor, [%{user_id: id} | _] = grants, attrs, %{id: id}) do
    revoked = Enum.filter(grants, &(&1.status == :revoked))
    for grant <- revoked, do: Ash.update!(grant, attrs, action: :restore, actor: actor)
    if revoked != [], do: :ok, else: :unchanged
  end

  defp change(_, _, _, _), do: :denied
end
