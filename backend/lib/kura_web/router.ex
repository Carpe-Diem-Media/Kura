defmodule KuraWeb.Router do
  use KuraWeb, :router

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/health", KuraWeb do
    pipe_through :api
    get "/live", HealthController, :live
    get "/ready", HealthController, :ready
  end
end
