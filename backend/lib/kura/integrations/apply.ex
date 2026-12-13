defmodule Kura.Integrations.Apply do
  @moduledoc false
  require Ash.Query
  alias Kura.Accounts.{User, VerifiedEvent}
  alias Kura.Integrations.{IntegrationEvent, MappingRevision, Refunds, Snapshot}
  alias Kura.Library.{Actor, Entitlement}
  alias Kura.Repo

  # The caller holds the event and order locks and commits the event together
  # with these changes. Snapshots come only from the configured adapter.
  def run(%{event_type: "account.changed"} = event, nil, snapshot) do
    with {:ok, account} <- account(snapshot["account"], event.wp_user_id),
         {:ok, _} <- sync_reader(event.source_site, account, true) do
      :ok
    end
  end

  def run(%{event_type: "order.changed"} = event, sync, snapshot) do
    with {:ok, account, lines, hash} <- evidence(event, snapshot),
         true <-
           is_nil(sync.last_snapshot_hash) or
             (sync.corrected_hash || sync.last_snapshot_hash) == hash,
         {:ok, refunded, review} <- Refunds.classify(snapshot, lines),
         existing = grants(event),
         true <- matching_sources?(existing, lines) do
      reader_lines = Enum.filter(lines, &(&1["state"] == "reader"))
      reversed = for line <- reader_lines, line["id"] in refunded, do: line["id"]
      withheld = Enum.uniq(sync.withheld_items ++ reversed)
      unresolved = sync.withheld_items -- refunded
      remaining = Enum.reject(reader_lines, &(&1["id"] in withheld))

      for grant <- existing, grant.wp_order_item_id in refunded, grant.status == :active do
        Ash.update!(grant, %{reason: "verified refund", correlation_ref: event.id},
          action: :revoke,
          actor: actor(event, :revoke)
        )
      end

      result =
        cond do
          review ->
            {:review, :refund_review}

          remaining == [] ->
            :ok

          refunded != [] and
              Enum.all?(remaining, fn line ->
                Enum.all?(line["scope_ids"], &find_grant(existing, line, &1))
              end) ->
            :ok

          not eligible?(snapshot, account) ->
            {:error, :invalid_snapshot}

          true ->
            with {:ok, user} <- sync_reader(event.source_site, account, false) do
              apply_grants(event, user, remaining, existing)
            end
        end

      # Enrollment cannot veto a confirmed reversal. Persist the exception
      # alongside the reversal so support can recover any outstanding delivery.
      result =
        case result do
          :ok when unresolved != [] -> {:review, :refund_review}
          {:error, code} when refunded != [] -> {:review, code}
          other -> other
        end

      if result == :ok or match?({:review, _}, result) do
        Ash.update!(
          sync,
          %{
            last_snapshot_hash: sync.last_snapshot_hash || hash,
            withheld_items: withheld,
            last_synced_at: DateTime.utc_now()
          },
          action: :record_applied,
          authorize?: false
        )
      end

      result
    else
      false -> {:error, :ownership_or_line_conflict}
      error -> error
    end
  end

  def evidence(event, snapshot) do
    with {:ok, account} <- account(snapshot["account"], snapshot["wp_user_id"]),
         {:ok, lines} <- lines(event.source_site, snapshot),
         true <- Enum.any?(lines, &(&1["state"] == "reader")) do
      {:ok, account, lines, snapshot_hash(snapshot["wp_user_id"], lines)}
    else
      false -> {:error, :invalid_snapshot}
      error -> error
    end
  end

  def eligible?(snapshot, account) do
    account["access"] == "active" and snapshot["status"] in ["processing", "completed"] and
      snapshot["paid"] == true and snapshot["settled"] == true
  end

  defp account(
         %{
           "wp_user_id" => id,
           "email" => email,
           "display_name" => name,
           "security_revision" => revision,
           "access" => access,
           "reactivated_at_revision" => reactivated
         } = account,
         id
       )
       when is_integer(revision) and revision > 0 and revision <= 9_223_372_036_854_775_807 and
              is_integer(reactivated) and reactivated >= 0 and reactivated <= revision and
              access in ["active", "disabled"] do
    if positive?(id) and is_binary(email) and is_binary(name) do
      {:ok, account}
    else
      {:error, :invalid_account}
    end
  end

  defp account(_, _), do: {:error, :invalid_account}

  defp sync_reader(site, account, account_event?) do
    id = account["wp_user_id"]
    Repo.query!("SELECT pg_advisory_xact_lock($1::bigint)", [id])
    actor = %VerifiedEvent{source_site: site, wp_user_id: id, action: :for_session}

    case Ash.read_one(User, action: :for_session, actor: actor) do
      {:ok, nil} when account_event? ->
        {:error, :unknown_reader}

      {:ok, nil} ->
        register(%{actor | action: :register_verified}, account)

      {:ok, %User{status: :disabled}} when not account_event? ->
        {:error, :account_inactive}

      {:ok, user} ->
        apply_account(user, account, site, account_event?)

      {:error, _} ->
        {:retry, :reader_unavailable}
    end
  end

  # Both callers hold the registration lock. An earlier account notification
  # may already be terminal, so use it to read current state without replaying it.
  def register(%VerifiedEvent{action: :register_verified} = actor, purchase \\ nil) do
    prior =
      IntegrationEvent
      |> Ash.Query.filter(source_site == ^actor.source_site and wp_user_id == ^actor.wp_user_id)
      |> Ash.Query.limit(1)
      |> Ash.read_one!(authorize?: false)

    with {:ok, current} <- enrollment_account(prior, purchase),
         {:ok, attrs} <- enrollment_attributes(current) do
      Ash.create(User, attrs, action: :register_verified, actor: actor)
    end
  end

  defp enrollment_account(nil, purchase), do: {:ok, purchase}

  defp enrollment_account(prior, purchase) do
    with {:ok, snapshot} <- Snapshot.fetch(prior),
         {:ok, current} <- account(snapshot["account"], prior.wp_user_id) do
      if purchase && current["security_revision"] < purchase["security_revision"],
        do: {:retry, :stale_account},
        else: {:ok, current}
    end
  end

  defp enrollment_attributes(nil), do: {:ok, %{}}
  defp enrollment_attributes(%{"access" => "disabled"}), do: {:error, :account_inactive}

  defp enrollment_attributes(account) do
    {:ok,
     %{
       email: account["email"],
       display_name: account["display_name"],
       last_security_revision: account["security_revision"]
     }}
  end

  defp apply_account(user, account, site, account_event?) do
    revision = account["security_revision"]
    previous = user.last_security_revision

    disabled = account["access"] == "disabled"
    was_disabled = user.status == :disabled

    actor = fn action ->
      %VerifiedEvent{source_site: site, wp_user_id: user.wp_user_id, action: action}
    end

    cond do
      revision < previous ->
        {:error, :stale_account}

      revision == previous and was_disabled != disabled ->
        {:error, :inconsistent_account}

      user.status == :disabled and not disabled and
          (not account_event? or account["reactivated_at_revision"] <= previous) ->
        {:error, :reactivation_not_verified}

      true ->
        # Disable already revokes tokens. A revision gap can hide an entire
        # disable/reactivate cycle even when the current state is still active.
        action =
          cond do
            user.status == :active and disabled -> :disable
            user.status == :disabled and not disabled -> :reactivate
            revision > previous -> :credential_reset
            true -> nil
          end

        user =
          if action, do: Ash.update!(user, %{}, action: action, actor: actor.(action)), else: user

        attrs = %{last_security_revision: revision}

        attrs =
          if account_event?,
            do:
              Map.merge(attrs, %{email: account["email"], display_name: account["display_name"]}),
            else: attrs

        {:ok, Ash.update!(user, attrs, action: :sync_profile, actor: actor.(:sync_profile))}
    end
  end

  defp lines(site, %{"lines" => lines, "line_count" => count})
       when is_list(lines) and is_integer(count) and count == length(lines) do
    ids = Enum.map(lines, fn line -> if is_map(line), do: line["id"], else: nil end)

    if length(Enum.uniq(ids)) == count and Enum.all?(lines, &valid_line?(site, &1)) do
      {:ok, Enum.sort_by(lines, & &1["id"])}
    else
      {:error, :invalid_lines}
    end
  end

  defp lines(_, _), do: {:error, :invalid_lines}

  defp valid_line?(site, %{
         "id" => id,
         "product" => product,
         "variation" => variation,
         "quantity" => quantity,
         "state" => state,
         "revision" => revision,
         "scope_ids" => scopes
       }) do
    valid =
      positive?(id) and positive?(product) and nonnegative?(variation) and positive?(quantity) and
        is_list(scopes) and Enum.all?(scopes, &is_binary/1) and
        length(Enum.uniq(scopes)) == length(scopes)

    cond do
      not valid ->
        false

      state == "non_reader" ->
        is_nil(revision) and scopes == []

      state == "reader" and positive?(revision) and scopes != [] ->
        query =
          Ash.Query.filter(
            MappingRevision,
            source_site == ^site and wp_product_id == ^product and wp_variation_id == ^variation and
              revision == ^revision
          )

        case Ash.read_one!(query, authorize?: false) do
          nil -> false
          mapping -> Enum.sort(mapping.scope_ids) == Enum.sort(scopes)
        end

      true ->
        false
    end
  end

  defp valid_line?(_, _), do: false

  def snapshot_hash(owner, lines) do
    evidence =
      Enum.map(lines, fn line ->
        {line["id"], line["product"], line["variation"], line["quantity"], line["state"],
         line["revision"], Enum.sort(line["scope_ids"])}
      end)

    :crypto.hash(:sha256, :erlang.term_to_binary({owner, evidence}))
    |> Base.encode16(case: :lower)
  end

  def grants(event) do
    query =
      Ash.Query.filter(
        Entitlement,
        source_site == ^event.source_site and source_kind == :purchase and
          wp_order_id == ^event.wp_order_id
      )

    Ash.read!(query, authorize?: false)
  end

  def matching_sources?(grants, lines) do
    expected =
      for line <- lines, scope <- line["scope_ids"], into: MapSet.new(), do: {line["id"], scope}

    Enum.all?(grants, &MapSet.member?(expected, {&1.wp_order_item_id, &1.scope_id}))
  end

  defp find_grant(existing, line, scope) do
    Enum.find(existing, &(&1.wp_order_item_id == line["id"] and &1.scope_id == scope))
  end

  defp apply_grants(event, user, lines, existing) do
    if Enum.any?(existing, &(&1.user_id != user.id)) do
      {:error, :ownership_or_line_conflict}
    else
      for line <- lines, scope <- line["scope_ids"] do
        apply_grant(event, user, line, scope, find_grant(existing, line, scope))
      end

      :ok
    end
  end

  defp apply_grant(event, user, line, scope, nil) do
    attrs = %{
      user_id: user.id,
      scope_id: scope,
      wp_order_id: event.wp_order_id,
      wp_order_item_id: line["id"],
      reason: "verified order",
      correlation_ref: event.id
    }

    Ash.create!(Entitlement, attrs, action: :grant_purchase, actor: actor(event, :grant_purchase))
  end

  defp apply_grant(_event, _user, _line, _scope, _grant), do: :ok

  defp actor(event, action),
    do: %Actor{
      kind: :integration,
      ref: "order-sync",
      action: action,
      source_site: event.source_site
    }

  defp positive?(value),
    do: is_integer(value) and value > 0 and value <= 9_223_372_036_854_775_807

  defp nonnegative?(value),
    do: is_integer(value) and value >= 0 and value <= 9_223_372_036_854_775_807
end
