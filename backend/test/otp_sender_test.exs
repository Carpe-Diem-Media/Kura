defmodule Kura.Accounts.OtpSenderTest do
  use KuraWeb.ConnCase, async: false
  alias Kura.Accounts.{ElasticEmail, Login, Native, OtpSender, Session}

  @email "reader@example.invalid"
  @new "new@example.invalid"
  @config %{key: "fixture", recipients: [@email, @new]}

  setup do
    on_exit(fn ->
      Application.put_env(:kura, :otp_delivery, :test)
      Application.delete_env(:kura, ElasticEmail)
    end)

    Req.Test.verify_on_exit!()
    :ok
  end

  defp enable do
    Application.put_env(:kura, :otp_delivery, :elastic_email)
    Application.put_env(:kura, ElasticEmail, @config)
  end

  defp capture(email, response) do
    Req.Test.expect(ElasticEmail, fn conn ->
      assert conn.scheme == :https
      assert conn.host == "api.elasticemail.com"
      assert conn.method == "POST"
      assert conn.request_path == "/v4/emails/transactional"
      assert get_req_header(conn, "x-elasticemail-apikey") == ["fixture"]
      {:ok, body, conn} = read_body(conn)

      assert %{
               "Recipients" => %{"To" => [^email]},
               "Content" => %{
                 "From" => "Kura by Voelgoed <no-reply@voelgoed.co.za>",
                 "Body" => [%{"ContentType" => "PlainText", "Content" => text}]
               }
             } = Jason.decode!(body)

      [code] = Regex.run(~r/^[0-9]{6}$/m, text)
      send(self(), {:captured, email, code})

      case response do
        :accepted -> Req.Test.json(conn, %{TransactionID: Ecto.UUID.generate()})
        :timeout -> Req.Test.transport_error(conn, :timeout)
        :rejected -> send_resp(conn, 403, "rejected")
        :unknown -> send_resp(conn, 200, "invalid")
      end
    end)
  end

  test "production, invalid credentials and unapproved recipients cannot send" do
    refute ElasticEmail.enabled?(:prod)
    enable()
    assert :error = Native.request(%{"email" => "other@example.invalid"})

    for key <- [nil, "", "invalid key"] do
      Application.put_env(:kura, ElasticEmail, %{@config | key: key})
      assert :error = Native.request(%{"email" => @email})
    end

    assert Ash.read!(Login, authorize?: false) == []
  end

  test "accepted mail still requires verification and supersedes earlier codes" do
    enable()
    capture(@email, :accepted)
    assert :ok = Native.request(%{"email" => @email})
    assert_received {:captured, @email, first}
    assert [] == Ash.read!(Kura.Accounts.User, authorize?: false)
    capture(@email, :accepted)
    assert :ok = Native.request(%{"email" => @email})
    assert_received {:captured, @email, latest}
    if first != latest, do: assert(:error == Native.verify(%{"email" => @email, "otp" => first}))
    assert {:ok, _} = Native.verify(%{"email" => @email, "otp" => latest})
  end

  test "rejections and uncertain responses invalidate codes and consume the budget without retry" do
    enable()

    for result <- [:rejected, :timeout, :unknown] do
      capture(@email, result)
      assert :error = Native.request(%{"email" => @email})
      assert_received {:captured, @email, code}
      assert :error = Native.verify(%{"email" => @email, "otp" => code})
    end

    assert :error = Native.request(%{"email" => @email})
    assert [%{sends: 3, requested_at: nil}] = Ash.read!(Login, authorize?: false)
  end

  for failure <- [:first, :second] do
    test "failure on the #{failure} mailbox rolls back the pair and allows a fresh change" do
      assert :ok = Native.request(%{"email" => @email})
      assert_received {:kura_otp, @email, code}
      assert {:ok, %{access_token: token}} = Native.verify(%{"email" => @email, "otp" => code})
      assert {:ok, user} = Session.authenticate(token)
      enable()

      if unquote(failure) == :first do
        capture(@email, :rejected)
      else
        capture(@email, :accepted)
        capture(@new, :timeout)
      end

      assert :error = Native.request_change(user, %{"email" => @new})
      assert_received {:captured, @email, _}
      if unquote(failure) == :second, do: assert_received({:captured, @new, _})
      assert {:ok, _} = Session.authenticate(token)
      rows = Ash.read!(Login, authorize?: false)
      assert Enum.sort(Enum.map(rows, & &1.sends)) == [1, 2]
      assert Enum.all?(rows, &(is_nil(&1.requested_at) and is_nil(&1.change_id)))

      capture(@email, :accepted)
      capture(@new, :accepted)
      assert :ok = Native.request_change(user, %{"email" => @new})
      assert_received {:captured, @email, old}
      assert_received {:captured, @new, new}

      assert {:ok, _} =
               Native.change(user, token, %{"email" => @new, "old_otp" => old, "otp" => new})

      assert :error = Session.authenticate(token)
    end
  end

  test "bilingual email keeps the complete code in the body only" do
    %{subject: subject, body: body} = OtpSender.message("012345")
    assert subject =~ "Kura"
    refute subject =~ "012345"
    assert body =~ "\n012345\n"
    assert body =~ "vyf minute"
    assert body =~ "five minutes"
    refute body =~ "https://"
  end

  test "local delivery stays on the subscribed mailbox topic" do
    Application.put_env(:kura, :otp_delivery, :local)
    email = "local@example.invalid"
    Phoenix.PubSub.subscribe(Kura.PubSub, "mailbox:" <> email)
    assert :ok = OtpSender.send(%{email: email}, "012345", [])
    assert_received {:kura_otp, "012345"}
  end

  test "absent or unknown delivery settings fail closed" do
    Application.delete_env(:kura, :otp_delivery)
    assert_disabled()
    Application.put_env(:kura, :otp_delivery, :unknown)
    assert_disabled()
  end

  defp assert_disabled do
    email = "disabled@example.invalid"
    assert :error = Native.request(%{"email" => email})
    assert {:error, :delivery_disabled} = OtpSender.send(%{email: email}, "012345", [])
    refute_received {:kura_otp, _, _}
  end
end
