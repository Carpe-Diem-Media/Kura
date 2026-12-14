defmodule Kura.Storage.R2 do
  @moduledoc false

  def sign(key, now \\ DateTime.utc_now(:second)) do
    config = Application.get_env(:kura, :r2, [])
    presign(config, key, now, :get, Keyword.get(config, :ttl, 900), [])
  end

  def sign_upload(key, size) do
    reader = Application.get_env(:kura, :r2, [])
    writer = Application.get_env(:kura, :r2_upload, [])

    if Enum.all?(
         [reader[:access_key_id], reader[:secret_access_key]],
         &(is_binary(&1) and &1 != "")
       ) and
         writer[:access_key_id] != reader[:access_key_id] and
         writer[:secret_access_key] != reader[:secret_access_key] do
      config = Keyword.take(reader, [:endpoint, :bucket]) ++ writer
      headers = [{"if-none-match", "*"}, {"content-length", Integer.to_string(size)}]
      presign(config, key, DateTime.utc_now(:second), :put, 300, headers)
    else
      {:error, :unavailable}
    end
  end

  defp presign(config, key, now, method, ttl, headers) do
    with %{endpoint: endpoint, bucket: bucket, access_key_id: access, secret_access_key: secret} <-
           Map.new(config),
         true <- Enum.all?([endpoint, bucket, access, secret], &(is_binary(&1) and &1 != "")),
         true <- ttl in 1..900,
         true <-
           Regex.match?(~r/\Ahttps:\/\/[a-f0-9]{32}\.r2\.cloudflarestorage\.com\z/, endpoint),
         true <- Regex.match?(~r/\A[a-z0-9][a-z0-9-]{1,61}[a-z0-9]\z/, bucket),
         false <- Enum.any?(String.split(key, "/"), &(&1 in ["", ".", ".."])) do
      path = URI.encode("/" <> bucket <> "/" <> key, &(&1 == ?/ or URI.char_unreserved?(&1)))

      uri =
        Req.Utils.aws_sigv4_url(
          url: endpoint <> path,
          method: method,
          headers: headers,
          service: :s3,
          region: "auto",
          datetime: now,
          expires: ttl,
          access_key_id: access,
          secret_access_key: secret
        )

      {:ok, %{url: URI.to_string(uri), expires_at: DateTime.add(now, ttl)}}
    else
      _ -> {:error, :unavailable}
    end
  end

  def fetch(key, path, expected) do
    with {:ok, %{url: url}} <- sign(key),
         {:ok, result} <-
           File.open(path, [:write, :binary, :exclusive], fn io ->
             stream(url, io, expected)
           end) do
      result
    else
      _ -> {:error, :unavailable}
    end
  end

  defp stream(url, io, expected) do
    consume = fn chunk, response, count ->
      total = count + byte_size(chunk)

      cond do
        response.status != 200 -> {:halt, :unavailable}
        total > expected -> {:halt, :invalid}
        IO.binwrite(io, chunk) == :ok -> {:cont, total}
        true -> {:halt, :unavailable}
      end
    end

    opts = Application.get_env(:kura, :r2_http, [])

    case Req.stream(
           url,
           0,
           consume,
           [
             raw: true,
             retry: false,
             redirect: false,
             request_timeout: 60_000,
             receive_timeout: 10_000
           ] ++ opts
         ) do
      {:ok, %{status: 200}, ^expected} ->
        :ok

      {:ok, %{status: 200}, count} when is_integer(count) or count == :invalid ->
        {:error, :invalid}

      _ ->
        {:error, :unavailable}
    end
  end
end
