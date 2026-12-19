defmodule KuraWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :kura

  if code_reloading? do
    plug Phoenix.CodeReloader
    plug AshPhoenix.Plug.CheckCodegenStatus
  end

  plug Plug.RequestId
  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint], log: false

  plug Plug.Head
  plug KuraWeb.Router
end
