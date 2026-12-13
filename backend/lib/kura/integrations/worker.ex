defmodule Kura.Integrations.Worker do
  use Oban.Worker, queue: :woocommerce, max_attempts: 6
  alias Kura.Integrations.{Apply, IntegrationEvent, OrderSync, Receipts, Snapshot}
  alias Kura.Repo
  require Ash.Query

  @impl true
  def timeout(_), do: 15_000

  @impl true
  def perform(%Oban.Job{args: %{"repair" => true}}), do: repair()

  def perform(%Oban.Job{args: %{"event_id" => id} = args, attempt: attempt, id: job_id}) do
    number = Map.get(args, "offset", 0) + attempt

    case process(id, job_id, number) do
      {:ok, _} ->
        :ok

      {:error, {kind, code}} when kind in [:retry, :error] and is_atom(code) ->
        failure(id, job_id, number, kind, code)

      # A nested Ash transaction can roll back the outer transaction with a changeset.
      {:error, _} ->
        failure(id, job_id, number, :retry, :apply_failed)
    end
  end

  defp process(id, job_id, number) do
    transaction(fn ->
      event = locked(id)

      if pending?(event, job_id) do
        sync = serialize(event)

        with {:ok, snapshot} <- Snapshot.fetch(event),
             :ok <- Apply.run(event, sync, snapshot) do
          transition(event, :apply, number, nil)
        else
          {:review, code} -> transition(event, :reject, number, code)
          {kind, code} when is_atom(code) -> Repo.rollback({kind, code})
          _ -> Repo.rollback({:retry, :apply_failed})
        end
      end
    end)
  rescue
    # Keep provider data and Ash changesets out of Oban's persisted error text.
    _ -> {:error, {:retry, :apply_failed}}
  end

  def transaction(fun) do
    Repo.transaction(
      fn ->
        Repo.query!("SET LOCAL lock_timeout = '2s'")
        Repo.query!("SET LOCAL statement_timeout = '8s'")
        fun.()
      end,
      timeout: 12_000
    )
  end

  defp locked(id) do
    IntegrationEvent
    |> Ash.Query.filter(id == ^id)
    |> Ash.Query.lock("FOR UPDATE")
    |> Ash.read_one!(authorize?: false)
  end

  defp pending?(event, job_id) do
    event != nil and event.status in [:received, :retryable] and
      event.job_id == job_id
  end

  def serialize(%{wp_order_id: nil, wp_user_id: id}) do
    Repo.query!("SELECT pg_advisory_xact_lock($1::bigint)", [id])
    nil
  end

  def serialize(event) do
    attrs = Map.take(event, [:source_site, :wp_order_id])
    Ash.create!(OrderSync, attrs, action: :ensure_order, authorize?: false)

    OrderSync
    |> Ash.Query.filter(^Map.to_list(attrs))
    |> Ash.Query.lock("FOR UPDATE")
    |> Ash.read_one!(authorize?: false)
  end

  defp failure(id, job_id, number, kind, code) do
    {:ok, result} =
      transaction(fn ->
        event = locked(id)

        if pending?(event, job_id) do
          action =
            cond do
              kind == :error -> :reject
              number >= 6 -> :exhaust
              true -> :record_retry
            end

          transition(event, action, number, code)
          if action == :record_retry, do: {:error, code}, else: :ok
        else
          :ok
        end
      end)

    result
  end

  defp transition(event, action, number, code) do
    Ash.update!(event, %{attempt_count: number, last_error_code: code && Atom.to_string(code)},
      action: action,
      authorize?: false
    )
  end

  # Lifeline rescues orphaned executions. Only replace missing or finished jobs.
  def repair do
    {:ok, _} =
      transaction(fn ->
        if Application.get_env(:kura, :snapshot_http), do: Receipts.scan_orders()

        rows =
          Repo.query!("""
          SELECT e.id, j.attempt, j.max_attempts
          FROM integration_events e LEFT JOIN oban_jobs j ON e.job_id = j.id
          WHERE e.status IN ('received','retryable')
            AND (j.id IS NULL OR j.state IN ('discarded','cancelled','completed'))
          ORDER BY e.inserted_at LIMIT 50 FOR UPDATE OF e SKIP LOCKED
          """).rows

        for [id, attempt, limit] <- rows do
          event = locked(Ecto.UUID.load!(id))

          used =
            if limit, do: max(event.attempt_count, 6 - limit + attempt), else: event.attempt_count

          if used >= 6 do
            transition(event, :exhaust, 6, :job_exhausted)
          else
            event =
              if used > event.attempt_count,
                do: transition(event, :record_retry, used, :job_interrupted),
                else: event

            Receipts.schedule(event)
          end
        end
      end)

    :ok
  end
end
