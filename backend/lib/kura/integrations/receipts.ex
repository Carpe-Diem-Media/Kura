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
      persist(data, body, nil, nil)
    else
      _ -> {:error, :invalid}
    end
  end

  def replay(id, %Actor{kind: :operator, action: :replay, source_site: site, ref: ref} = actor) do
    with true <- Actor.match?(actor, %{action: %{name: :replay}}, kinds: [:operator]),
         {:ok, %{source_site: ^site, status: status} = event}
         when status in [:applied, :rejected, :exhausted] <-
           Ash.get(IntegrationEvent, id, authorize?: false) do
      data = Map.put(message(event), "event_id", Ecto.UUID.generate())
      persist(data, Jason.encode!(data), id, ref)
    else
      _ -> {:error, :denied}
    end
  end

  def replay(_, _), do: {:error, :denied}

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

  defp persist(data, body, original, operator) do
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
              approved_by: operator
            },
            action: :receive,
            authorize?: false
          )
          |> schedule()

        %{payload_hash: ^hash} = event ->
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
