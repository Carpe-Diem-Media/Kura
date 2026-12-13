defmodule KuraWeb.ReaderController do
  use KuraWeb, :controller
  alias Kura.Library.Reader

  def library(conn, _), do: respond(conn, Reader.snapshot(conn.assigns.current_user))

  def download(conn, _),
    do: respond(conn, Reader.download(conn.assigns.current_user, conn.path_params["id"]))

  defp respond(conn, {:ok, data}), do: json(conn, data)

  defp respond(conn, {:error, :denied}),
    do: conn |> put_status(403) |> json(%{error: "forbidden"})

  defp respond(conn, {:error, :unavailable}),
    do: conn |> put_status(503) |> json(%{error: "unavailable"})
end
