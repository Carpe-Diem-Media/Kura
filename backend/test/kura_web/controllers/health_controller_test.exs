defmodule KuraWeb.HealthControllerTest do
  use KuraWeb.ConnCase

  test "only health, identity, integration, staff and reader endpoints are routed", %{
    conn: conn
  } do
    assert Enum.map(Phoenix.Router.routes(KuraWeb.Router), &{&1.verb, &1.path}) ==
             [
               post: "/v1/integrations/woocommerce/events",
               post: "/v1/staff/publications",
               post: "/v1/staff/entitlements",
               post: "/v1/staff/offer",
               post: "/v1/staff/integration",
               post: "/v1/auth/otp/request",
               post: "/v1/auth/otp/verify",
               post: "/v1/auth/email/request",
               post: "/v1/auth/email/verify",
               post: "/v1/auth/connect",
               post: "/v1/auth/logout",
               get: "/v1/library",
               post: "/v1/files/:id/download",
               get: "/health/live",
               get: "/health/ready"
             ]

    assert json_response(get(conn, "/health/ready"), 200) == %{"status" => "ready"}
  end

  test "missing repository affects only readiness", %{conn: conn} do
    previous = Kura.Repo.put_dynamic_repo(:missing_repo)

    try do
      assert json_response(get(conn, "/health/live"), 200) == %{"status" => "live"}
      assert json_response(get(conn, "/health/ready"), 503) == %{"status" => "unavailable"}
    after
      Kura.Repo.put_dynamic_repo(previous)
    end
  end
end
