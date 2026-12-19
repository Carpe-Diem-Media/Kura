defmodule KuraWeb.AuthController do
  use KuraWeb, :controller
  alias Kura.Accounts.{Native, Session}

  def request_otp(conn, _), do: handle(conn, &Native.request/1)
  def verify_otp(conn, _), do: handle(conn, &Native.verify/1)

  def connect(conn, _),
    do: handle(conn, &Native.connect(conn.assigns.current_user, conn.assigns.reader_token, &1))

  def request_email(conn, _),
    do: handle(conn, &Native.request_change(conn.assigns.current_user, &1))

  def verify_email(conn, _),
    do: handle(conn, &Native.change(conn.assigns.current_user, conn.assigns.reader_token, &1))

  defp admit(conn, params) do
    case {action_name(conn), params} do
      {:request_otp, _} -> KuraWeb.RequestBudget.check(conn, :mail)
      {:request_email, _} -> KuraWeb.RequestBudget.check(conn, :mail, 2)
      {:connect, %{"action" => "start"}} -> KuraWeb.RequestBudget.check(conn, :mail)
      _ -> conn
    end
  end

  defp handle(conn, action) do
    with {:ok, params, conn} <- body(conn),
         %{halted: false} = conn <- admit(conn, params) do
      case action.(params) do
        :ok -> conn |> put_status(202) |> json(%{})
        {:ok, session} -> json(conn, session)
        _ -> deny(conn)
      end
    else
      %{halted: true} = limited -> limited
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
  # into the authentication request or Phoenix's logged controller parameters.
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
