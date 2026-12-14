import Config
config :kura, KuraWeb.Endpoint, http: [ip: {127, 0, 0, 1}], code_reloader: true
config :phoenix, :plug_init_mode, :runtime
config :logger, level: :info
config :kura, :development_build, true

config :kura, :otp_delivery, :local
