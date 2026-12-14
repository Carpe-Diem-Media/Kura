defmodule Kura.FoundationTest do
  use Kura.DataCase

  test "supervision, domain membership and isolated job storage" do
    assert Process.alive?(Process.whereis(Kura.Supervisor))

    assert Enum.sort(Application.fetch_env!(:kura, :ash_domains)) == [
             Kura.Accounts,
             Kura.Integrations,
             Kura.Library
           ]

    assert Enum.sort(Ash.Domain.Info.resources(Kura.Accounts)) == [
             Kura.Accounts.Login,
             Kura.Accounts.Token,
             Kura.Accounts.User
           ]

    assert Enum.sort(Ash.Domain.Info.resources(Kura.Integrations)) == [
             Kura.Integrations.IntegrationEvent,
             Kura.Integrations.MappingRevision,
             Kura.Integrations.OrderSync,
             Kura.Integrations.ProductMapping
           ]

    assert Enum.sort(Ash.Domain.Info.resources(Kura.Library)) == [
             Kura.Library.Entitlement,
             Kura.Library.EntitlementChange,
             Kura.Library.Publication,
             Kura.Library.PublicationFile,
             Kura.Library.PublicationScope
           ]

    assert %Oban.Config{repo: Kura.Repo, testing: :manual} = Oban.config()
    assert [[0]] = Repo.query!("SELECT count(*) FROM oban_jobs").rows

    assert [["kura_test", "kura_test"]] =
             Repo.query!("SELECT current_database(), current_user").rows

    versions =
      Path.wildcard("priv/repo/migrations/*.exs")
      |> Enum.map(fn path ->
        {version, _} = Integer.parse(Path.basename(path))
        [version]
      end)

    assert versions == Repo.query!("SELECT version FROM schema_migrations ORDER BY version").rows
  end
end
