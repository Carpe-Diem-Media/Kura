defmodule Kura.Accounts.ElasticEmail do
  @moduledoc false
  @environment Application.compile_env!(:kura, :otp_environment)
  @endpoint "https://api.elasticemail.com/v4/emails/transactional"
  @from "Kura by Voelgoed <no-reply@voelgoed.co.za>"

  def enabled?(environment \\ @environment), do: environment in [:dev, :test]

  def allowed?(email) do
    case Application.get_env(:kura, __MODULE__) do
      %{key: key, recipients: recipients} when is_binary(key) and is_list(recipients) ->
        enabled?() and Regex.match?(~r/\A[!-~]+\z/, key) and email in recipients and
          Regex.match?(~r/\A[a-z0-9._+-]+@[a-z0-9.-]+\.[a-z]+\z/, email)

      _ ->
        false
    end
  end

  def deliver(email, message) do
    if allowed?(email) do
      %{key: key} = Application.fetch_env!(:kura, __MODULE__)

      payload = %{
        "Recipients" => %{"To" => [email]},
        "Content" => %{
          "From" => @from,
          "Subject" => message.subject,
          "Body" => [%{"ContentType" => "PlainText", "Content" => message.body}]
        }
      }

      options = [
        headers: [{"X-ElasticEmail-ApiKey", key}],
        json: payload,
        retry: false,
        redirect: false,
        finch: [
          conn_opts: [transport_opts: [timeout: 2_000, verify: :verify_peer]],
          pool_timeout: 1_000
        ],
        receive_timeout: 3_000,
        request_timeout: 5_000,
        decode_body: false
      ]

      case post(options) do
        {:ok, %{status: 200, body: body}} ->
          case Jason.decode(body) do
            {:ok, %{"TransactionID" => id}} when is_binary(id) and id != "" -> :ok
            {:ok, %{"MessageID" => id}} when is_binary(id) and id != "" -> :ok
            _ -> {:error, :indeterminate}
          end

        {:ok, %{status: status}} when status in 400..499 and status != 408 ->
          {:error, :rejected}

        _ ->
          {:error, :indeterminate}
      end
    else
      {:error, :delivery_disabled}
    end
  end

  # Finch raises on pool checkout timeout. Keep exception details out of auth errors.
  defp post(options) do
    Req.post(@endpoint, options ++ http_options())
  rescue
    RuntimeError -> {:error, :indeterminate}
  end

  if @environment == :test do
    defp http_options, do: [plug: {Req.Test, __MODULE__}]
  else
    defp http_options, do: []
  end
end
