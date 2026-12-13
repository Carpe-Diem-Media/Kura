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

  defp start do
    verifier = random()
    challenge = encode(:crypto.hash(:sha256, verifier))

    %{"state" => state, "url" => url} =
      api("start", %{challenge: challenge}) |> json_response(200)

    assert URI.parse(url).host == "wp.invalid"
    assert URI.decode_query(URI.parse(url).query)["state"] == state
    %{state: state, verifier: verifier, code: random()}
  end

  test "only authenticated server identity becomes the reader, with no WordPress calls after exchange" do
    params = start()

    Req.Test.expect(Wordpress, fn conn ->
      {:ok, body, conn} = read_body(conn)
      key = Application.fetch_env!(:kura, :identity).key

      assert get_req_header(conn, "x-kura-signature") == [
               encode(:crypto.mac(:hmac, :sha256, key, "redeem." <> body))
             ]

      assert Map.delete(Jason.decode!(body), "time") == Jason.decode!(Jason.encode!(params))
      Req.Test.json(conn, %{site: "fixture", user_id: 7841})
    end)

    %{"access_token" => token, "account_id" => account, "expires_at" => expires} =
      api(
        "exchange",
        Map.merge(params, %{wp_user_id: 1, email: "fake@example.invalid", status: "disabled"})
      )
      |> json_response(200)

    assert {:ok, %{id: ^account, wp_user_id: 7841, email: nil}} = Session.authenticate(token)
    assert {:ok, %{"exp" => exp, "iat" => iat}, User} = Jwt.verify(token, User)
    assert expires == exp
    assert exp - iat == 14 * 86400

    assert %{"publications" => []} =
             get(
               put_req_header(bearer(token), "x-kura-installation", String.duplicate("a", 43)),
               "/v1/library"
             )
             |> json_response(200)

    assert response(post(bearer(token), "/v1/auth/logout"), 204) == ""
    assert json_response(get(bearer(token), "/v1/library"), 401)
  end

  test "reject invalid transactions before redemption and wrong-site or malformed identities" do
    params = start()

    for invalid <- [
          %{params | verifier: random()},
          %{params | state: random()},
          %{params | code: "x"}
        ] do
      assert json_response(api("exchange", invalid), 401)
    end

    for response <- [%{site: "wrong", user_id: 7841}, %{site: "fixture", user_id: -1}] do
      Req.Test.expect(Wordpress, fn conn -> Req.Test.json(conn, response) end)
      assert json_response(api("exchange", params), 401)
    end

    assert json_response(api("start", %{challenge: "plain"}), 401)
  end

  test "expiry, purpose, issuer, audience, stored presence and active user are all mandatory" do
    user = Ash.create!(User, %{}, action: :register_verified, actor: actor(:register_verified))
    claims = %{"kura_issuer" => "fixture", "kura_audience" => "reader-api"}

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
    {:ok, valid} = Session.issue(actor(:register_verified), System.system_time(:microsecond))
    disabled = Ash.update!(user, %{}, action: :disable, actor: actor(:disable))
    assert json_response(get(bearer(valid), "/v1/library"), 401)
    assert json_response(post(bearer(valid), "/v1/files/#{Ecto.UUID.generate()}/download"), 401)

    assert {:error, :denied} =
             Session.issue(actor(:register_verified), System.system_time(:microsecond))

    Ash.update!(disabled, %{}, action: :reactivate, actor: actor(:reactivate))
    assert :error = Session.authenticate(valid)

    assert {:ok, fresh} =
             Session.issue(actor(:register_verified), System.system_time(:microsecond))

    assert {:ok, _} = Session.authenticate(fresh)
  end
end
