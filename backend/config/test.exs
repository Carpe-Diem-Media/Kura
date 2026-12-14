import Config
config :kura, Oban, testing: :manual
config :kura, Kura.Repo, pool: Ecto.Adapters.SQL.Sandbox
config :kura, KuraWeb.Endpoint, server: false
config :logger, level: :warning
config :phoenix, :plug_init_mode, :runtime

config :kura, :r2,
  endpoint: "https://00000000000000000000000000000000.r2.cloudflarestorage.com",
  bucket: "fixture",
  access_key_id: "fixture",
  secret_access_key: "synthetic"

config :kura, :r2_http, plug: {Req.Test, Kura.Storage.R2}

config :kura, :snapshot_http, plug: {Req.Test, Kura.Integrations.Snapshot}

config :kura, :otp_delivery, :test
