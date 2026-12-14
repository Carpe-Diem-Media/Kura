defmodule Kura.ReceiptTest do
  use KuraWeb.ConnCase
  alias Kura.Integrations.{IntegrationEvent, Receipts, Snapshot, Worker}
  alias Kura.Repo
  alias Kura.Library.Actor

  defp body(order \\ 12),
    do:
      Jason.encode!(%{
        event_id: Ecto.UUID.generate(),
        type: "order.changed",
        source_site: "fixture",
        wp_order_id: order
      })

  defp request(
         raw,
         seconds \\ System.system_time(:second),
         key \\ Application.fetch_env!(:kura, :event_key)
       ) do
    time = Integer.to_string(seconds)

    build_conn()
    |> put_req_header("content-type", "application/json")
    |> put_req_header("x-kura-time", time)
    |> put_req_header("x-kura-signature", Receipts.sign(key, "event", time, raw))
    |> post("/v1/integrations/woocommerce/events", raw)
  end

  defp read(id), do: Ash.get!(IntegrationEvent, id, authorize?: false)

  test "lost ack returns one durable receipt and job, conflicting body cannot mutate either" do
    raw = body()
    ack = json_response(request(raw), 202)
    assert ack["status"] == "received"
    assert ack["payload_hash"] == Base.encode16(:crypto.hash(:sha256, raw), case: :lower)
    assert ^ack = json_response(request(raw, System.system_time(:second) - 1), 202)
    assert request(raw <> " ").status == 409
    assert [event] = Ash.read!(IntegrationEvent, authorize?: false)
    assert event.external_event_id == ack["event_id"]
    assert [%{id: job_id, args: args, max_attempts: 6, queue: "woocommerce"}] = Repo.all(Oban.Job)
    assert job_id == event.job_id and args["event_id"] == event.id
    assert Application.fetch_env!(:kura, Oban)[:queues] == [woocommerce: 2]
  end

  test "validation fails before scheduling" do
    raw = body()
    assert request(raw, 1_000_000_000).status == 401

    assert request(raw, System.system_time(:second), Application.fetch_env!(:kura, :snapshot_key)).status ==
             401

    assert request(String.duplicate("x", 2049)).status == 413

    for bad <- [
          body(0),
          body(1.5),
          String.replace(raw, "fixture", "other"),
          String.replace(raw, "order.changed", "account.changed"),
          String.replace(raw, "{", ~s({"wp_order_id":1,))
        ] do
      assert request(bad).status == 400
    end

    assert [] == Repo.all(Oban.Job)
  end

  test "outage retries roll back order initialization, exhaustion is terminal and replay is linked" do
    Req.Test.stub(Snapshot, fn conn -> Req.Test.json(conn, %{complete: false}) end)
    raw = body()
    {:ok, event} = Receipts.receive_event(raw)
    actor = %Actor{kind: :operator, ref: "support", action: :replay, source_site: "fixture"}

    assert {:error, :denied} =
             Receipts.replay(event.id, actor, "verified repair", Ecto.UUID.generate())

    for n <- 1..6 do
      assert %{failure: failures, success: successes} =
               Oban.drain_queue(queue: :woocommerce, with_scheduled: true)

      assert failures + successes == 1
      assert read(event.id).attempt_count == n
    end

    assert %{
             status: :exhausted,
             last_error_code: "snapshot_unavailable",
             processed_at: %DateTime{}
           } = read(event.id)

    assert [] == Repo.query!("select id from order_syncs").rows
    assert json_response(request(raw), 202)["status"] == "exhausted"
    assert :ok = Worker.repair()

    assert {:error, :denied} =
             Receipts.replay(
               event.id,
               %{actor | kind: :integration},
               "repair",
               Ecto.UUID.generate()
             )

    assert {:ok, replay} =
             Receipts.replay(event.id, actor, "verified repair", Ecto.UUID.generate())

    assert replay.replay_of_id == event.id and replay.external_event_id != event.external_event_id
    assert read(event.id).status == :exhausted
  end

  test "cancelled and discarded jobs consume attempts and repair does not multiply work" do
    {:ok, event} = Receipts.receive_event(body())
    :ok = Oban.cancel_job(event.job_id)
    :ok = Worker.repair()
    replacement = read(event.id)
    refute replacement.job_id == event.job_id
    :ok = Worker.repair()
    assert read(event.id).job_id == replacement.job_id

    Repo.query!("UPDATE oban_jobs SET attempt=3,state='discarded' WHERE id=$1", [
      replacement.job_id
    ])

    :ok = Worker.repair()
    retry = read(event.id)
    assert retry.attempt_count == 3
    assert Repo.get!(Oban.Job, retry.job_id).max_attempts == 3
    Repo.query!("UPDATE oban_jobs SET attempt=3,state='discarded' WHERE id=$1", [retry.job_id])
    :ok = Worker.repair()
    assert %{status: :exhausted, attempt_count: 6} = read(event.id)
    :ok = Worker.repair()
    assert length(Repo.all(Oban.Job)) == 3
  end

  test "Lifeline rescues interrupted work and discards a final crash" do
    for attempt <- [1, 6] do
      {:ok, event} = Receipts.receive_event(body())

      Repo.query!(
        "UPDATE oban_jobs SET state='executing',attempt=$1,attempted_at=now()-interval '5 minutes' WHERE id=$2",
        [attempt, event.job_id]
      )

      assert {:ok, [job]} =
               Oban.Engine.rescue_jobs(Oban.config(), Oban.Job, rescue_after: 120_000)

      :ok = Worker.repair()

      if attempt == 6 do
        assert job.state == "discarded"
        assert read(event.id).status == :exhausted
      else
        assert job.state == "available"
        assert read(event.id).job_id == job.id
      end
    end
  end

  test "known-order repair requires authority and accepts the opted-in development transport" do
    test_options = Application.fetch_env!(:kura, :snapshot_http)

    on_exit(fn ->
      Application.put_env(:kura, :snapshot_http, test_options)
      Application.delete_env(:kura, :dev_snapshot_http)
    end)

    Application.delete_env(:kura, :snapshot_http)

    Repo.query!("""
    INSERT INTO order_syncs (source_site, wp_order_id, last_synced_at)
    VALUES ('fixture', 12, now() - interval '2 days')
    """)

    assert {:error, :authority_unavailable} = Snapshot.fetch(%{})
    assert :ok = Worker.repair()
    assert [] = Repo.all(IntegrationEvent)

    Application.put_env(:kura, :dev_snapshot_http, [])
    assert :ok = Worker.repair()
    assert [%{wp_order_id: 12}] = Repo.all(IntegrationEvent)
  end

  test "bounded order scans resume without multiplying pending jobs or replaying terminal failures" do
    Repo.query!("""
    INSERT INTO order_syncs (source_site, wp_order_id, last_synced_at)
      SELECT 'fixture', n, now() - interval '2 days' FROM generate_series(1,22) AS n
    """)

    {:ok, terminal} = Receipts.receive_event(body(22))

    Ash.update!(terminal, %{attempt_count: 1, last_error_code: "refund_review"},
      action: :reject,
      authorize?: false
    )

    assert :ok = Worker.repair()
    assert 21 == Ash.count!(IntegrationEvent, authorize?: false)
    assert :ok = Worker.repair()
    assert :ok = Worker.repair()
    events = Ash.read!(IntegrationEvent, authorize?: false)
    assert Enum.sort(Enum.map(events, & &1.wp_order_id)) == Enum.to_list(1..22)
    assert read(terminal.id).status == :rejected
    assert length(Repo.all(Oban.Job)) == 22
  end

  test "receipt and scheduled job participate in the same rollback" do
    assert {:error, :abort} =
             Repo.transaction(fn ->
               {:ok, event} = Receipts.receive_event(body())
               assert Repo.get!(Oban.Job, event.job_id).args["event_id"] == event.id
               Repo.rollback(:abort)
             end)

    assert [] == Repo.all(Oban.Job)
    assert [] == Ash.read!(IntegrationEvent, authorize?: false)
  end
end

defmodule Kura.OrderLockTest do
  use ExUnit.Case
  alias Ecto.Adapters.SQL.Sandbox
  alias Kura.Integrations.{Receipts, Snapshot, Worker}
  alias Kura.Repo

  test "same-order workers serialize before the canonical fetch" do
    parent = self()

    run = fn ->
      Task.async(fn ->
        :ok = Sandbox.checkout(Repo)

        raw =
          Jason.encode!(%{
            event_id: Ecto.UUID.generate(),
            type: "order.changed",
            source_site: "fixture",
            wp_order_id: 42
          })

        {:ok, event} = Receipts.receive_event(raw)
        [[pid]] = Repo.query!("SELECT pg_backend_pid()").rows
        send(parent, {:connection, pid})

        Req.Test.stub(Snapshot, fn conn ->
          send(parent, {:fetch, self()})

          receive do
            :release -> Req.Test.json(conn, %{complete: false})
          after
            3000 -> raise "fetch timed out"
          end
        end)

        result =
          Worker.perform(%Oban.Job{id: event.job_id, args: %{"event_id" => event.id}, attempt: 1})

        Sandbox.checkin(Repo)
        result
      end)
    end

    first = run.()
    assert_receive {:connection, one}, 3000
    assert_receive {:fetch, first_pid}, 3000
    second = run.()
    assert_receive {:connection, two}, 3000

    Sandbox.unboxed_run(Repo, fn ->
      wait_for_lock(one, two, System.monotonic_time(:millisecond) + 1500)
    end)

    refute_received {:fetch, _}
    send(first_pid, :release)
    assert_receive {:fetch, second_pid}, 3000
    send(second_pid, :release)
    assert {:error, :snapshot_unavailable} = Task.await(first)
    assert {:error, :snapshot_unavailable} = Task.await(second)
  end

  defp wait_for_lock(one, two, deadline) do
    unless Repo.query!("SELECT $1::int = ANY(pg_blocking_pids($2))", [one, two]).rows == [[true]] do
      assert System.monotonic_time(:millisecond) < deadline
      Process.sleep(10)
      wait_for_lock(one, two, deadline)
    end
  end
end
