defmodule KuraWeb.ReaderController do
  use KuraWeb, :controller
  plug :limit when action == :download
  defp limit(conn, _), do: KuraWeb.RequestBudget.check(conn, :downloads)

  alias Kura.Library.Reader

  def library(conn, _),
    do:
      respond(
        conn,
        Kura.Library.Offline.library(
          conn.assigns.current_user,
          get_req_header(conn, "x-kura-installation")
        )
      )

  def download(conn, _),
    do: respond(conn, Reader.download(conn.assigns.current_user, conn.path_params["id"]))

  defp respond(conn, {:ok, data}), do: json(conn, data)

  defp respond(conn, {:error, :invalid_installation}),
    do: conn |> put_status(400) |> json(%{error: "invalid_installation"})

  defp respond(conn, {:error, :denied}),
    do: conn |> put_status(403) |> json(%{error: "forbidden"})

  defp respond(conn, {:error, :unavailable}),
    do: conn |> put_status(503) |> json(%{error: "unavailable"})
end
