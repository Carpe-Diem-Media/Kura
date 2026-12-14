defmodule Kura.Accounts.SecurityAction do
  @moduledoc "Internal authority for one account transition, scoped to the Kura UUID."
  @enforce_keys [:user_id, :action]
  defstruct @enforce_keys

  use Ash.Policy.SimpleCheck

  def describe(_), do: "Kura account security action"

  def match?(%__MODULE__{action: action}, %{action: %{name: action}}, _), do: true
  def match?(_, _, _), do: false
end
