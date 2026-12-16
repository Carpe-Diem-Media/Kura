unless Mix.env() == :test, do: raise("DevCore TEST required")
ExUnit.start()
Ecto.Adapters.SQL.Sandbox.mode(Kura.Repo, :manual)

defmodule Kura.DeliveryProof do
  use KuraWeb.ConnCase
  alias Kura.Integrations.{IntegrationEvent, MappingRevision, Snapshot}
  alias Kura.Repo

  defp read(port) do
    receive do
      {^port, {:data, {:eol, "BRIDGE " <> json}}} ->
        Jason.decode!(json)

      {^port, {:data, {:eol, line}}} ->
        IO.puts(line)
        read(port)

      {^port, {:exit_status, code}} ->
        flunk("Fixture ended early (#{code})")
    after
      90_000 -> flunk("Fixture timeout")
    end
  end

  defp send_json(port, value), do: Port.command(port, [Jason.encode!(value), "\n"])

  @tag timeout: 120_000
  test "an HPOS bundle reaches PostgreSQL grants through both signed routes" do
    port =
      Port.open({:spawn_executable, System.find_executable("bash")}, [
        :binary,
        :exit_status,
        {:line, 16384},
        env: [{~c"KURA_BRIDGE", ~c"1"}],
        args: [Path.join(__DIR__, "run.sh"), "woo"]
      ])

    send_json(port, %{
      event_key: Application.fetch_env!(:kura, :event_key),
      snapshot_key: Application.fetch_env!(:kura, :snapshot_key)
    })

    %{"scopes" => ids, "product" => product} = read(port)
    # Seed the exact synthetic IDs already captured in WooCommerce.
    [[pub]] =
      Repo.query!(
        "INSERT INTO publications (title,status,published_at) VALUES ('Fixture','published',now()) RETURNING id"
      ).rows

    for id <- ids do
      Repo.query!(
        "INSERT INTO publication_scopes (id,publication_id,key,format) VALUES ($1,$2,$3,'pdf')",
        [Ecto.UUID.dump!(id), pub, "scope-" <> id]
      )
    end

    for {revision, scopes} <- [{1, ids}, {2, []}] do
      Ash.create!(
        MappingRevision,
        %{
          source_site: "fixture",
          wp_product_id: product,
          wp_variation_id: 0,
          revision: revision,
          scope_ids: scopes,
          operator: "fixture",
          reason: "fixture"
        },
        action: :record,
        authorize?: false
      )
    end

    # The linked reader predates the first paid order and already knows revision 12.
    assert {:ok, %{account_id: owner}} =
             Kura.TestClaim.claim(1, Kura.TestClaim.challenge("linked@example.invalid"), 12)

    started = System.monotonic_time(:millisecond)
    Port.command(port, "ready\n")
    deliver(port)
    assert [%{id: receipt, status: :applied}] = Ash.read!(IntegrationEvent, authorize?: false)

    assert ids ==
             Enum.sort(
               Enum.map(Ash.read!(Kura.Library.Entitlement, authorize?: false), & &1.scope_id)
             )

    assert length(Ash.read!(Kura.Library.EntitlementChange, authorize?: false)) == 2

    IO.puts(
      "Synthetic order completion through both grants and audit readback: #{System.monotonic_time(:millisecond) - started} ms"
    )

    assert [%{id: ^owner, last_security_revision: 13} = reader] =
             Ash.read!(Kura.Accounts.User, authorize?: false)

    deliver(port)

    assert %{email: contact, display_name: "Changed", last_security_revision: 14} =
             Ash.get!(Kura.Accounts.User, reader.id, authorize?: false)

    assert to_string(contact) == "changed@example.invalid"
    deliver(port)

    assert [%{status: :active, store_disabled: true, last_security_revision: 15}] =
             Ash.read!(Kura.Accounts.User, authorize?: false)

    assert [%{status: :active}, %{status: :active}] =
             Ash.read!(Kura.Library.Entitlement, authorize?: false)

    deliver(port)

    assert [%{status: :revoked}, %{status: :revoked}] =
             Ash.read!(Kura.Library.Entitlement, authorize?: false)

    # The subsequent full refund must not revoke either grant twice.
    deliver(port)
    assert length(Ash.read!(Kura.Library.EntitlementChange, authorize?: false)) == 4

    for revision <- [16, 18] do
      deliver(port)

      assert %{store_disabled: false, last_security_revision: ^revision} =
               Ash.get!(Kura.Accounts.User, reader.id, authorize?: false)
    end

    assert length(Ash.read!(Kura.Library.EntitlementChange, authorize?: false)) == 4
    assert %{status: :applied} = Ash.get!(IntegrationEvent, receipt, authorize?: false)

    assert [%{user_id: ^owner, status: :revoked}, %{user_id: ^owner, status: :revoked}] =
             Ash.read!(Kura.Library.Entitlement, authorize?: false)

    assert_receive {^port, {:exit_status, 0}}, 20_000
  end

  defp deliver(port) do
    %{"body" => body, "headers" => headers} = read(port)

    ack =
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-kura-time", headers["X-Kura-Time"])
      |> put_req_header("x-kura-signature", headers["X-Kura-Signature"])
      |> post("/v1/integrations/woocommerce/events", body)
      |> json_response(202)

    send_json(port, ack)

    Req.Test.expect(Snapshot, fn conn ->
      {:ok, body, conn} = read_body(conn)
      [time] = get_req_header(conn, "x-kura-time")
      [signature] = get_req_header(conn, "x-kura-signature")
      send_json(port, %{body: body, time: time, signature: signature})
      Req.Test.json(conn, read(port))
    end)

    assert %{success: 1} = Oban.drain_queue(queue: :woocommerce)
  end
end
