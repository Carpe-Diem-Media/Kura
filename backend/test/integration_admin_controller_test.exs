defmodule KuraWeb.IntegrationAdminControllerTest do
  use KuraWeb.ConnCase

  setup do
    previous = Application.get_env(:kura, :operator_key)
    Application.put_env(:kura, :operator_key, String.duplicate("k", 32))

    on_exit(fn ->
      if previous,
        do: Application.put_env(:kura, :operator_key, previous),
        else: Application.delete_env(:kura, :operator_key)
    end)

    :ok
  end

  test "requires a fresh separately authenticated fixture staff assertion" do
    data = %{
      site: "fixture",
      time: System.system_time(:second),
      staff_id: 42,
      command: "status",
      order_id: 123,
      correlation_id: Ecto.UUID.generate()
    }

    assert request(data, "wrong").status == 401
    assert request(%{data | site: "other"}).status == 401
    assert request(%{data | time: 1}).status == 401
    assert request(%{data | staff_id: 0}).status == 401
    assert request(%{data | correlation_id: "bad"}).status == 401
    assert %{"events" => []} = json_response(request(data), 200)
    identity_key = Application.fetch_env!(:kura, :identity).key
    Application.put_env(:kura, :operator_key, identity_key)
    assert request(data, identity_key).status == 401
  end

  test "mutations require a nonblank reason and replay must target the order" do
    data = %{
      site: "fixture",
      time: System.system_time(:second),
      staff_id: 42,
      command: "restore",
      order_id: 123,
      correlation_id: Ecto.UUID.generate(),
      reason: " "
    }

    assert request(data).status == 401

    assert request(
             Map.merge(data, %{
               command: "replay",
               reason: "repair",
               event_id: Ecto.UUID.generate()
             })
           ).status == 409
  end

  test "reconcile and replay persist the operator reason and reuse the correlation" do
    alias Kura.Integrations.{IntegrationEvent, Receipts}

    data = %{
      site: "fixture",
      time: System.system_time(:second),
      staff_id: 42,
      command: "reconcile",
      order_id: 123,
      correlation_id: Ecto.UUID.generate(),
      reason: "missed event"
    }

    %{"event_id" => id} = json_response(request(data), 200)
    assert %{"event_id" => ^id} = json_response(request(data), 200)
    event = Ash.get!(IntegrationEvent, id, authorize?: false)
    assert event.approved_by == "wp:42" and event.operator_reason == "missed event"

    Ash.update!(event, %{attempt_count: 1, last_error_code: "fixture"},
      action: :reject,
      authorize?: false
    )

    replay =
      Map.merge(data, %{
        command: "replay",
        event_id: id,
        correlation_id: Ecto.UUID.generate(),
        reason: "retry"
      })

    %{"event_id" => replay_id} = json_response(request(replay), 200)
    assert %{"event_id" => ^replay_id} = json_response(request(replay), 200)
    copy = Ash.get!(IntegrationEvent, replay_id, authorize?: false)

    assert copy.replay_of_id == id and copy.operator_reason == "retry" and
             copy.approved_by == "wp:42"

    assert Receipts.message(copy)["wp_order_id"] == 123
  end

  defp request(data, key \\ String.duplicate("k", 32)) do
    body = Jason.encode!(data)
    mac = :crypto.mac(:hmac, :sha256, key, body) |> Base.encode16(case: :lower)

    build_conn()
    |> put_req_header("content-type", "application/json")
    |> put_req_header("x-kura-operator", mac)
    |> post("/v1/staff/integration", body)
  end
end
