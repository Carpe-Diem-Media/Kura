defmodule Kura.Library.Actor do
  @moduledoc """
  Internal authority for one verified action. Only trusted server code may
  construct this after checking service credentials or operator capabilities.
  """
  @enforce_keys [:kind, :ref, :action, :source_site]
  defstruct @enforce_keys

  use Ash.Policy.SimpleCheck

  def describe(_), do: "verified library actor for the configured site and action"

  def match?(
        %__MODULE__{kind: kind, ref: ref, action: action, source_site: site},
        %{action: %{name: action}},
        opts
      ) do
    kind in opts[:kinds] and is_binary(ref) and String.trim(ref) != "" and
      is_binary(site) and site != "" and site == Application.get_env(:kura, :source_site)
  end

  def match?(_, _, _), do: false
end
