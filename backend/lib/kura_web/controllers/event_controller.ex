defmodule KuraWeb.EventController do
  use KuraWeb, :controller
  plug :limit
  defp limit(conn, _), do: KuraWeb.RequestBudget.check(conn, :events)

  alias Kura.Integrations.Receipts

  def receive_event(conn, _) do
    with key when is_binary(key) and byte_size(key) >= 32 <-
           Application.get_env(:kura, :event_key),
         [time] <- get_req_header(conn, "x-kura-time"),
         true <- byte_size(time) == 10,
         {seconds, ""} <- Integer.parse(time),
         true <- abs(System.system_time(:second) - seconds) <= 300,
         [signature] <- get_req_header(conn, "x-kura-signature"),
         {:ok, body, conn} <- read_body(conn, length: 2048, read_timeout: 3000),
         true <- Plug.Crypto.secure_compare(signature, Receipts.sign(key, "event", time, body)) do
      case Receipts.receive_event(body) do
        {:ok, event} ->
          conn
          |> put_status(202)
          |> json(%{
            event_id: event.external_event_id,
            payload_hash: event.payload_hash,
            status: event.status
          })

        {:error, :conflict} ->
          send_resp(conn, 409, "")

        {:error, :invalid} ->
          send_resp(conn, 400, "")

        {:error, _} ->
          send_resp(conn, 503, "")
      end
    else
      {:more, _, _} -> send_resp(conn, 413, "")
      _ -> send_resp(conn, 401, "")
    end
  end
end
