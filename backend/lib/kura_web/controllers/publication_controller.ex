defmodule KuraWeb.PublicationController do
  use KuraWeb, :controller
  alias Kura.Library.{Actor, Catalogue}

  def command(conn, _) do
    with key when is_binary(key) and byte_size(key) >= 32 <-
           Application.get_env(:kura, :publication_key),
         true <- separate_key?(key),
         [signature] <- get_req_header(conn, "x-kura-publication"),
         {:ok, body, conn} <- read_body(conn, length: 65_536),
         mac = :crypto.mac(:hmac, :sha256, key, body) |> Base.encode16(case: :lower),
         true <- Plug.Crypto.secure_compare(mac, signature),
         {:ok,
          %{
            "site" => site,
            "time" => time,
            "staff_id" => staff,
            "command" => command,
            "input" => input
          } = data} <- Jason.decode(body),
         true <-
           is_binary(site) and site != "" and site == Application.get_env(:kura, :source_site),
         true <- is_integer(time) and abs(System.system_time(:second) - time) <= 60,
         true <- is_integer(staff) and staff > 0 and is_map(input) do
      actor = %Actor{kind: :operator, action: :read, ref: "wp:#{staff}", source_site: site}

      case Catalogue.run(actor, command, input, data["reason"]) do
        {:ok, result} -> json(conn, result)
        {:error, code} -> conn |> put_status(409) |> json(%{error: code})
      end
    else
      _ -> conn |> put_status(401) |> json(%{error: "unauthorized"})
    end
  end

  defp separate_key?(key) do
    key not in [
      Application.get_env(:kura, :mapping_key),
      Application.get_env(:kura, :operator_key),
      Application.get_env(:kura, :event_key),
      Application.get_env(:kura, :snapshot_key),
      Application.get_env(:kura, :identity, %{})[:key]
    ]
  end
end
