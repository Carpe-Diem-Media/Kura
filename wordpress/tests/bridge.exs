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

  defp post_json(path, data) do
    build_conn()
    |> put_req_header("content-type", "application/json")
    |> post(path, Jason.encode!(data))
    |> json_response(200)
  end

  @tag timeout: 120_000
  test "Phoenix start through WordPress confirmation and signed redemption to reader library" do
    verifier = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    challenge = Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false)
    %{"state" => state} = post_json("/v1/auth/start", %{challenge: challenge})

    port =
      Port.open(
        {:spawn_executable, System.find_executable("bash")},
        [:binary, :exit_status, {:line, 8192}, args: [Path.join(__DIR__, "run.sh")]]
      )

    send_json(port, %{state: state, key: Application.fetch_env!(:kura, :identity).key})
    %{"callback" => callback} = receive_json(port)

    %URI{scheme: "https", host: "reader.invalid", path: "/login", fragment: fragment} =
      URI.parse(callback)

    %{"state" => ^state, "code" => code} = URI.decode_query(fragment)

    Req.Test.expect(Wordpress, fn conn ->
      {:ok, body, conn} = read_body(conn)
      [signature] = get_req_header(conn, "x-kura-signature")
      send_json(port, %{body: body, signature: signature})
      Req.Test.json(conn, receive_json(port))
    end)

    %{"access_token" => token} =
      post_json("/v1/auth/exchange", %{state: state, code: code, verifier: verifier})

    assert {:ok, %{wp_user_id: 1}} = Kura.Accounts.Session.authenticate(token)
    conn = put_req_header(build_conn(), "authorization", "Bearer " <> token)

    assert %{"publications" => []} =
             json_response(
               get(
                 put_req_header(conn, "x-kura-installation", String.duplicate("a", 43)),
                 "/v1/library"
               ),
               200
             )

    assert_receive {^port, {:data, {:eol, "WordPress proof passed." <> result}}}, 15_000
    IO.puts(result)

    receive do
      {^port, {:exit_status, status}} -> assert status == 0
    after
      15_000 -> flunk("fixture cleanup timed out")
    end
  end
end
