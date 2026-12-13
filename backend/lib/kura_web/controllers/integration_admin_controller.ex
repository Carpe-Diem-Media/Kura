defmodule KuraWeb.IntegrationAdminController do
  use KuraWeb, :controller
  # The commercial and account authorities in this build are synthetic only.
  if Application.compile_env(:kura, :snapshot_http) do
    alias Kura.Integrations.{Corrections, IntegrationEvent, Receipts}
    alias Kura.Library.Actor
    require Ash.Query

    def command(conn, _) do
      with key when is_binary(key) and byte_size(key) >= 32 <-
             Application.get_env(:kura, :operator_key),
           true <- separate_key?(key),
           [signature] <- get_req_header(conn, "x-kura-operator"),
           {:ok, body, conn} <- read_body(conn, length: 4096),
           mac = :crypto.mac(:hmac, :sha256, key, body) |> Base.encode16(case: :lower),
           true <- Plug.Crypto.secure_compare(mac, signature),
           {:ok, data} <- Jason.decode(body),
           %{
             "site" => "fixture",
             "time" => time,
             "staff_id" => staff,
             "command" => command,
             "order_id" => order,
             "correlation_id" => correlation
           } <- data,
           "fixture" <- Application.get_env(:kura, :source_site),
           true <- is_integer(time) and abs(System.system_time(:second) - time) <= 60,
           true <- is_integer(staff) and staff > 0 and is_integer(order) and order > 0,
           {:ok, ^correlation} <- Ecto.UUID.cast(correlation),
           action when not is_nil(action) <-
             %{
               "status" => :read,
               "replay" => :replay,
               "reconcile" => :reconcile,
               "restore" => :restore,
               "correct_owner" => :correct_owner
             }[command],
           true <- action == :read or valid_reason?(data["reason"]) do
        actor = %Actor{
          kind: :operator,
          action: action,
          ref: "wp:#{staff}",
          source_site: "fixture"
        }

        result = execute(action, order, data, actor, correlation)

        case result do
          {:ok, value} -> json(conn, value)
          _ -> conn |> put_status(409) |> json(%{error: "operation_failed"})
        end
      else
        _ -> conn |> put_status(401) |> json(%{error: "unauthorized"})
      end
    end

    defp separate_key?(key) do
      identity = Application.get_env(:kura, :identity, %{})

      other_keys = [
        Application.get_env(:kura, :mapping_key),
        Application.get_env(:kura, :event_key),
        Application.get_env(:kura, :snapshot_key),
        identity[:key]
      ]

      key not in other_keys
    end

    defp valid_reason?(reason),
      do: is_binary(reason) and byte_size(reason) <= 500 and String.trim(reason) != ""

    defp execute(:read, order, _, actor, _) do
      events =
        IntegrationEvent
        |> Ash.Query.filter(source_site == ^actor.source_site and wp_order_id == ^order)
        |> Ash.Query.sort(inserted_at: :desc)
        |> Ash.Query.limit(20)
        |> Ash.read!(actor: actor)

      {:ok,
       %{
         events:
           Enum.map(
             events,
             &Map.take(&1, [
               :id,
               :status,
               :attempt_count,
               :last_error_code,
               :inserted_at,
               :processed_at
             ])
           )
       }}
    end

    defp execute(:replay, order, %{"event_id" => id, "reason" => reason}, actor, correlation) do
      with {:ok, %{wp_order_id: ^order, source_site: "fixture"}} <-
             Ash.get(IntegrationEvent, id, actor: %{actor | action: :read}),
           {:ok, event} <- Receipts.replay(id, actor, reason, correlation) do
        {:ok, %{event_id: event.id}}
      end
    end

    defp execute(:reconcile, order, %{"reason" => reason}, actor, correlation) do
      with {:ok, event} <- Receipts.reconcile(order, actor, reason, correlation),
           do: {:ok, %{event_id: event.id}}
    end

    defp execute(action, order, %{"reason" => reason} = data, actor, correlation)
         when action in [:restore, :correct_owner] do
      case Corrections.run(
             actor.source_site,
             order,
             action,
             actor.ref,
             reason,
             correlation,
             data["item_id"]
           ) do
        :ok -> {:ok, %{status: "completed"}}
        {:ok, receipt} -> {:ok, %{status: "queued", event_id: receipt.id}}
        error -> error
      end
    end

    defp execute(_, _, _, _, _), do: {:error, :invalid}
  else
    def command(conn, _), do: conn |> put_status(404) |> json(%{error: "not_found"})
  end
end
