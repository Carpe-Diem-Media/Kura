defmodule Kura.MixProject do
  use Mix.Project

  def project do
    [
      app: :kura,
      version: "0.1.0",
      elixir: "~> 1.18",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      listeners: [Phoenix.CodeReloader],
      consolidate_protocols: Mix.env() != :dev
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {Kura.Application, []},
      extra_applications: [:logger, :runtime_tools]
    ]
  end

  # Specifies which paths to compile per environment.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:req, "0.8.0-rc.0"},
      {:oban, "~> 2.0"},
      {:ash_oban, "~> 0.10"},
      {:ash_state_machine, "~> 0.3"},
      {:picosat_elixir, "~> 0.2"},
      {:ash_authentication, "5.0.0-rc.22"},
      {:sourceror, "~> 1.8", only: [:dev, :test]},
      {:ash_phoenix, "~> 2.0"},
      {:ash_postgres, "~> 2.0"},
      {:ash, "~> 3.0"},
      {:igniter, "~> 0.6", only: [:dev, :test]},
      {:phoenix, "~> 1.8.18"},
      {:phoenix_ecto, "~> 4.5"},
      {:ecto_sql, "~> 3.13"},
      {:postgrex, ">= 0.0.0"},
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.0"},
      {:jason, "~> 1.2"},
      {:bandit, "~> 1.5"}
    ]
  end

  defp aliases do
    [
      setup: ["deps.get", "ash.migrate"],
      "check.static": [
        &require_test!/1,
        "deps.get --check-locked",
        "deps.unlock --check-unused",
        &compile_candidate!/1,
        "format --check-formatted",
        "ash.codegen --check"
      ],
      check: ["check.static", "ash.migrate", "test --no-compile"],
      "check.deep": [
        &require_test!/1,
        "cmd bash ../tools/ci/database.sh empty",
        "check.static",
        "cmd bash ../tools/ci/database.sh lifecycle",
        "test --no-compile"
      ]
    ]
  end

  defp compile_candidate!([]) do
    {us, _} = :timer.tc(fn -> Mix.Task.run("compile", ["--warnings-as-errors"]) end)
    Mix.shell().info("Candidate compilation took #{div(us, 1000)} ms")
  end

  defp require_test!([]) do
    if Mix.env() != :test, do: Mix.raise("Use the Kura TEST profile")
  end
end
