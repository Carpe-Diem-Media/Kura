defmodule Kura.Integrations.Snapshot do
  # Only the isolated test build has an approved settlement and security authority.
  if Application.compile_env(:kura, :snapshot_http) do
    alias Kura.Integrations.Receipts

    def fetch(event) do
      time = Integer.to_string(System.system_time(:second))
      body = Jason.encode!(Receipts.message(event))
      key = Application.fetch_env!(:kura, :snapshot_key)

      headers = [
        {"content-type", "application/json"},
        {"x-kura-time", time},
        {"x-kura-signature", Receipts.sign(key, "snapshot", time, body)}
      ]

      origin = Application.fetch_env!(:kura, :identity).origin

      opts =
        [
          body: body,
          headers: headers,
          retry: false,
          redirect: false,
          receive_timeout: 5000,
          connect_options: [timeout: 2000],
          finch: [pool_timeout: 1000, request_timeout: 5000]
        ] ++ Application.fetch_env!(:kura, :snapshot_http)

      case Req.post(origin <> "/wp-json/kura/v1/snapshot", opts) do
        {:ok, %{status: 200, body: %{"complete" => true} = snapshot}} ->
          expected = Map.drop(Receipts.message(event), ["event_id"])

          if Map.take(snapshot, Map.keys(expected)) == expected,
            do: {:ok, snapshot},
            else: {:error, :subject_mismatch}

        _ ->
          {:retry, :snapshot_unavailable}
      end
    end
  else
    def fetch(_), do: {:error, :authority_unavailable}
  end
end
