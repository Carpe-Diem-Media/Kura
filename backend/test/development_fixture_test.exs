defmodule Kura.DevelopmentFixtureTest do
  use ExUnit.Case, async: true

  @settings %{
    "WORDPRESS_SITE_ID" => "fixture",
    "KURA_WP_ORIGIN" => "https://kura-04d-wp.voelgoed.co.za",
    "KURA_IDENTITY_KEY" => String.duplicate("i", 32),
    "KURA_MAPPING_KEY" => String.duplicate("m", 32),
    "KURA_EVENT_KEY" => String.duplicate("e", 32),
    "KURA_SNAPSHOT_KEY" => String.duplicate("s", 32)
  }

  test "only an explicit opt-in enables the development claim and signed transport" do
    assert Kura.DevelopmentFixture.settings(&@settings[&1], false) == []
    config = Kura.DevelopmentFixture.settings(&@settings[&1], true)
    assert config[:identity].origin == @settings["KURA_WP_ORIGIN"]
    assert config[:event_key] == @settings["KURA_EVENT_KEY"]
    assert config[:snapshot_key] == @settings["KURA_SNAPSHOT_KEY"]
    assert config[:dev_snapshot_http] == []
    refute Keyword.has_key?(config, :snapshot_http)
  end

  test "rejects mismatched origins, site and missing or reused keys" do
    for {name, value} <- [
          {"KURA_WP_ORIGIN", "https://wp.invalid"},
          {"WORDPRESS_SITE_ID", "unrelated"},
          {"KURA_EVENT_KEY", nil},
          {"KURA_SNAPSHOT_KEY", @settings["KURA_EVENT_KEY"]}
        ] do
      settings = Map.put(@settings, name, value)

      assert_raise RuntimeError, "Invalid KURA_04D fixture configuration", fn ->
        Kura.DevelopmentFixture.settings(&settings[&1], true)
      end
    end
  end
end
