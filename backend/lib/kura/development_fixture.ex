defmodule Kura.DevelopmentFixture do
  @moduledoc false

  # Called only by the development runtime configuration.
  def settings(get, enabled?) do
    identity = %{
      key: get.("KURA_IDENTITY_KEY"),
      origin: get.("KURA_WP_ORIGIN"),
      callback: get.("KURA_CALLBACK")
    }

    cond do
      enabled? ->
        event = get.("KURA_EVENT_KEY")
        snapshot = get.("KURA_SNAPSHOT_KEY")
        keys = [identity.key, event, snapshot, get.("KURA_MAPPING_KEY")]

        unless get.("WORDPRESS_SITE_ID") == "fixture" and
                 identity.origin == "https://kura-04d-wp.voelgoed.co.za" and
                 identity.callback == "https://kura-04d-link.voelgoed.co.za/login" and
                 Enum.all?(keys, &(is_binary(&1) and byte_size(&1) >= 32)) and
                 Enum.uniq(keys) == keys do
          raise "Invalid KURA_04D fixture configuration"
        end

        [identity: identity, event_key: event, snapshot_key: snapshot, dev_snapshot_http: []]

      identity.callback == "https://reader.invalid/login" ->
        [identity: identity]

      true ->
        []
    end
  end
end
