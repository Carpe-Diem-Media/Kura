import Config

if config_env() in [:dev, :test] do
  {database, port} =
    if config_env() == :test, do: {"kura_test", "55433"}, else: {"kura_dev", "55432"}

  unless System.get_env("PGHOST") == "127.0.0.1" and System.get_env("PGPORT") == port and
           System.get_env("PGUSER") == database and System.get_env("PGDATABASE") == database do
    raise "Run Mix through the matching Kura DevCore profile"
  end

  config :kura, Kura.Repo,
    hostname: "127.0.0.1",
    port: String.to_integer(port),
    database: database,
    username: database,
    password: System.fetch_env!("PGPASSWORD")
end

if config_env() == :dev do
  # Accept only literal KEY=value entries. Never evaluate shell expressions.
  path = Path.expand("~/.config/kura/.env")

  settings =
    if File.exists?(path) do
      for line <- File.stream!(path),
          [key, value] <- [String.split(String.trim(line), "=", parts: 2)],
          key in [
            "SECRET_KEY_BASE",
            "TOKEN_SIGNING_SECRET",
            "WORDPRESS_SITE_ID",
            "KURA_IDENTITY_KEY",
            "KURA_EVENT_KEY",
            "KURA_SNAPSHOT_KEY",
            "KURA_MAPPING_KEY",
            "KURA_PUBLICATION_KEY",
            "KURA_ENTITLEMENT_KEY",
            "R2_UPLOAD_ACCESS_KEY_ID",
            "R2_UPLOAD_SECRET_ACCESS_KEY",
            "KURA_WP_ORIGIN",
            "KURA_OFFLINE_FIXTURE_SEED",
            "R2_ENDPOINT",
            "R2_BUCKET",
            "R2_ACCESS_KEY_ID",
            "R2_SECRET_ACCESS_KEY"
          ],
          value != "",
          into: %{},
          do: {key, value}
    else
      %{}
    end

  get = fn key -> System.get_env(key) || settings[key] end

  config :kura, :r2,
    endpoint: get.("R2_ENDPOINT"),
    bucket: get.("R2_BUCKET"),
    access_key_id: get.("R2_ACCESS_KEY_ID"),
    secret_access_key: get.("R2_SECRET_ACCESS_KEY"),
    ttl: String.to_integer(System.get_env("R2_URL_TTL_SECONDS", "900"))

  config :kura, :publication_key, get.("KURA_PUBLICATION_KEY")
  config :kura, :entitlement_key, get.("KURA_ENTITLEMENT_KEY")

  config :kura, :r2_upload,
    access_key_id: get.("R2_UPLOAD_ACCESS_KEY_ID"),
    secret_access_key: get.("R2_UPLOAD_SECRET_ACCESS_KEY")

  config :kura, :offline_fixture_seed, get.("KURA_OFFLINE_FIXTURE_SEED")
  config :kura, :mapping_key, get.("KURA_MAPPING_KEY")

  config :kura, Kura.DevelopmentFixture.settings(get, System.get_env("KURA_04D") == "true")

  ephemeral = fn -> Base.encode64(:crypto.strong_rand_bytes(64)) end
  config :kura, KuraWeb.Endpoint, http: [port: String.to_integer(System.get_env("PORT", "4015"))]
  config :kura, KuraWeb.Endpoint, secret_key_base: get.("SECRET_KEY_BASE") || ephemeral.()

  config :kura,
    token_signing_secret: get.("TOKEN_SIGNING_SECRET") || ephemeral.(),
    source_site: get.("WORDPRESS_SITE_ID")
end

if config_env() == :test do
  config :kura, :offline_fixture_seed, Base.encode64(:crypto.strong_rand_bytes(32))
  config :kura, :publication_key, Base.url_encode64(:crypto.strong_rand_bytes(32))
  config :kura, :entitlement_key, Base.url_encode64(:crypto.strong_rand_bytes(32))
  config :kura, :r2_upload, access_key_id: "test-writer", secret_access_key: "test-write-only"
  config :kura, :mapping_key, Base.url_encode64(:crypto.strong_rand_bytes(32))

  config :kura, :identity, %{
    key: Base.url_encode64(:crypto.strong_rand_bytes(32)),
    origin: "https://wp.invalid"
  }

  config :kura, :event_key, Base.encode64(:crypto.strong_rand_bytes(32))
  config :kura, :snapshot_key, Base.encode64(:crypto.strong_rand_bytes(32))
  config :kura, :identity_http, plug: {Req.Test, Kura.Accounts.Wordpress}

  config :kura,
    source_site: "fixture",
    token_signing_secret: Base.encode64(:crypto.strong_rand_bytes(64))

  config :kura, KuraWeb.Endpoint, secret_key_base: Base.encode64(:crypto.strong_rand_bytes(64))
end

if config_env() == :prod do
  budget = fn name, minimum ->
    case Integer.parse(System.fetch_env!(name)) do
      {n, ""} when n >= minimum -> n
      _ -> raise "Expected a per-minute limit of at least #{minimum} for #{name}"
    end
  end

  config :kura, :request_budgets, %{
    mail: {budget.("KURA_MAIL_PER_MINUTE", 2), budget.("KURA_MAIL_PER_PEER", 2)},
    events: {budget.("KURA_EVENTS_PER_MINUTE", 1), budget.("KURA_EVENTS_PER_PEER", 1)},
    downloads: {budget.("KURA_DOWNLOADS_PER_MINUTE", 1), budget.("KURA_DOWNLOADS_PER_PEER", 1)}
  }

  config :kura, :mapping_key, System.get_env("KURA_MAPPING_KEY")

  config :kura, :r2,
    endpoint: System.get_env("R2_ENDPOINT"),
    bucket: System.get_env("R2_BUCKET"),
    access_key_id: System.get_env("R2_ACCESS_KEY_ID"),
    secret_access_key: System.get_env("R2_SECRET_ACCESS_KEY"),
    ttl: String.to_integer(System.get_env("R2_URL_TTL_SECONDS", "900"))

  config :kura, Kura.Repo, url: System.fetch_env!("DATABASE_URL"), ssl: true

  config :kura,
    token_signing_secret: System.fetch_env!("TOKEN_SIGNING_SECRET"),
    source_site: System.get_env("WORDPRESS_SITE_ID")

  config :kura, KuraWeb.Endpoint,
    url: [host: System.fetch_env!("PHX_HOST"), port: 443, scheme: "https"],
    http: [ip: {0, 0, 0, 0}, port: String.to_integer(System.get_env("PORT", "4000"))],
    server: true,
    secret_key_base: System.fetch_env!("SECRET_KEY_BASE")
end
