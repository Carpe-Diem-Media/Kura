defmodule Kura.Release do
  @moduledoc "Release operations invoked explicitly by an operator."

  def migrate do
    Application.load(:kura)

    {:ok, _, _} =
      Ecto.Migrator.with_repo(Kura.Repo, fn repo ->
        Ecto.Migrator.run(repo, :up, all: true)
      end)
  end
end
