unless Mix.env() == :test, do: raise("DevCore TEST required")
ExUnit.start()
Ecto.Adapters.SQL.Sandbox.mode(Kura.Repo, :manual)

defmodule Kura.WordpressProof do
  use KuraWeb.ConnCase
  alias Kura.Accounts.Wordpress

  defp send_json(port, value), do: Port.command(port, [Jason.encode!(value), "\n"])

  defp receive_json(port) do
    receive do
      {^port, {:data, {:eol, line}}} -> Jason.decode!(line)
      {^port, {:exit_status, _}} -> flunk("WordPress exited early")
    after
      90_000 -> flunk("WordPress timed out")
    end
  end

  @tag timeout: 120_000
  test "store claim produces a verified WordPress identity" do
    email = "reader@example.invalid"

    port =
      Port.open(
        {:spawn_executable, System.find_executable("bash")},
        [:binary, :exit_status, {:line, 8192}, args: [Path.join(__DIR__, "run.sh")]]
      )

    send_json(port, %{key: Application.fetch_env!(:kura, :identity).key})
    %{"code" => code} = receive_json(port)
    assert Regex.match?(~r/\A[A-Za-z0-9_-]{43}\z/, code)

    Req.Test.expect(Wordpress, fn conn ->
      {:ok, body, conn} = read_body(conn)
      [signature] = get_req_header(conn, "x-kura-signature")
      send_json(port, %{body: body, signature: signature})
      Req.Test.json(conn, receive_json(port))
    end)

    params = Kura.TestClaim.challenge(email)

    assert {:ok, %{account_id: id}} =
             Kura.Accounts.Native.verify(Map.put(params, "store_claim", code))

    assert %{wp_user_id: 1, last_security_revision: 3, email: contact} =
             Ash.get!(Kura.Accounts.User, id, authorize?: false)

    assert to_string(contact) == "fixture@example.invalid"

    assert_receive {^port, {:data, {:eol, "WordPress proof passed." <> result}}}, 15_000
    IO.puts(result)

    receive do
      {^port, {:exit_status, status}} -> assert status == 0
    after
      15_000 -> flunk("fixture cleanup timed out")
    end
  end
end
