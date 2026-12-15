defmodule Kura.LibraryTest do
  use ExUnit.Case
  alias Kura.Repo
  alias Ecto.Adapters.SQL.Sandbox
  alias Kura.Accounts.{User, VerifiedEvent}

  alias Kura.Library.{
    Actor,
    Publication,
    PublicationScope,
    PublicationFile,
    Entitlement,
    EntitlementChange
  }

  defp actor(action, kind \\ :operator),
    do: %Actor{action: action, kind: kind, ref: "fixture", source_site: "fixture"}

  defp user(id) do
    event = %VerifiedEvent{action: :register_verified, source_site: "fixture", wp_user_id: id}
    Ash.create!(User, %{}, action: :register_verified, actor: event)
  end

  defp update(record, action, attrs \\ %{}, kind \\ :operator),
    do: Ash.update(record, attrs, action: action, actor: actor(action, kind))

  defp upload(scope, version) do
    Ash.create!(
      PublicationFile,
      %{
        scope_id: scope.id,
        version: version,
        object_key: "#{scope.id}/#{version}",
        mime_type: "application/pdf",
        size_bytes: 5_000_000_000
      },
      action: :create_upload,
      actor: actor(:create_upload)
    )
  end

  # Seed a lifecycle state without performing external I/O in the domain tests.
  defp verify(file),
    do: Ash.update(file, %{sha256: String.duplicate("a", 64)}, action: :verify, authorize?: false)

  defp replace(scope, file) do
    Kura.Library.replace_file(scope.id, file.id, "correction", actor: actor(:replace_file))
  end

  defp owned(user), do: Kura.Library.owned_scopes!(actor: user)
  defp evidence, do: %{reason: "verified evidence", correlation_ref: "fixture-1"}

  defp purchase(scope, user, item \\ 1) do
    attrs =
      Map.merge(evidence(), %{
        scope_id: scope.id,
        user_id: user.id,
        wp_order_id: 5_000_000_000,
        wp_order_item_id: item
      })

    Ash.create(Entitlement, attrs,
      action: :grant_purchase,
      actor: actor(:grant_purchase, :integration)
    )
  end

  defp audit, do: Ash.read!(EntitlementChange, actor: actor(:read))

  setup tags do
    if tags[:unboxed] do
      Sandbox.unboxed_run(Repo, &catalogue/0)
    else
      Kura.DataCase.setup_sandbox(tags)
      catalogue()
    end
  end

  defp catalogue do
    draft =
      Ash.create!(Publication, %{title: "Fixture"},
        action: :create_draft,
        actor: actor(:create_draft)
      )

    scope =
      Ash.create!(PublicationScope, %{publication_id: draft.id, key: "book", format: :pdf},
        action: :create_scope,
        actor: actor(:create_scope)
      )

    %{draft: draft, scope: scope}
  end

  defp publish(%{scope: scope, draft: draft}) do
    {:ok, file} = verify(upload(scope, 1))
    {:ok, current} = update(file, :release)
    {:ok, published} = update(draft, :publish)
    %{current: current, published: published}
  end

  test "only verified versions can be released, and failed replacement rolls back", ctx do
    assert {:error, _} = update(ctx.draft, :publish)
    assert {:error, _} = purchase(ctx.scope, user(1))
    %{current: current, published: published} = publish(ctx)
    pending = upload(ctx.scope, 2)
    assert {:error, _} = replace(ctx.scope, pending)
    assert Ash.get!(PublicationFile, current.id, actor: actor(:read)).status == :available
    assert {:ok, verified} = verify(pending)
    assert {:ok, %{status: :available}} = replace(ctx.scope, verified)
    retired = Ash.get!(PublicationFile, current.id, actor: actor(:read))
    assert retired.status == :retired and retired.retirement_reason == "correction"
    assert {:error, _} = update(retired, :release)
    assert {:ok, archived} = update(published, :archive)
    assert {:ok, %{status: :published}} = update(archived, :republish)
  end

  test "rejected uploads are terminal and identity is immutable", %{scope: scope} do
    file = upload(scope, 1)
    assert {:error, _} = Ash.update(file, %{sha256: "wrong"}, action: :verify, authorize?: false)
    assert {:error, _} = update(file, :verify, %{sha256: String.duplicate("a", 64)}, :system)
    assert {:ok, rejected} = update(file, :reject, %{}, :system)
    assert {:error, _} = verify(rejected)
    assert {:error, _} = verify(file)

    for resource <- [PublicationScope, EntitlementChange] do
      refute Enum.any?(Ash.Resource.Info.actions(resource), &(&1.type in [:update, :destroy]))
    end

    assert {:error, _} =
             Ash.update(upload(scope, 2), %{sha256: String.duplicate("a", 64), version: 9},
               action: :verify,
               authorize?: false
             )
  end

  test "the database rejects a second current version", ctx do
    publish(ctx)
    {:ok, verified} = verify(upload(ctx.scope, 2))
    assert {:error, error} = update(verified, :release)

    assert Exception.message(error) =~ "one_available_file" or
             Exception.message(error) =~ "already been taken"
  end

  @tag :unboxed
  test "two transactions granting one purchase return one grant and write one audit", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      a = user(:rand.uniform(9_223_372_036_854_775_807))
      scope = Ecto.UUID.dump!(ctx.scope.id)

      on_exit(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.query!(
            "DELETE FROM entitlement_changes WHERE entitlement_id IN (SELECT id FROM entitlements WHERE scope_id = $1)",
            [scope]
          )

          Repo.query!("DELETE FROM entitlements WHERE scope_id = $1", [scope])
          Repo.query!("DELETE FROM publication_files WHERE scope_id = $1", [scope])
          Repo.query!("DELETE FROM publication_scopes WHERE id = $1", [scope])
          Repo.query!("DELETE FROM publications WHERE id = $1", [Ecto.UUID.dump!(ctx.draft.id)])
          Repo.query!("DELETE FROM users WHERE id = $1", [Ecto.UUID.dump!(a.id)])
        end)
      end)

      publish(ctx)

      tasks =
        for _ <- 1..2 do
          Task.async(fn -> Sandbox.unboxed_run(Repo, fn -> purchase(ctx.scope, a) end) end)
        end

      assert [{:ok, %{id: id}}, {:ok, %{id: id}}] = Task.await_many(tasks)

      assert [[1]] =
               Repo.query!("SELECT count(*) FROM entitlement_changes WHERE entitlement_id = $1", [
                 Ecto.UUID.dump!(id)
               ]).rows
    end)
  end

  describe "published rights" do
    setup :publish

    test "manual grants reach a native reader without claiming store ownership", %{
      scope: scope,
      current: file
    } do
      email = "manual@example.invalid"
      Kura.Accounts.Native.request(%{"email" => email})
      assert_receive {:kura_otp, ^email, code}

      assert {:ok, %{access_token: token}} =
               Kura.Accounts.Native.verify(%{"email" => email, "otp" => code})

      assert {:ok, %User{source_site: nil} = reader} = Kura.Accounts.Session.authenticate(token)

      attrs =
        Map.merge(evidence(), %{scope_id: scope.id, user_id: reader.id, source_ref: "native-gift"})

      assert {:error, _} = purchase(scope, reader)

      assert {:ok, grant} =
               Ash.create(Entitlement, attrs, action: :grant_manual, actor: actor(:grant_manual))

      assert grant.source_site == "fixture"
      assert [change] = audit()

      assert {change.entitlement_id, change.new_user_id, change.reason} ==
               {grant.id, reader.id, attrs.reason}

      assert [%{id: id}] = owned(reader)
      assert id == scope.id
      assert {:ok, %{id: file_id}} = Kura.Library.authorize_download(file.id, actor: reader)
      assert file_id == file.id
      assert {:error, :denied} = Kura.Library.Reader.download(user(2), file.id)
    end

    test "correction uses the locked owner even when the requested owner matches the stale record",
         %{scope: scope} do
      a = user(1)
      b = user(2)
      {:ok, original} = purchase(scope, a)

      for {from, to, ref} <- [{a, b, "to-b"}, {b, a, "back-to-a"}] do
        assert {:ok, corrected} =
                 Kura.Library.correct_owner(original, to.id, "verified transfer", ref,
                   actor: actor(:correct_owner)
                 )

        assert corrected.user_id == to.id
        assert Ash.get!(Entitlement, original.id, actor: actor(:read)).user_id == to.id
        assert [] = owned(from)
        assert [%{id: id}] = owned(to)
        assert id == scope.id
        assert [change] = Enum.filter(audit(), &(&1.correlation_ref == ref))

        assert {change.kind, change.old_user_id, change.new_user_id} ==
                 {:correct_owner, from.id, to.id}
      end
    end

    test "only an operator can restore a block added since the supplied revocation", %{
      scope: scope
    } do
      {:ok, grant} = purchase(scope, user(1))
      {:ok, stale} = update(grant, :revoke, evidence(), :integration)
      {:ok, active} = update(stale, :restore, evidence(), :integration)
      {:ok, blocked} = update(active, :revoke, evidence())
      assert blocked.operator_block
      assert {:error, _} = update(stale, :restore, evidence(), :integration)
      assert Ash.get!(Entitlement, grant.id, actor: actor(:read)).operator_block
      assert {:ok, restored} = update(stale, :restore, evidence())
      assert restored.status == :active
      refute restored.operator_block
      assert is_nil(restored.revoked_at) and is_nil(restored.revocation_reason)
      assert Ash.get!(Entitlement, grant.id, actor: actor(:read)).status == :active
    end

    test "a rejected audit insert rolls back the entitlement update", %{scope: scope} do
      {:ok, grant} = purchase(scope, user(1))
      # The sandbox rolls this constraint back with the test.
      Repo.query!(
        "ALTER TABLE entitlement_changes ADD CONSTRAINT reject_test_revoke CHECK (kind <> 'revoke') NOT VALID"
      )

      assert {:error, error} = update(grant, :revoke, evidence())
      assert Exception.message(error) =~ "reject_test_revoke"
      assert Ash.get!(Entitlement, grant.id, actor: actor(:read)).status == :active
      assert [%{kind: :grant}] = audit()
    end

    test "manual and free sources are independent and an aborted change rolls back its audit", %{
      scope: scope
    } do
      a = user(1)
      attrs = Map.merge(evidence(), %{scope_id: scope.id, user_id: a.id, source_ref: "gift"})
      manual = Ash.create!(Entitlement, attrs, action: :grant_manual, actor: actor(:grant_manual))
      Ash.create!(Entitlement, attrs, action: :grant_free, actor: actor(:grant_free, :system))
      assert {:error, _} = update(manual, :revoke, evidence(), :integration)

      changeset =
        manual
        |> Ash.Changeset.for_update(:revoke, evidence(), actor: actor(:revoke))
        |> Ash.Changeset.after_action(fn _, _ ->
          assert length(audit()) == 3
          {:error, "abort after audit"}
        end)

      assert {:error, _} = Ash.update(changeset)
      assert length(audit()) == 2
      assert Ash.get!(Entitlement, manual.id, actor: actor(:read)).status == :active
    end

    test "duplicate purchase is a no-op, independent grants survive refund and archive", ctx do
      a = user(1)
      b = user(2)
      assert {:ok, first} = purchase(ctx.scope, a)
      assert first.source_ref == "order:5000000000:item:1"
      assert {:ok, duplicate} = purchase(ctx.scope, a)
      assert first.id == duplicate.id
      assert {:error, _} = purchase(ctx.scope, b)
      assert [entry] = audit()

      forged =
        Map.take(entry, [
          :entitlement_id,
          :new_user_id,
          :new_status,
          :kind,
          :actor_kind,
          :actor_ref,
          :correlation_ref,
          :reason
        ])

      assert {:error, %Ash.Error.Forbidden{}} =
               Ash.create(EntitlementChange, forged,
                 action: :record_change,
                 actor: actor(:record_change)
               )

      assert {:ok, _} = update(ctx.published, :archive)
      assert {:ok, second} = purchase(ctx.scope, a, 2)
      assert [_] = owned(a)
      assert [] = owned(b)
      assert {:ok, revoked} = update(first, :revoke, evidence(), :integration)
      assert [_] = owned(a)
      assert {:ok, _} = update(second, :revoke, evidence(), :integration)
      assert [] = owned(a)
      assert {:ok, %{status: :revoked}} = purchase(ctx.scope, a)
      assert {:ok, _} = update(revoked, :restore, evidence(), :integration)
      assert [_] = owned(a)
      assert length(audit()) == 5
    end

    test "operator block survives replay and audited owner correction", %{scope: scope} do
      a = user(1)
      b = user(2)
      {:ok, grant} = purchase(scope, a)
      assert {:ok, blocked} = update(grant, :revoke, evidence())
      assert blocked.operator_block
      assert {:error, _} = update(grant, :revoke, evidence(), :integration)
      assert {:error, _} = update(blocked, :restore, evidence(), :integration)
      assert {:ok, %{operator_block: true}} = purchase(scope, a)

      assert {:ok, moved} =
               Kura.Library.correct_owner(blocked, b.id, "verified transfer", "fixture-2",
                 actor: actor(:correct_owner)
               )

      assert moved.operator_block
      assert {:ok, _} = update(moved, :restore, evidence())
      assert [] = owned(a)
      assert [_] = owned(b)
      correction = Enum.find(audit(), &(&1.kind == :correct_owner))

      assert {correction.old_user_id, correction.new_user_id, correction.old_status,
              correction.new_status} == {a.id, b.id, :revoked, :revoked}
    end

    test "unknown actors and other customers have no authority, disabled accounts lose access", %{
      scope: scope
    } do
      a = user(1)
      {:ok, grant} = purchase(scope, a)

      for actor <- [nil, %{id: a.id}, user(2)] do
        assert {:error, _} = Ash.update(grant, evidence(), action: :revoke, actor: actor)

        assert {:ok, []} = Ash.read(Entitlement, actor: actor)
        assert {:ok, []} = Ash.read(PublicationFile, actor: actor)
      end

      assert {:ok, []} = Ash.read(PublicationScope, action: :owned, actor: %{id: a.id})
      assert [_] = owned(a)
      event = %Kura.Accounts.SecurityAction{user_id: a.id, action: :disable}
      Ash.update!(a, %{}, action: :disable, actor: event)
      assert [] = owned(a)
    end
  end

  alias Kura.Library.Reader
  import Phoenix.ConnTest
  import Plug.Conn, only: [put_req_header: 3, get_resp_header: 2]
  @endpoint KuraWeb.Endpoint
  defp staff(command, input, extra \\ %{}, setting \\ :entitlement_key) do
    body =
      Jason.encode!(
        Map.merge(
          %{
            site: "fixture",
            staff_id: 17,
            time: System.system_time(:second),
            command: command,
            input: input,
            reason: "Support case 42"
          },
          extra
        )
      )

    mac =
      :crypto.mac(:hmac, :sha256, Application.fetch_env!(:kura, setting), body)
      |> Base.encode16(case: :lower)

    build_conn()
    |> put_req_header("content-type", "application/json")
    |> put_req_header("x-kura-entitlement", mac)
    |> post("/v1/staff/entitlements", body)
  end

  test "staff lookup requires a bound login or exact site reader", ctx do
    login =
      Ash.create!(Kura.Accounts.Login, %{email: "reader@example.invalid"},
        action: :reserve,
        authorize?: false
      )

    foreign =
      Ash.create!(User, %{},
        action: :register_verified,
        authorize?: false,
        actor: %{source_site: "other", wp_user_id: 87}
      )

    store = user(88)

    Ash.update!(store, %{email: "contact@example.invalid"},
      action: :sync_profile,
      authorize?: false
    )

    for value <- [
          foreign.id,
          to_string(login.email),
          "contact@example.invalid",
          "invalid",
          Ecto.UUID.generate()
        ] do
      assert json_response(staff("lookup", %{identity: value}), 409)["error"] == "not_found"
    end

    assert %{"store_id" => 88, "email" => nil} =
             json_response(staff("lookup", %{identity: store.id}), 200)

    Ash.update!(login, %{user_id: store.id}, action: :bind, authorize?: false)

    assert %{"store_id" => 88, "email" => "reader@example.invalid"} =
             json_response(staff("lookup", %{identity: "READER@example.invalid"}), 200)

    input = %{reader: store.id, target: ctx.scope.id, operation: Ecto.UUID.generate()}

    for key <- [:publication_key, :event_key, :mapping_key] do
      assert staff("grant", input, %{}, key).status == 401
    end

    for extra <- [%{site: "other"}, %{staff_id: 0}, %{time: 1}] do
      assert staff("grant", input, extra).status == 401
    end

    assert post(reader(store), "/v1/staff/entitlements", %{}).status == 401
    assert staff("grant", input).status == 409
    publish(ctx)
    assert staff("grant", input, %{reason: " "}).status == 409
    assert staff("grant", %{input | reader: foreign.id}).status == 409
    assert staff("grant", input).status == 200

    assert %{"email" => "reader@example.invalid", "grants" => [%{"source_kind" => "manual"}]} =
             json_response(staff("lookup", %{identity: store.id}), 200)
  end

  test "staff cannot grant a published scope to a disabled native reader", ctx do
    publish(ctx)
    native = Ash.create!(User, %{}, action: :activate, authorize?: false)
    event = %Kura.Accounts.SecurityAction{user_id: native.id, action: :disable}
    Ash.update!(native, %{}, action: :disable, actor: event)

    input = %{reader: native.id, target: ctx.scope.id, operation: Ecto.UUID.generate()}
    assert staff("grant", input).status == 409
    assert Ash.read!(Entitlement, actor: actor(:read)) == []
    assert audit() == []
  end

  test "staff grant retry, independent access and final download denial", ctx do
    %{current: file} = publish(ctx)
    native = Ash.create!(User, %{}, action: :activate, authorize?: false)

    login =
      Ash.create!(Kura.Accounts.Login, %{email: "native@example.invalid"},
        action: :reserve,
        authorize?: false
      )

    Ash.update!(login, %{user_id: native.id}, action: :bind, authorize?: false)
    lookup = fn -> json_response(staff("lookup", %{identity: "native@example.invalid"}), 200) end
    assert %{"store_id" => nil, "scopes" => [%{"title" => "Fixture"}]} = lookup.()
    input = %{reader: native.id, target: ctx.scope.id, operation: Ecto.UUID.generate()}
    assert %{"id" => first} = json_response(staff("grant", input), 200)
    assert %{"id" => ^first} = json_response(staff("grant", input), 200)
    assert [%{actor_ref: "wp:17", reason: "Support case 42", entitlement_id: ^first}] = audit()

    %{"id" => second} =
      json_response(staff("grant", %{input | operation: Ecto.UUID.generate()}), 200)

    revoke = %{input | target: first, operation: Ecto.UUID.generate()}
    assert staff("revoke", %{revoke | reader: user(22).id}).status == 409
    assert staff("revoke", revoke, %{reason: ""}).status == 409
    assert staff("revoke", revoke).status == 200
    assert staff("restore", revoke).status == 409

    assert %{
             "grants" => [
               _,
               %{
                 "id" => ^first,
                 "effective" => true,
                 "operator_block" => true,
                 "history" => [%{"kind" => "revoke"}, _]
               }
             ]
           } = lookup.()

    assert {:ok, _} = Kura.Library.authorize_download(file.id, actor: native)

    assert staff("revoke", %{revoke | target: second, operation: Ecto.UUID.generate()}).status ==
             200

    assert Enum.all?(lookup.()["grants"], &(&1["effective"] == false))
    assert {:error, :denied} = Reader.download(native, file.id)
  end

  defp reader(user) do
    {:ok, token, _} =
      AshAuthentication.Jwt.token_for_user(
        user,
        %{"kura_issuer" => "kura", "kura_audience" => "reader-api"},
        purpose: :reader
      )

    put_req_header(build_conn(), "authorization", "Bearer " <> token)
  end

  defp new_scope(draft, format) do
    Ash.create!(
      PublicationScope,
      %{publication_id: draft.id, key: Atom.to_string(format), format: format},
      action: :create_scope,
      actor: actor(:create_scope)
    )
  end

  test "complete library groups independent rights, preserves archive and isolates empty libraries",
       ctx do
    %{published: publication, current: current} = publish(ctx)
    a = user(1)
    b = user(2)
    audio = new_scope(publication, :mp3)
    hidden = new_scope(publication, :epub)
    {:ok, first} = purchase(ctx.scope, a)
    {:ok, _} = purchase(ctx.scope, a, 2)
    {:ok, _} = purchase(audio, a, 3)
    {:ok, _} = update(publication, :archive)

    conn =
      get(
        put_req_header(reader(a), "x-kura-installation", String.duplicate("a", 43)),
        "/v1/library"
      )

    assert get_resp_header(conn, "cache-control") == ["private, no-store"]

    assert %{
             "complete" => true,
             "publications" => [%{"status" => "archived", "scopes" => scopes}]
           } = json_response(conn, 200)

    {proof, catalogue} = Map.pop!(json_response(conn, 200), "offline_authorization")
    payload = Base.decode64!(proof["payload"])
    seed = Application.fetch_env!(:kura, :offline_fixture_seed) |> Base.decode64!()
    {public, _} = :crypto.generate_key(:eddsa, :ed25519, seed)

    assert :crypto.verify(:eddsa, :none, payload, Base.decode64!(proof["signature"]), [
             public,
             :ed25519
           ])

    assert %{"catalogue" => ^catalogue, "sub" => account, "installation" => installation} =
             Jason.decode!(payload)

    assert account == a.id
    assert installation == String.duplicate("a", 43)
    assert length(scopes) == 2

    assert Enum.any?(
             scopes,
             &(&1["id"] == audio.id and &1["availability"] == "unavailable" and is_nil(&1["file"]))
           )

    assert Enum.any?(scopes, &(get_in(&1, ["file", "id"]) == current.id))

    for private <- [
          hidden.id,
          current.object_key,
          "wp_order",
          "object_key",
          "X-Amz",
          "source_ref"
        ],
        do: refute(conn.resp_body =~ private)

    assert {:ok, %{complete: true, publications: []}} = Reader.snapshot(b)
    assert {:error, :denied} = Reader.snapshot(%{b | id: Ecto.UUID.generate()})
    {:ok, _} = update(first, :revoke, evidence(), :integration)
    assert {:ok, %{publications: [%{scopes: [_, _]}]}} = Reader.snapshot(a)
    {:ok, _} = update(current, :retire, %{retirement_reason: "withdrawn"})
    assert {:ok, %{publications: [%{scopes: scopes}]}} = Reader.snapshot(a)
    assert Enum.all?(scopes, &(&1.availability == :unavailable))
  end

  test "download checks persisted owner, grant and exact released version", ctx do
    %{current: current} = publish(ctx)
    a = user(1)
    {:ok, grant} = purchase(ctx.scope, a)
    path = "/v1/files/#{current.id}/download"

    for conn <- [
          get(build_conn(), "/v1/library?user_id=#{a.id}"),
          post(build_conn(), path <> "?actor=#{a.id}")
        ] do
      assert json_response(conn, 401)
      assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    end

    assert json_response(post(reader(user(2)), path), 403)
    assert {:error, :denied} = Reader.download(nil, current.id)
    assert {:error, :denied} = Reader.download(a, Ecto.UUID.generate())
    pending = upload(ctx.scope, 2)
    assert {:error, :denied} = Reader.download(a, pending.id)
    {:ok, verified} = verify(pending)
    assert {:error, :denied} = Reader.download(a, verified.id)
    {:ok, rejected} = update(upload(ctx.scope, 3), :reject, %{}, :system)
    assert {:error, :denied} = Reader.download(a, rejected.id)
    conn = post(reader(a), path)
    assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    body = json_response(conn, 200)
    refute Map.has_key?(body, "id")
    assert body["file_id"] == current.id and body["size_bytes"] == current.size_bytes
    assert body["sha256"] == current.sha256 and body["version"] == 1
    refute Map.has_key?(body, "object_key")
    uri = URI.parse(body["url"])
    assert uri.scheme == "https" and uri.path == "/fixture/" <> current.object_key
    assert URI.decode_query(uri.query)["X-Amz-Expires"] == "900"
    {:ok, _} = replace(ctx.scope, verified)
    assert {:error, :denied} = Reader.download(a, current.id)
    {:ok, _} = update(grant, :revoke, evidence(), :integration)
    assert {:error, :denied} = Reader.download(a, verified.id)
    {:ok, _} = purchase(ctx.scope, a, 2)
    assert {:ok, _} = Reader.download(a, verified.id)
    event = %Kura.Accounts.SecurityAction{user_id: a.id, action: :disable}
    Ash.update!(a, %{}, action: :disable, actor: event)
    assert {:error, :denied} = Reader.download(a, verified.id)
    assert {:error, :denied} = Reader.snapshot(a)
  end

  defp epub(opts \\ []) do
    opf = Keyword.get(opts, :opf, "book.opf")
    href = Keyword.get(opts, :href, "c.xhtml")
    ref = Keyword.get(opts, :ref, "c")
    mime = Keyword.get(opts, :mime, "application/xhtml+xml")

    chapter =
      Keyword.get(
        opts,
        :chapter,
        ~s(<html xmlns="http://www.w3.org/1999/xhtml"><body>Fixture</body></html>)
      )

    entries = [
      {~c"mimetype", "application/epub+zip"},
      {~c"META-INF/container.xml",
       ~s(<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="#{opf}" media-type="application/oebps-package+xml"/></rootfiles></container>)},
      {String.to_charlist(opf),
       ~s(<package xmlns="http://www.idpf.org/2007/opf" version="3.0"><manifest><item id="c" href="#{href}" media-type="#{mime}"/></manifest><spine><itemref idref="#{ref}"/></spine></package>)},
      {~c"c.xhtml", chapter}
    ]

    extra = Keyword.get(opts, :extra, [])

    {:ok, {_, bytes}} =
      :zip.create(~c"fixture.epub", entries ++ extra, [:memory, {:uncompress, [~c""]}])

    bytes
  end

  defp object(scope, mime, size, version) do
    Ash.create!(
      PublicationFile,
      %{
        scope_id: scope.id,
        version: version,
        object_key: "#{scope.id}/#{version} a%2F?#",
        mime_type: mime,
        size_bytes: size
      },
      action: :create_upload,
      actor: actor(:create_upload)
    )
  end

  defp check_object(file, status, bytes) do
    Req.Test.stub(Kura.Storage.R2, fn conn ->
      assert conn.method == "GET"
      assert URI.decode(conn.request_path) == "/fixture/" <> file.object_key
      Plug.Conn.send_resp(conn, status, bytes)
    end)

    Kura.Library.verify_object(file.id, actor: actor(:verify_object, :system))
  end

  test "trusted verification computes length and digest from the exact PDF, EPUB and audio objects",
       ctx do
    for {scope, mime, bytes} <- [
          {ctx.scope, "application/pdf", File.read!("test/fixtures/blank.pdf")},
          {new_scope(ctx.draft, :mp3), "audio/mpeg", File.read!("test/fixtures/tone.mp3")},
          {new_scope(ctx.draft, :epub), "application/epub+zip", epub()}
        ] do
      file = object(scope, mime, byte_size(bytes), 1)

      assert {:error, _} =
               Kura.Library.verify_object(file.id,
                 actor: user(100 + System.unique_integer([:positive]))
               )

      assert {:ok, %{status: :verified} = verified} = check_object(file, 200, bytes)
      assert verified.sha256 == Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)
      assert {:ok, %{status: :available}} = update(verified, :release)
    end
  end

  test "transient errors leave pending, confirmed size, format and unsafe archives reject", ctx do
    bytes = File.read!("test/fixtures/blank.pdf")
    file = object(ctx.scope, "application/pdf", byte_size(bytes), 1)
    assert {:error, _} = check_object(file, 503, "retry")
    assert Ash.get!(PublicationFile, file.id, actor: actor(:read)).status == :pending
    assert {:ok, %{status: :verified}} = check_object(file, 200, bytes)

    for {data, size, mime, v} <- [
          {bytes, 5, "application/pdf", 2},
          {bytes, 9999, "application/pdf", 3},
          {"bogus", 5, "application/pdf", 4},
          {bytes, byte_size(bytes), "audio/mpeg", 5}
        ] do
      assert {:ok, %{status: :rejected}} =
               check_object(object(ctx.scope, mime, size, v), 200, data)
    end

    scope = new_scope(ctx.draft, :epub)

    for {data, v} <-
          Enum.with_index(
            [
              epub(extra: [{~c"../bad", "x"}]),
              epub(ref: "missing"),
              "broken"
            ],
            1
          ) do
      assert {:ok, %{status: :rejected}} =
               check_object(object(scope, "application/epub+zip", byte_size(data), v), 200, data)
    end
  end

  test "spine parsing rejects malformed or mislabeled content and escaping references", ctx do
    scope = new_scope(ctx.draft, :epub)

    for {data, version} <-
          Enum.with_index(
            [
              epub(chapter: <<255, 0, 1>>),
              epub(chapter: "<html>"),
              epub(chapter: "<unrelated/>"),
              epub(mime: "image/svg+xml"),
              epub(opf: "OPS/book.opf", href: "../../c.xhtml"),
              epub(opf: "OPS/book.opf", href: "%2e%2e/%2e%2e/c.xhtml"),
              epub(href: "/c.xhtml")
            ],
            1
          ) do
      file = object(scope, "application/epub+zip", byte_size(data), version)
      assert {:ok, %{status: :rejected}} = check_object(file, 200, data)
    end
  end

  test "nested XHTML navigation and SVG resolve inside the publication", ctx do
    scope = new_scope(ctx.draft, :epub)

    nav = """
    <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
      <head><title>Inhoud</title></head><body><nav epub:type="toc">
      <ol><li><a href="#book">Boek</a><ol><li><a href="#chapter">Hoofstuk</a></li></ol></li></ol>
      </nav><section id="book"><h1 id="chapter">Hoofstuk</h1></section></body>
    </html>
    """

    for {data, version} <-
          Enum.with_index(
            [
              epub(opf: "OPS/package/book.opf", href: "./../../c.xhtml", chapter: nav),
              epub(
                href: "./c.xhtml",
                mime: "image/svg+xml",
                chapter:
                  ~s(<svg xmlns="http://www.w3.org/2000/svg"><rect width="1" height="1"/></svg>)
              )
            ],
            1
          ) do
      file = object(scope, "application/epub+zip", byte_size(data), version)
      assert {:ok, %{status: :verified}} = check_object(file, 200, data)
    end
  end

  test "provisional object and expansion limits stop verification without terminal rejection",
       ctx do
    large = object(ctx.scope, "application/pdf", 128 * 1024 * 1024 + 1, 1)

    assert {:error, _} =
             Kura.Library.verify_object(large.id, actor: actor(:verify_object, :system))

    scope = new_scope(ctx.draft, :epub)
    data = epub(extra: [{~c"big.txt", String.duplicate("x", 100_000)}])
    compressed = object(scope, "application/epub+zip", byte_size(data), 1)
    assert {:error, _} = check_object(compressed, 200, data)

    for file <- [large, compressed] do
      assert %{status: :pending, sha256: nil} =
               Ash.get!(PublicationFile, file.id, actor: actor(:read))

      assert {:error, _} = update(file, :release)
    end
  end

  test "library requires a single installation and an available fixture key" do
    a = user(1)

    for headers <- [[], ["short"], ["one", "two"]] do
      assert {:error, :invalid_installation} = Kura.Library.Offline.library(a, headers)
    end

    key = Application.fetch_env!(:kura, :offline_fixture_seed)
    on_exit(fn -> Application.put_env(:kura, :offline_fixture_seed, key) end)
    Application.delete_env(:kura, :offline_fixture_seed)
    assert {:error, :unavailable} = Kura.Library.Offline.library(a, [String.duplicate("a", 43)])
  end

  test "Flutter public vectors verify against the exact OTP payload" do
    vectors = File.read!(Path.expand("../../app/test/offline.json", __DIR__)) |> Jason.decode!()
    public = Base.decode64!(vectors["public"])

    for response <- vectors["responses"] do
      {proof, catalogue} = Map.pop!(response, "offline_authorization")
      bytes = Base.decode64!(proof["payload"])

      assert :crypto.verify(:eddsa, :none, bytes, Base.decode64!(proof["signature"]), [
               public,
               :ed25519
             ])

      assert %{"catalogue" => ^catalogue, "iat" => issued, "exp" => expiry} = Jason.decode!(bytes)
      assert expiry == issued + 30 * 86400
    end
  end

  test "offline candidate binds exact rights, account, installation and time, then renews from current grants",
       ctx do
    alias Kura.OfflineCandidate
    %{current: file} = publish(ctx)
    a = user(1)
    {:ok, grant} = purchase(ctx.scope, a)
    {public, private} = :crypto.generate_key(:eddsa, :ed25519)
    installation = Ecto.UUID.generate()
    now = 1_800_000_000

    assert {:ok, {payload, signature} = proof} =
             OfflineCandidate.issue(a, installation, now, private)

    allowed = fn token ->
      OfflineCandidate.allows?(token, public, a.id, installation, now + 1, file)
    end

    assert allowed.(proof)
    refute allowed.({payload <> " ", signature})
    refute OfflineCandidate.allows?(proof, public, user(2).id, installation, now, file)
    refute OfflineCandidate.allows?(proof, public, a.id, "other", now, file)
    refute OfflineCandidate.allows?(proof, public, a.id, installation, now, %{file | version: 2})
    refute OfflineCandidate.allows?(proof, public, a.id, installation, now + 30 * 86400, file)
    {:ok, _} = update(grant, :revoke, evidence(), :integration)
    assert {:ok, renewed} = OfflineCandidate.issue(a, installation, now + 1, private)
    refute allowed.(renewed)
  end

  test "signing bounds expiry and preserves literal key bytes" do
    alias Kura.Storage.R2
    config = Application.fetch_env!(:kura, :r2)
    on_exit(fn -> Application.put_env(:kura, :r2, config) end)
    now = ~U[2026-01-01 00:00:00Z]
    Application.put_env(:kura, :r2, Keyword.put(config, :ttl, 60))
    assert {:ok, link} = R2.sign("a/%2F #?", now)
    uri = URI.parse(link.url)
    params = URI.decode_query(uri.query)
    assert uri.path == "/fixture/a/%252F%20%23%3F"
    assert params["X-Amz-Expires"] == "60" and link.expires_at == DateTime.add(now, 60)
    assert params["X-Amz-SignedHeaders"] == "host"
    # Independently computed AWS SigV4 vector for these synthetic inputs.
    assert params["X-Amz-Signature"] ==
             "3b02fa8aed49bbb66358702ae02689b8153b5596f237bd7ca6222459aef7b883"

    assert {:error, :unavailable} = R2.sign("a/../b")

    for ttl <- [0, 901] do
      Application.put_env(:kura, :r2, Keyword.put(config, :ttl, ttl))
      assert {:error, :unavailable} = R2.sign("object")
    end
  end

  defp mapping(args, actor) do
    Kura.Integrations.ProductMapping
    |> Ash.ActionInput.for_action(actor.action, args, actor: actor)
    |> Ash.run_action()
  end

  test "approval replaces the exact offer atomically and retains historical rights",
       %{draft: draft, scope: scope} = fixture do
    alias Kura.Integrations.{MappingRevision, ProductMapping}

    other =
      Ash.create!(PublicationScope, %{publication_id: draft.id, key: "audio", format: :mp3},
        action: :create_scope,
        actor: actor(:create_scope)
      )

    key = %{wp_product_id: 5_000_000_000, wp_variation_id: 0}

    args =
      Map.merge(key, %{expected_revision: 0, reason: "bundle", scope_ids: [scope.id, other.id]})

    operator = actor(:replace_offer)
    assert {:error, _} = mapping(args, operator)
    %{published: publication} = publish(fixture)
    assert {:error, _} = mapping(args, %{operator | source_site: "foreign"})
    assert {:error, _} = mapping(args, %{operator | kind: :integration})
    assert {:error, _} = mapping(%{args | reason: " "}, operator)
    assert {:error, _} = mapping(%{args | wp_product_id: 0}, operator)
    assert {:error, _} = mapping(%{args | wp_variation_id: -1}, operator)
    assert {:ok, %{revision: 1, scope_ids: sold}} = mapping(args, operator)
    assert sold == Enum.sort(args.scope_ids)
    assert {:error, _} = mapping(args, operator)

    assert {:ok, %{revision: 0, scope_ids: []}} =
             mapping(%{key | wp_variation_id: 7}, actor(:inspect_offer))

    assert {:ok, _} = mapping(%{args | wp_variation_id: 7, scope_ids: [other.id]}, operator)

    assert {:error, _} =
             mapping(
               %{args | expected_revision: 1, scope_ids: [scope.id, Ash.UUID.generate()]},
               operator
             )

    assert {:ok, %{revision: 1, scope_ids: ^sold}} = mapping(key, actor(:inspect_offer))
    assert {:ok, _} = mapping(%{args | expected_revision: 1, scope_ids: [scope.id]}, operator)
    rows = Ash.read!(ProductMapping, actor: actor(:read))
    assert length(rows) == 3
    assert [inactive] = Enum.filter(rows, &(&1.status == :inactive))
    assert inactive.scope_id == other.id and inactive.wp_variation_id == 0
    assert {:error, _} = Ash.update(inactive, %{}, action: :reactivate, actor: actor(:reactivate))
    assert {:ok, %{revision: 3}} = mapping(%{args | expected_revision: 2}, operator)
    assert Enum.all?(Ash.read!(ProductMapping, actor: actor(:read)), &(&1.status == :active))
    buyer = user(61)
    assert {:ok, _} = purchase(scope, buyer, 61)
    assert {:error, blocked} = update(publication, :archive)
    assert Exception.message(blocked) =~ "Withdraw and confirm"

    assert {:ok, %{scope_ids: [], revision: 4, withdrawal_pending: true}} =
             mapping(%{args | expected_revision: 3, scope_ids: []}, operator)

    confirm = actor(:confirm_offer)
    receipt = Map.merge(key, %{expected_revision: 4, scope_ids: []})
    assert {:error, _} = mapping(%{receipt | expected_revision: 3}, confirm)
    assert {:error, _} = mapping(%{receipt | scope_ids: sold}, confirm)
    assert {:ok, _} = mapping(receipt, confirm)
    # The variation remains independently effective.
    assert {:error, _} = update(publication, :archive)
    variation = %{args | wp_variation_id: 7, expected_revision: 1, scope_ids: []}
    assert {:ok, %{withdrawal_pending: true}} = mapping(variation, operator)
    assert {:error, _} = update(publication, :archive)

    assert {:ok, %{withdrawal_pending: true}} =
             mapping(%{key | wp_variation_id: 7}, actor(:inspect_offer))

    assert {:ok, %{withdrawal_pending: false}} =
             mapping(%{receipt | wp_variation_id: 7, expected_revision: 2}, confirm)

    assert {:ok, %{status: :archived}} = update(publication, :archive)
    assert [owned_scope] = owned(buyer)
    assert owned_scope.id == scope.id
    assert {:error, _} = mapping(%{args | expected_revision: 4}, operator)

    assert Enum.any?(
             Ash.read!(MappingRevision, actor: actor(:read)),
             &(&1.revision == 1 and &1.scope_ids == sold and &1.operator == "fixture" and
                 &1.reason == "bundle")
           )

    assert {:ok, _} = purchase(scope, user(60))
  end
end
