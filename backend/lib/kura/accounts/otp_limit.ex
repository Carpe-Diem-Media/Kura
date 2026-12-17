defmodule Kura.Accounts.OtpLimit do
  @moduledoc false
  use Ash.Resource.Preparation
  alias Ash.{ActionInput, Query}

  @impl true
  def supports(_), do: [Query, ActionInput]

  # The caller holds the mailbox row lock throughout each strategy action.
  @impl true
  def prepare(input, _, %{actor: %{__struct__: Kura.Accounts.Login} = login}) do
    if Kura.Repo.in_transaction?() and login.email == input.arguments.email do
      limit(input, login)
    else
      deny(input)
    end
  end

  def prepare(input, _, _), do: deny(input)

  defp new_window?(login, now),
    do: is_nil(login.window_start) or DateTime.diff(now, login.window_start) >= 900

  def charge(login) do
    now = DateTime.utc_now()
    fresh = new_window?(login, now)

    if fresh or login.sends < 3 do
      charged =
        Ash.update!(
          login,
          %{
            sends: if(fresh, do: 1, else: login.sends + 1),
            window_start: if(fresh, do: now, else: login.window_start),
            attempts: 0,
            requested_at: nil,
            change_id: nil
          },
          action: :challenge,
          authorize?: false
        )

      :ok = Kura.Accounts.Token.revoke_all(login)
      charged
    else
      Kura.Repo.rollback(:denied)
    end
  end

  defp limit(%ActionInput{} = input, %{requested_at: nil, sends: n} = login)
       when n in 1..3 do
    Ash.update!(login, %{requested_at: DateTime.utc_now(), change_id: input.context[:change_id]},
      action: :challenge,
      authorize?: false
    )

    input
  end

  defp limit(%Query{} = query, %{attempts: n}) when n in 1..5, do: query

  defp limit(input, _), do: deny(input)

  defp deny(%ActionInput{} = input), do: ActionInput.add_error(input, "Request unavailable")
  defp deny(%Query{} = query), do: Query.add_error(query, "Code unavailable")
end
