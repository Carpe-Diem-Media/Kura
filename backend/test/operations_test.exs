defmodule KuraWeb.OperationsTest do
  use KuraWeb.ConnCase
  import ExUnit.CaptureLog

  test "request ceilings span mailboxes and ignore forwarded client identities" do
    limits = %{mail: {3, 2}, events: {1, 1}, downloads: {1, 1}}
    Application.put_env(:kura, :request_budgets, limits)
    on_exit(fn -> Application.delete_env(:kura, :request_budgets) end)

    send_code = fn email, peer ->
      %{build_conn() | remote_ip: peer}
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-forwarded-for", "192.0.2.#{email}")
      |> post("/v1/auth/otp/request", Jason.encode!(%{email: "reader#{email}@example.invalid"}))
    end

    assert send_code.(1, {192, 0, 2, 1}).status == 202
    assert send_code.(2, {192, 0, 2, 1}).status == 202
    denied = send_code.(3, {192, 0, 2, 1})
    assert json_response(denied, 429) == %{"error" => "rate_limited"}
    assert [_] = get_resp_header(denied, "retry-after")
    refute_received {:kura_otp, "reader3@example.invalid", _}
    assert send_code.(4, {192, 0, 2, 2}).status == 202
    assert send_code.(5, {192, 0, 2, 3}).status == 429

    assert_receive {:kura_otp, "reader1@example.invalid", otp}

    {:ok, session} =
      Kura.Accounts.Native.verify(%{"email" => "reader1@example.invalid", "otp" => otp})

    reader = fn ->
      put_req_header(build_conn(), "authorization", "Bearer " <> session.access_token)
    end

    request = fn path, payload ->
      reader.()
      |> put_req_header("content-type", "application/json")
      |> post(path, Jason.encode!(payload))
    end

    assert request.("/v1/auth/email/request", %{email: "changed@example.invalid"}).status == 429
    assert request.("/v1/auth/connect", %{action: "start"}).status == 429
    assert request.("/v1/auth/connect", %{action: "cancel"}).status != 429
    assert post(reader.(), "/v1/files/invalid/download").status != 429
    assert post(reader.(), "/v1/files/invalid/download").status == 429
    assert post(build_conn(), "/v1/integrations/woocommerce/events").status == 401
    assert post(build_conn(), "/v1/integrations/woocommerce/events").status == 429
    assert post(reader.(), "/v1/auth/logout").status == 204
  end

  test "operational logs contain only route templates, status, duration and aggregate event counts" do
    previous = Logger.level()
    Logger.configure(level: :info)
    on_exit(fn -> Logger.configure(level: previous) end)
    id = make_ref()

    :ok =
      :telemetry.attach(
        id,
        [:phoenix, :router_dispatch, :stop],
        &KuraWeb.Telemetry.request/4,
        nil
      )

    on_exit(fn -> :telemetry.detach(id) end)

    log =
      capture_log(fn ->
        post(build_conn(), "/v1/files/private-file/download?secret=private-query")
        KuraWeb.Telemetry.sync_health()
      end)

    assert log =~ "route=/v1/files/:id/download status=401 duration_ms="
    assert log =~ "sync queued=0 retryable=0 exhausted=0 oldest_pending_s=0"
    refute log =~ "private-file"
    refute log =~ "private-query"
  end
end
