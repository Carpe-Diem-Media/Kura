defmodule KuraWeb.MappingControllerTest do
  use KuraWeb.ConnCase

  test "only the separately signed staff command can approve, once per base revision" do
    data = %{
      site: "fixture",
      time: System.system_time(:second),
      staff_id: 42,
      command: "replace",
      offer: %{
        wp_product_id: 42,
        wp_variation_id: 0,
        scope_ids: [],
        expected_revision: 0,
        reason: "withdraw"
      }
    }

    key = Application.fetch_env!(:kura, :mapping_key)
    assert request(data, "wrong").status == 401
    assert request(%{data | site: "other"}, key).status == 401
    assert request(%{data | time: 1}, key).status == 401
    assert %{"revision" => 1} = json_response(request(data, key), 200)
    assert request(data, key).status == 409

    receipt = %{
      data
      | command: "confirm",
        offer: Map.delete(%{data.offer | expected_revision: 1}, :reason)
    }

    assert request(receipt, "wrong").status == 401
    assert %{"withdrawal_pending" => false} = json_response(request(receipt, key), 200)

    inspect_data = %{
      data
      | command: "inspect",
        offer: Map.take(data.offer, [:wp_product_id, :wp_variation_id])
    }

    assert %{"revision" => 1, "scope_ids" => [], "options" => _} =
             json_response(request(inspect_data, key), 200)
  end

  defp request(data, key) do
    body = Jason.encode!(data)
    mac = :crypto.mac(:hmac, :sha256, key, body) |> Base.encode16(case: :lower)

    build_conn()
    |> put_req_header("content-type", "application/json")
    |> put_req_header("x-kura-mapping", mac)
    |> post("/v1/staff/offer", body)
  end
end
