defmodule Kura.Accounts.VerifiedEvent do
  @moduledoc """
  Internal actor for one verified WordPress event. Never construct from request parameters.
  The provider verification boundary belongs to KURA-03.
  """
  @enforce_keys [:source_site, :wp_user_id, :action]
  defstruct @enforce_keys

  use Ash.Policy.SimpleCheck

  def describe(_), do: "verified event for this action and configured site"

  def match?(%__MODULE__{source_site: site, action: action}, %{action: %{name: action}}, _) do
    is_binary(site) and site != "" and site == Application.get_env(:kura, :source_site)
  end

  def match?(_, _, _), do: false
end
