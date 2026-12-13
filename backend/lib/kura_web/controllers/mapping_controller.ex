defmodule KuraWeb.MappingController do
  use KuraWeb, :controller
  alias Kura.Integrations.ProductMapping
  alias Kura.Library.Actor

  def command(conn, _) do
    with key when is_binary(key) and byte_size(key) >= 32 <-
           Application.get_env(:kura, :mapping_key),
         [signature] <- get_req_header(conn, "x-kura-mapping"),
         {:ok, body, conn} <- read_body(conn, length: 65536),
         mac = :crypto.mac(:hmac, :sha256, key, body) |> Base.encode16(case: :lower),
         true <- Plug.Crypto.secure_compare(mac, signature),
         {:ok,
          %{
            "site" => site,
            "time" => time,
            "staff_id" => id,
            "command" => command,
            "offer" => offer
          }} <- Jason.decode(body),
         true <-
           is_binary(site) and site != "" and site == Application.get_env(:kura, :source_site),
         true <- is_integer(time) and abs(System.system_time(:second) - time) <= 60,
         true <- is_integer(id) and id > 0 and is_map(offer),
         action when not is_nil(action) <-
           %{
             "inspect" => :inspect_offer,
             "replace" => :replace_offer,
             "confirm" => :confirm_offer
           }[command] do
      actor = %Actor{kind: :operator, action: action, ref: "wp:#{id}", source_site: site}
      input = Ash.ActionInput.for_action(ProductMapping, action, offer, actor: actor)

      case Ash.run_action(input) do
        {:ok, result} -> json(conn, result)
        {:error, _} -> conn |> put_status(409) |> json(%{error: "reload_offer"})
      end
    else
      _ -> conn |> put_status(401) |> json(%{error: "unauthorized"})
    end
  end
end
