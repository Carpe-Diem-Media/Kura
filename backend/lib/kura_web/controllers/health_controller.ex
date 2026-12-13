defmodule KuraWeb.HealthController do
  use KuraWeb, :controller

  def live(conn, _params), do: json(conn, %{status: "live"})

  def ready(conn, _params) do
    if database_available?() do
      json(conn, %{status: "ready"})
    else
      conn |> put_status(:service_unavailable) |> json(%{status: "unavailable"})
    end
  end

  defp database_available? do
    match?({:ok, _}, Kura.Repo.query("SELECT 1", [], timeout: 1500, log: false))
  rescue
    DBConnection.ConnectionError -> false
    RuntimeError -> false
  catch
    :exit, _ -> false
  end
end
