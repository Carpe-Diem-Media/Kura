defmodule Kura.Integrations.Snapshot do
  # Keep the test-only integration admin gate separate from development delivery.
  if Application.compile_env(:kura, :development_build, false) ||
       Application.compile_env(:kura, :snapshot_http) do
    alias Kura.Integrations.Receipts

    defp options do
      case Application.get_env(:kura, :snapshot_http) ||
             Application.get_env(:kura, :dev_snapshot_http) do
        options when is_list(options) -> options
        _ -> nil
      end
    end

    def enabled?, do: not is_nil(options())

    def fetch(event) do
      case options() do
        nil -> {:error, :authority_unavailable}
        options -> request(event, options)
      end
    end

    defp request(event, options) do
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
        ] ++ options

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
    def enabled?, do: false
    def fetch(_), do: {:error, :authority_unavailable}
  end
end
