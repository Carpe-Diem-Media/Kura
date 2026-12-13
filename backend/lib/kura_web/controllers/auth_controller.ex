defmodule KuraWeb.AuthController do
  use KuraWeb, :controller
  alias Kura.Accounts.{Session, Wordpress}

  def start(conn, _) do
    with {:ok, params, conn} <- body(conn),
         {:ok, data} <- Wordpress.start(params) do
      json(conn, data)
    else
      _ -> deny(conn)
    end
  end

  def exchange(conn, _) do
    with {:ok, params, conn} <- body(conn),
         {:ok, token} <- Wordpress.exchange(params) do
      json(conn, %{access_token: token, token_type: "Bearer"})
    else
      _ -> deny(conn)
    end
  end

  def logout(conn, _) do
    case Session.logout(conn.assigns.reader_token) do
      :ok -> send_resp(conn, 204, "")
      _ -> deny(conn)
    end
  end

  # Only the bounded JSON body participates. Never merge query parameters
  # into the signed transaction or Phoenix's logged controller parameters.
  defp body(conn) do
    with [type] <- get_req_header(conn, "content-type"),
         {:ok, "application", "json", _} <- Plug.Conn.Utils.media_type(type),
         {:ok, bytes, conn} <- read_body(conn, length: 4096),
         {:ok, params} <- Jason.decode(bytes) do
      {:ok, params, conn}
    else
      _ -> :error
    end
  end

  defp deny(conn), do: conn |> put_status(401) |> json(%{error: "unauthorized"})
end
