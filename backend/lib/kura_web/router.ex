defmodule KuraWeb.Router do
  use KuraWeb, :router

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/v1", KuraWeb do
    pipe_through :api
    get "/library", ReaderController, :library
    post "/files/:id/download", ReaderController, :download
  end

  scope "/health", KuraWeb do
    pipe_through :api
    get "/live", HealthController, :live
    get "/ready", HealthController, :ready
  end
end
