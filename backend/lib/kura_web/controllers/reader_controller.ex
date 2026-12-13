defmodule KuraWeb.ReaderController do
  use KuraWeb, :controller
  alias Kura.Library.Reader

  plug :require_customer

  defp require_customer(conn, _) do
    conn = put_resp_header(conn, "cache-control", "private, no-store")

    case conn.assigns[:current_user] do
      %Kura.Accounts.User{} -> conn
      _ -> conn |> put_status(401) |> json(%{error: "unauthorized"}) |> halt()
    end
  end

  def library(conn, _), do: respond(conn, Reader.snapshot(conn.assigns.current_user))

  def download(conn, _),
    do: respond(conn, Reader.download(conn.assigns.current_user, conn.path_params["id"]))

  defp respond(conn, {:ok, data}), do: json(conn, data)

  defp respond(conn, {:error, :denied}),
    do: conn |> put_status(403) |> json(%{error: "forbidden"})

  defp respond(conn, {:error, :unavailable}),
    do: conn |> put_status(503) |> json(%{error: "unavailable"})
end
