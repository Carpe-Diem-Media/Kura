import Config
config :kura, Oban, testing: :manual
config :kura, Kura.Repo, pool: Ecto.Adapters.SQL.Sandbox
config :kura, KuraWeb.Endpoint, server: false
config :logger, level: :warning
config :phoenix, :plug_init_mode, :runtime
