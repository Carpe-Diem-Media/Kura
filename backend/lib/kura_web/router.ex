defmodule KuraWeb.Router do
  use KuraWeb, :router

  pipeline :api do
    plug :accepts, ["json"]
  end

  pipeline :private do
    plug :private_headers
  end

  defp private_headers(conn, _) do
    conn
    |> put_resp_header("cache-control", "private, no-store")
    |> put_resp_header("referrer-policy", "no-referrer")
  end

  pipeline :reader do
    plug :authenticate
  end

  defp authenticate(conn, _) do
    with ["Bearer " <> token] when byte_size(token) <= 4096 <-
           get_req_header(conn, "authorization"),
         {:ok, user} <- Kura.Accounts.Session.authenticate(token) do
      conn |> assign(:current_user, user) |> assign(:reader_token, token)
    else
      _ -> conn |> put_status(401) |> json(%{error: "unauthorized"}) |> halt()
    end
  end

  scope "/v1/integrations", KuraWeb do
    pipe_through [:private, :api]
    post "/woocommerce/events", EventController, :receive_event
  end

  scope "/v1/staff", KuraWeb do
    pipe_through [:private, :api]
    post "/publications", StaffController, :publications
    post "/entitlements", StaffController, :entitlements
    post "/offer", MappingController, :command
    post "/integration", IntegrationAdminController, :command
  end

  scope "/v1/auth", KuraWeb do
    pipe_through [:private, :api]
    post "/otp/request", AuthController, :request_otp
    post "/otp/verify", AuthController, :verify_otp
  end

  scope "/v1", KuraWeb do
    pipe_through [:private, :api, :reader]
    post "/auth/email/request", AuthController, :request_email
    post "/auth/email/verify", AuthController, :verify_email
    post "/auth/connect", AuthController, :connect
    post "/auth/logout", AuthController, :logout
    get "/library", ReaderController, :library
    post "/files/:id/download", ReaderController, :download
  end

  scope "/health", KuraWeb do
    pipe_through :api
    get "/live", HealthController, :live
    get "/ready", HealthController, :ready
  end
end
