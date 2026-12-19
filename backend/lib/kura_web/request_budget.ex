defmodule KuraWeb.RequestBudget do
  @moduledoc "Fixed-minute budgets for a single API instance. Only the direct peer counts as a source."
  use GenServer
  import Plug.Conn

  def start_link(_), do: GenServer.start_link(__MODULE__, %{}, name: __MODULE__)

  def check(conn, kind, cost \\ 1) do
    case Application.get_env(:kura, :request_budgets) do
      nil ->
        conn

      limits ->
        case GenServer.call(__MODULE__, {kind, conn.remote_ip, cost, Map.fetch!(limits, kind)}) do
          :ok ->
            conn

          {:limited, seconds} ->
            conn
            |> put_resp_header("retry-after", Integer.to_string(seconds))
            |> put_status(429)
            |> Phoenix.Controller.json(%{error: "rate_limited"})
            |> halt()
        end
    end
  end

  @impl true
  def init(state), do: {:ok, state}

  @impl true
  def handle_call({kind, peer, cost, {all, per_peer}}, _, state) do
    now = System.monotonic_time(:second)
    counts = if state[:reset] && state.reset > now, do: state, else: %{reset: now + 60}
    total = Map.get(counts, kind, 0) + cost
    source = Map.get(counts, {kind, peer}, 0) + cost

    if total <= all and source <= per_peer do
      {:reply, :ok, counts |> Map.put(kind, total) |> Map.put({kind, peer}, source)}
    else
      {:reply, {:limited, counts.reset - now}, counts}
    end
  end
end
