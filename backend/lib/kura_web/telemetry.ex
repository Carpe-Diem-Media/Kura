defmodule KuraWeb.Telemetry do
  use Supervisor
  import Telemetry.Metrics
  require Logger

  def start_link(arg) do
    Supervisor.start_link(__MODULE__, arg, name: __MODULE__)
  end

  @impl true
  def init(_arg) do
    if Application.get_env(:kura, :operations_logging, false) do
      :telemetry.attach_many(
        __MODULE__,
        [[:phoenix, :router_dispatch, :stop], [:phoenix, :router_dispatch, :exception]],
        &__MODULE__.request/4,
        nil
      )
    end

    children = [
      # Telemetry poller will execute the given period measurements
      # every 10_000ms. Learn more here: https://telemetry-metrics.hexdocs.pm
      {:telemetry_poller, measurements: periodic_measurements(), period: 10_000}
      # Add reporters as children of your supervision tree.
      # {Telemetry.Metrics.ConsoleReporter, metrics: metrics()}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end

  def metrics do
    [
      # Phoenix Metrics
      summary("phoenix.endpoint.start.system_time",
        unit: {:native, :millisecond}
      ),
      summary("phoenix.endpoint.stop.duration",
        unit: {:native, :millisecond}
      ),
      summary("phoenix.router_dispatch.start.system_time",
        tags: [:route],
        unit: {:native, :millisecond}
      ),
      summary("phoenix.router_dispatch.exception.duration",
        tags: [:route],
        unit: {:native, :millisecond}
      ),
      summary("phoenix.router_dispatch.stop.duration",
        tags: [:route],
        unit: {:native, :millisecond}
      ),
      summary("phoenix.socket_connected.duration",
        unit: {:native, :millisecond}
      ),
      sum("phoenix.socket_drain.count"),
      summary("phoenix.channel_joined.duration",
        unit: {:native, :millisecond}
      ),
      summary("phoenix.channel_handled_in.duration",
        tags: [:event],
        unit: {:native, :millisecond}
      ),

      # Database Metrics
      summary("kura.repo.query.total_time",
        unit: {:native, :millisecond},
        description: "The sum of the other measurements"
      ),
      summary("kura.repo.query.decode_time",
        unit: {:native, :millisecond},
        description: "The time spent decoding the data received from the database"
      ),
      summary("kura.repo.query.query_time",
        unit: {:native, :millisecond},
        description: "The time spent executing the query"
      ),
      summary("kura.repo.query.queue_time",
        unit: {:native, :millisecond},
        description: "The time spent waiting for a database connection"
      ),
      summary("kura.repo.query.idle_time",
        unit: {:native, :millisecond},
        description:
          "The time the connection spent waiting before being checked out for the query"
      ),

      # VM Metrics
      summary("vm.memory.total", unit: {:byte, :kilobyte}),
      summary("vm.total_run_queue_lengths.total"),
      summary("vm.total_run_queue_lengths.cpu"),
      summary("vm.total_run_queue_lengths.io")
    ]
  end

  def request(event, %{duration: duration}, %{route: route, conn: conn}, _)
      when route in ["/v1/library", "/v1/files/:id/download"] do
    status = if List.last(event) == :exception, do: 500, else: conn.status
    ms = System.convert_time_unit(duration, :native, :millisecond)
    Logger.info("reader route=#{route} status=#{status} duration_ms=#{ms}")
  end

  def request(_, _, _, _), do: :ok

  defp periodic_measurements do
    if Application.get_env(:kura, :operations_logging, false),
      do: [{__MODULE__, :sync_health, []}],
      else: []
  end

  def sync_health do
    sql = """
    SELECT count(*) FILTER (WHERE status = 'received'),
           count(*) FILTER (WHERE status = 'retryable'),
           count(*) FILTER (WHERE status = 'exhausted'),
           COALESCE(EXTRACT(EPOCH FROM (now() AT TIME ZONE 'UTC' -
             min(inserted_at) FILTER (WHERE status IN ('received', 'retryable'))))::bigint, 0)
    FROM integration_events WHERE status IN ('received', 'retryable', 'exhausted')
    """

    case Kura.Repo.query(sql, [], timeout: 1500, log: false) do
      {:ok, %{rows: [[queued, retries, exhausted, age]]}} ->
        Logger.info(
          "sync queued=#{queued} retryable=#{retries} exhausted=#{exhausted} oldest_pending_s=#{age}"
        )

      _ ->
        Logger.warning("sync health unavailable")
    end
  rescue
    DBConnection.ConnectionError -> Logger.warning("sync health unavailable")
  end
end
