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

  def available?(login) do
    login.sends < 3 or new_window?(login, DateTime.utc_now())
  end

  defp new_window?(login, now),
    do: is_nil(login.window_start) or DateTime.diff(now, login.window_start) >= 900

  defp limit(%ActionInput{} = input, login) do
    now = DateTime.utc_now()
    fresh = new_window?(login, now)

    if fresh or login.sends < 3 do
      Ash.update!(
        login,
        %{
          sends: if(fresh, do: 1, else: login.sends + 1),
          window_start: if(fresh, do: now, else: login.window_start),
          attempts: 0,
          requested_at: now,
          change_id: input.context[:change_id]
        },
        action: :challenge,
        authorize?: false
      )

      :ok = Kura.Accounts.Token.revoke_all(login)
      input
    else
      deny(input)
    end
  end

  defp limit(%Query{} = query, %{attempts: n}) when n in 1..5, do: query

  defp limit(input, _), do: deny(input)

  defp deny(%ActionInput{} = input), do: ActionInput.add_error(input, "Request unavailable")
  defp deny(%Query{} = query), do: Query.add_error(query, "Code unavailable")
end
