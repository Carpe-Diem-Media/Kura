defmodule Kura.IdentityTest do
  use KuraWeb.ConnCase, async: true
  alias Kura.Accounts.{Session, User, VerifiedEvent, Wordpress}
  alias AshAuthentication.Jwt

  defp api(path, params) do
    conn =
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> post("/v1/auth/" <> path, Jason.encode!(params))

    assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    assert get_resp_header(conn, "referrer-policy") == ["no-referrer"]
    conn
  end

  defp bearer(token), do: put_req_header(build_conn(), "authorization", "Bearer " <> token)
  defp encode(data), do: Base.url_encode64(data, padding: false)
  defp random, do: encode(:crypto.strong_rand_bytes(32))
  defp actor(action), do: %VerifiedEvent{action: action, source_site: "fixture", wp_user_id: 7841}

  @email "reader@example.invalid"
  defp code(email \\ @email) do
    assert %{} = json_response(api("otp/request", %{email: email}), 202)

    receive do
      {:kura_otp, ^email, otp} -> otp
    after
      100 -> flunk("No test delivery")
    end
  end

  defp login(email \\ @email, opts \\ %{}) do
    api("otp/verify", Map.merge(%{email: email, otp: code(email)}, opts)) |> json_response(200)
  end

  test "native sign-in and signed library work without a store; logout revokes the bearer" do
    otp = code()
    assert [] == Ash.read!(User, authorize?: false)
    params = %{email: " READER@EXAMPLE.INVALID ", otp: otp, status: "disabled", wp_user_id: 1}

    %{"access_token" => token, "account_id" => account, "expires_at" => expires} =
      api("otp/verify", params) |> json_response(200)

    assert {:ok, %{id: ^account, wp_user_id: nil, email: nil}} = Session.authenticate(token)
    assert {:ok, %{"exp" => exp, "iat" => iat}, User} = Jwt.verify(token, User)
    assert expires == exp
    assert exp - iat == 14 * 86400
    assert json_response(api("otp/verify", params), 401)

    assert %{"publications" => []} =
             get(put_req_header(bearer(token), "x-kura-installation", random()), "/v1/library")
             |> json_response(200)

    assert response(post(bearer(token), "/v1/auth/logout"), 204) == ""
    assert json_response(get(bearer(token), "/v1/library"), 401)
  end

  test "resend replaces the previous code and is bounded across case variants" do
    first = code()
    second = code()
    assert json_response(api("otp/verify", %{email: @email, otp: first}), 401)
    assert json_response(api("otp/verify", %{email: @email, otp: second}), 200)
    code()
    assert json_response(api("otp/request", %{email: String.upcase(@email)}), 401)
    refute_received {:kura_otp, _, _}
  end

  test "five failures close a challenge and expired codes cannot activate a reader" do
    otp = code()
    wrong = if otp == "000000", do: "111111", else: "000000"

    for n <- 1..5 do
      assert json_response(api("otp/verify", %{email: @email, otp: wrong}), 401)
      assert [[^n]] = Kura.Repo.query!("SELECT attempts FROM logins").rows
    end

    assert json_response(api("otp/verify", %{email: @email, otp: otp}), 401)
    fresh = code()

    Kura.Repo.query!(
      "UPDATE tokens SET expires_at = now() - interval '1 minute' WHERE purpose = 'otp'"
    )

    assert json_response(api("otp/verify", %{email: @email, otp: fresh}), 401)
    assert [] == Ash.read!(User, authorize?: false)
  end

  test "a throttled new address cannot trigger uncounted mail to the current address" do
    %{"access_token" => token} = login()
    for _ <- 1..3, do: code("full@example.invalid")
    assert json_response(email_api(token, "request", %{email: "full@example.invalid"}), 401)
    refute_received {:kura_otp, _, _}
  end

  test "recovery revokes other sessions only for the verified account" do
    original = login()
    other = login("other@example.invalid")
    recovered = login(@email, %{recover: true})
    assert recovered["account_id"] == original["account_id"]
    assert :error = Session.authenticate(original["access_token"])
    assert {:ok, _} = Session.authenticate(recovered["access_token"])
    assert {:ok, _} = Session.authenticate(other["access_token"])
  end

  defp email_api(token, path, params) do
    bearer(token)
    |> put_req_header("content-type", "application/json")
    |> post("/v1/auth/email/" <> path, Jason.encode!(params))
  end

  test "changing email needs the live bearer and both paired proofs, preserves UUID and revokes old sessions" do
    %{"access_token" => token, "account_id" => id} =
      json_response(claim(@email, %{site: "fixture", user_id: 7}), 200)

    other = login("taken@example.invalid")
    assert json_response(email_api(token, "request", %{email: "TAKEN@example.invalid"}), 401)
    email = "new@example.invalid"
    assert json_response(email_api(token, "request", %{email: email}), 202)
    assert_received {:kura_otp, @email, old}
    assert_received {:kura_otp, ^email, new}
    params = %{email: email, old_otp: old, otp: new}
    assert json_response(api("otp/verify", params), 401)
    assert json_response(email_api(other["access_token"], "verify", params), 401)
    assert json_response(email_api(token, "verify", Map.delete(params, :old_otp)), 401)

    wrong = if new == "000000", do: "111111", else: "000000"
    assert json_response(email_api(token, "verify", %{params | otp: wrong}), 401)
    assert {:ok, _} = Session.authenticate(token)

    assert %{"account_id" => ^id, "access_token" => fresh} =
             json_response(email_api(token, "verify", params), 200)

    assert :error = Session.authenticate(token)
    assert {:ok, %{wp_user_id: 7, email: contact}} = Session.authenticate(fresh)
    assert to_string(contact) == "reader@example.test"
    assert login(email)["account_id"] == id
    refute login()["account_id"] == id
  end

  defp claim(email, response) do
    proof = random()

    Req.Test.expect(Wordpress, fn conn ->
      {:ok, body, conn} = read_body(conn)
      key = Application.fetch_env!(:kura, :identity).key

      assert get_req_header(conn, "x-kura-signature") == [
               encode(:crypto.mac(:hmac, :sha256, key, "redeem." <> body))
             ]

      assert Map.delete(Jason.decode!(body), "time") == %{"code" => proof, "email" => email}

      Req.Test.json(
        conn,
        Map.put_new(response, :account, Kura.TestClaim.account(response.user_id))
      )
    end)

    api("otp/verify", %{email: email, otp: code(email), store_claim: proof})
  end

  test "matching imported contact grants nothing; a verified claim activates only the unbound UUID" do
    imported =
      Ash.create!(User, %{email: @email},
        action: :register_verified,
        actor: actor(:register_verified)
      )

    native = login()
    refute native["account_id"] == imported.id
    response = %{site: "fixture", user_id: imported.wp_user_id}
    assert json_response(claim(@email, response), 401)

    assert json_response(claim("verified@example.invalid", response), 200)["account_id"] ==
             imported.id

    assert json_response(claim("collision@example.invalid", response), 401)
    assert login("verified@example.invalid")["account_id"] == imported.id
  end

  test "claim redemption requires a matching active account snapshot" do
    account = Kura.TestClaim.account(7)

    for {invalid, index} <-
          Enum.with_index([nil, %{account | wp_user_id: 8}, %{account | access: "disabled"}]) do
      assert json_response(
               claim("invalid#{index}@example.invalid", %{
                 site: "fixture",
                 user_id: 7,
                 account: invalid
               }),
               401
             )
    end

    assert Ash.read!(User, authorize?: false) == []
  end

  test "only a valid site and ID can attach an unused store identity to a native reader" do
    native = login()
    assert json_response(claim(@email, %{site: "other", user_id: 7}), 401)

    assert json_response(claim(@email, %{site: "fixture", user_id: 7}), 200)["account_id"] ==
             native["account_id"]

    assert {:ok, %{wp_user_id: 7}} = Session.authenticate(native["access_token"])
    assert json_response(claim("other@example.invalid", %{site: "fixture", user_id: -1}), 401)
  end

  test "expiry, purpose, issuer, audience, stored presence and active user are all mandatory" do
    user = Ash.create!(User, %{}, action: :register_verified, actor: actor(:register_verified))
    claims = %{"kura_issuer" => "kura", "kura_audience" => "reader-api"}

    for {purpose, extra} <- [
          {:offline, %{}},
          {:reader, %{"exp" => System.system_time(:second) - 90}},
          {:reader, %{"kura_issuer" => "other"}},
          {:reader, %{"kura_audience" => "admin"}}
        ] do
      {:ok, token, _} = Jwt.token_for_user(user, Map.merge(claims, extra), purpose: purpose)
      assert json_response(get(bearer(token), "/v1/library"), 401)
    end

    {:ok, token, %{"jti" => jti}} = Jwt.token_for_user(user, claims, purpose: :reader)
    assert json_response(get(bearer(token <> "bad"), "/v1/library"), 401)
    Kura.Repo.query!("DELETE FROM tokens WHERE jti=$1", [jti])
    assert :error = Session.authenticate(token)

    {:ok, %{access_token: valid}} = Kura.TestClaim.claim(7841)

    disabled =
      Ash.update!(user, %{},
        action: :disable,
        actor: %Kura.Accounts.SecurityAction{user_id: user.id, action: :disable}
      )

    assert json_response(get(bearer(valid), "/v1/library"), 401)
    assert json_response(post(bearer(valid), "/v1/files/#{Ecto.UUID.generate()}/download"), 401)

    assert :error = Kura.Accounts.Native.verify(Kura.TestClaim.challenge("owner@example.invalid"))

    Ash.update!(disabled, %{},
      action: :reactivate,
      actor: %Kura.Accounts.SecurityAction{user_id: user.id, action: :reactivate}
    )

    assert :error = Session.authenticate(valid)

    assert {:ok, %{access_token: fresh}} =
             Kura.Accounts.Native.verify(Kura.TestClaim.challenge("owner@example.invalid"))

    assert {:ok, _} = Session.authenticate(fresh)
  end
end
