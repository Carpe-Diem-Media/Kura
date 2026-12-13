defmodule Kura.Integrations.Receipts do
  alias Kura.Integrations.{IntegrationEvent, Worker}
  alias Kura.Library.Actor
  alias Kura.Repo
  require Ash.Query

  def sign(key, purpose, time, body) do
    :crypto.mac(:hmac, :sha256, key, [purpose, ".", time, ".", body])
    |> Base.encode16(case: :lower)
  end

  # Only called after raw-body authentication. Keep duplicate keys visible until shape validation.
  def receive_event(body) do
    with true <- byte_size(body) <= 2048,
         {:ok, %Jason.OrderedObject{values: pairs}} when length(pairs) == 4 <-
           Jason.decode(body, objects: :ordered_objects),
         %{"event_id" => id, "source_site" => site, "type" => type} = data
         when map_size(data) == 4 <- Map.new(pairs),
         true <-
           is_binary(site) and site != "" and site == Application.get_env(:kura, :source_site),
         true <- is_binary(id) and byte_size(id) == 36,
         {:ok, ^id} <- Ecto.UUID.cast(id),
         key when not is_nil(key) <-
           %{"order.changed" => "wp_order_id", "account.changed" => "wp_user_id"}[type],
         subject when is_integer(subject) and subject in 1..9_223_372_036_854_775_807 <- data[key] do
      persist(data, body, nil, nil, nil)
    else
      _ -> {:error, :invalid}
    end
  end

  def replay(
        id,
        %Actor{kind: :operator, action: :replay, source_site: site, ref: ref} = actor,
        reason,
        correlation
      ) do
    with true <- valid_command?(reason, correlation),
         true <- Actor.match?(actor, %{action: %{name: :replay}}, kinds: [:operator]),
         {:ok, %{source_site: ^site, status: status} = event}
         when status in [:applied, :rejected, :exhausted] <-
           Ash.get(IntegrationEvent, id, authorize?: false) do
      data = Map.put(message(event), "event_id", correlation)
      persist(data, Jason.encode!(data), id, ref, reason)
    else
      _ -> {:error, :denied}
    end
  end

  def replay(_, _, _, _), do: {:error, :denied}

  def reconcile(order, %Actor{action: :reconcile} = actor, reason, correlation) do
    if Actor.match?(actor, %{action: %{name: :reconcile}}, kinds: [:operator]) and
         valid_command?(reason, correlation) and is_integer(order) and order > 0 do
      data = order_message(actor.source_site, order, correlation)
      persist(data, Jason.encode!(data), nil, actor.ref, reason)
    else
      {:error, :denied}
    end
  end

  def reconcile(_, _, _, _), do: {:error, :denied}

  defp valid_command?(reason, id) do
    is_binary(reason) and String.trim(reason) != "" and Ecto.UUID.cast(id) == {:ok, id}
  end

  defp order_message(site, order, id) do
    %{"event_id" => id, "type" => "order.changed", "source_site" => site, "wp_order_id" => order}
  end

  # A fresh observation is due only after a successful sync. A failed scan
  # stays visible until a changed notification or an explicit operator action.
  def scan_orders do
    rows =
      Repo.query!(
        """
        SELECT s.source_site, s.wp_order_id
        FROM order_syncs s
        WHERE s.source_site = $1 AND (s.last_synced_at IS NULL OR s.last_synced_at < now() - interval '1 day')
          AND NOT EXISTS (
            SELECT 1 FROM integration_events e
            WHERE e.source_site = s.source_site AND e.wp_order_id = s.wp_order_id
              AND (e.status IN ('received','retryable') OR
                   (e.status IN ('rejected','exhausted') AND
                    (s.last_synced_at IS NULL OR e.processed_at >= s.last_synced_at)))
          )
        ORDER BY s.last_synced_at NULLS FIRST, s.id LIMIT 20 FOR UPDATE OF s SKIP LOCKED
        """,
        [Application.fetch_env!(:kura, :source_site)]
      ).rows

    for [site, order] <- rows do
      data = order_message(site, order, Ecto.UUID.generate())
      {:ok, _} = receive_event(Jason.encode!(data))
    end
  end

  def message(event) do
    subject =
      if event.wp_order_id,
        do: %{"wp_order_id" => event.wp_order_id},
        else: %{"wp_user_id" => event.wp_user_id}

    Map.merge(subject, %{
      "source_site" => event.source_site,
      "type" => event.event_type,
      "event_id" => event.external_event_id
    })
  end

  defp persist(data, body, original, operator, reason) do
    site = data["source_site"]
    id = data["event_id"]
    hash = Base.encode16(:crypto.hash(:sha256, body), case: :lower)

    Repo.transaction(fn ->
      Repo.query!("SELECT pg_advisory_xact_lock(304, $1::int)", [:erlang.phash2({site, id})])

      query =
        Ash.Query.filter(IntegrationEvent, source_site == ^site and external_event_id == ^id)

      case Ash.read_one!(query, authorize?: false) do
        nil ->
          Ash.create!(
            IntegrationEvent,
            %{
              source_site: site,
              external_event_id: id,
              payload_hash: hash,
              event_type: data["type"],
              wp_order_id: data["wp_order_id"],
              wp_user_id: data["wp_user_id"],
              replay_of_id: original,
              approved_by: operator,
              operator_reason: reason
            },
            action: :receive,
            authorize?: false
          )
          |> schedule()

        %{
          payload_hash: ^hash,
          approved_by: ^operator,
          replay_of_id: ^original,
          operator_reason: ^reason
        } = event ->
          event

        _ ->
          Repo.rollback(:conflict)
      end
    end)
  end

  def schedule(event) do
    job =
      Worker.new(%{event_id: event.id, offset: event.attempt_count},
        max_attempts: 6 - event.attempt_count
      )

    case Oban.insert(job) do
      {:ok, job} -> Ash.update!(event, %{job_id: job.id}, action: :schedule, authorize?: false)
      {:error, _} -> Repo.rollback(:enqueue)
    end
  end
end
