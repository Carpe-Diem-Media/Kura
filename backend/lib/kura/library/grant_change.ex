defmodule Kura.Library.GrantChange do
  use Ash.Resource.Change
  alias Ash.Changeset
  alias Kura.Library.{EntitlementChange, PublicationScope}
  require Ash.Query

  def change(changeset, _, %{actor: actor}) do
    changeset
    |> Changeset.before_action(&guard_change(&1, actor))
    |> Changeset.after_action(&audit(&1, &2, actor))
  end

  defp guard_change(%{action_type: :create} = cs, actor) do
    order = Changeset.get_attribute(cs, :wp_order_id)
    item = Changeset.get_attribute(cs, :wp_order_item_id)
    purchase? = cs.action.name == :grant_purchase
    scope = Changeset.get_attribute(cs, :scope_id)
    statuses = if purchase?, do: [:published, :archived], else: [:published]

    eligible =
      Ash.Query.filter(PublicationScope, id == ^scope and publication.status in ^statuses)

    cond do
      purchase? and (is_nil(order) or is_nil(item)) ->
        Changeset.add_error(cs, "order and item required")

      not Ash.exists?(eligible, authorize?: false) ->
        Changeset.add_error(cs, "ineligible scope")

      purchase? ->
        Changeset.force_change_attribute(cs, :source_ref, "order:#{order}:item:#{item}")

      true ->
        cs
    end
    |> check_owner(actor)
  end

  # Compare target values with the locked row. Ash can discard writes that
  # match the caller's stale record if we prepare them before the lock.
  defp guard_change(%{data: grant} = cs, actor) do
    cond do
      grant.source_site != actor.source_site ->
        Changeset.add_error(cs, "wrong site")

      actor.kind == :integration and (grant.source_kind != :purchase or grant.operator_block) ->
        Changeset.add_error(cs, "operator approval required")

      cs.action.name == :correct_owner and grant.user_id == cs.arguments.new_user_id ->
        Changeset.add_error(cs, "owner unchanged")

      cs.action.name == :correct_owner ->
        cs
        |> Changeset.force_change_attribute(:user_id, cs.arguments.new_user_id)
        |> check_owner(actor)

      cs.action.name == :revoke ->
        Changeset.force_change_attribute(cs, :operator_block, actor.kind == :operator)

      cs.action.name == :restore ->
        Changeset.force_change_attributes(cs,
          revoked_at: nil,
          revocation_reason: nil,
          operator_block: false
        )
    end
  end

  defp check_owner(cs, actor) do
    id = Changeset.get_attribute(cs, :user_id)

    manual? = cs.action.name == :grant_manual

    owner =
      Kura.Accounts.User
      |> Ash.Query.filter(
        id == ^id and status == :active and
          (source_site == ^actor.source_site or (^manual? and is_nil(source_site)))
      )
      |> Ash.Query.select([:id])
      |> Ash.Query.lock("FOR SHARE")

    if Ash.read_one!(owner, authorize?: false),
      do: cs,
      else: Changeset.add_error(cs, "invalid owner")
  end

  defp audit(cs, %{__metadata__: %{upsert_skipped: true}} = grant, _) do
    if grant.user_id == Changeset.get_attribute(cs, :user_id),
      do: {:ok, grant},
      else: {:error, "source already assigned"}
  end

  defp audit(cs, grant, actor) do
    old = if cs.action_type == :update, do: cs.data

    attrs = %{
      entitlement_id: grant.id,
      kind: if(old, do: cs.action.name, else: :grant),
      actor_kind: actor.kind,
      actor_ref: actor.ref,
      reason: cs.arguments.reason,
      correlation_ref: cs.arguments.correlation_ref,
      old_user_id: old && old.user_id,
      new_user_id: grant.user_id,
      old_status: old && old.status,
      new_status: grant.status
    }

    with {:ok, _} <-
           Ash.create(EntitlementChange, attrs, action: :record_change, authorize?: false),
         do: {:ok, grant}
  end
end
