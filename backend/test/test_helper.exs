# The populated upgrade runs separately on the hosted pre-pivot TEST database.
ExUnit.start(exclude: [:store_upgrade])
Ecto.Adapters.SQL.Sandbox.mode(Kura.Repo, :manual)
