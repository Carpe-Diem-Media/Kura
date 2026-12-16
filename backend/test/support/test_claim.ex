defmodule Kura.TestClaim do
  @moduledoc "Use real OTP actions with only the external store reply stubbed."
  alias Kura.Accounts.{Native, Wordpress}

  def challenge(email) do
    :ok = Native.request(%{"email" => email})

    receive do
      {:kura_otp, ^email, otp} -> %{"email" => email, "otp" => otp}
    after
      500 -> raise "Missing test delivery"
    end
  end

  def account(id, revision \\ 1) do
    %{
      wp_user_id: id,
      email: "reader@example.test",
      display_name: "Reader",
      security_revision: revision,
      access: "active",
      reactivated_at_revision: 0
    }
  end

  def claim(wp_id, params \\ challenge("owner@example.invalid"), revision \\ 1) do
    Req.Test.stub(Wordpress, fn conn ->
      Req.Test.json(conn, %{site: "fixture", user_id: wp_id, account: account(wp_id, revision)})
    end)

    proof = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    Native.verify(Map.put(params, "store_claim", proof))
  end
end
