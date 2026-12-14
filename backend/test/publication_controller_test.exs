defmodule KuraWeb.PublicationControllerTest do
  use KuraWeb.ConnCase
  alias Kura.Storage.R2

  defp request(
         command,
         input,
         extra \\ %{},
         key \\ Application.fetch_env!(:kura, :publication_key)
       ) do
    body =
      Jason.encode!(
        Map.merge(
          %{
            site: "fixture",
            time: System.system_time(:second),
            staff_id: 17,
            command: command,
            input: input,
            reason: "catalogue fixture"
          },
          extra
        )
      )

    mac = :crypto.mac(:hmac, :sha256, key, body) |> Base.encode16(case: :lower)

    build_conn()
    |> put_req_header("content-type", "application/json")
    |> put_req_header("x-kura-publication", mac)
    |> post("/v1/staff/publications", body)
  end

  defp call(command, input), do: json_response(request(command, input), 200)

  test "only fresh, site-bound publication commands with a reason can write" do
    data = %{title: "Unsigned"}

    assert post(
             build_conn()
             |> put_req_header("content-type", "application/json")
             |> put_req_header("authorization", "Bearer reader"),
             "/v1/staff/publications",
             "{}"
           ).status == 401

    assert request("create", data, %{}, Application.fetch_env!(:kura, :mapping_key)).status == 401

    for extra <- [%{site: "elsewhere"}, %{time: 1}, %{staff_id: 0}] do
      assert request("create", data, extra).status == 401
    end

    assert request("create", data, %{reason: " "}).status == 409
    assert request("edit", data).status == 409
    assert request("details", %{id: "not-a-uuid"}).status == 409
    assert request("create", %{title: "Book", language: " "}).status == 409
    assert request("verify", %{sha256: String.duplicate("b", 64)}).status == 409
    assert request("create", %{title: "bad", status: "published"}).status == 409
    assert request("create", %{title: "bad", cover_url: "file:///tmp/test"}).status == 409
    assert %{"publications" => []} = call("list", %{})
  end

  test "registration fails closed without a separate writer and consumes no version" do
    writer = Application.fetch_env!(:kura, :r2_upload)
    on_exit(fn -> Application.put_env(:kura, :r2_upload, writer) end)
    %{"id" => pub} = call("create", %{title: "Draft"})
    %{"id" => scope} = call("scope", %{publication_id: pub, key: "audio", format: "mp3"})

    for config <- [[], Application.fetch_env!(:kura, :r2)] do
      Application.put_env(:kura, :r2_upload, config)

      assert %{"error" => "unavailable"} =
               json_response(request("register", %{scope_id: scope, size_bytes: 10}), 409)
    end

    assert %{"scopes" => [%{"files" => []}]} = call("details", %{id: pub})
  end

  test "staff manage metadata and scopes, verify stored bytes and replace a released file" do
    %{"id" => id, "status" => "draft"} = call("create", %{title: "Draft"})
    assert %{"publications" => [%{"id" => ^id}]} = call("list", %{})
    assert request("publish", %{id: id}).status == 409

    call("edit", %{
      id: id,
      title: "Book",
      author: "Writer",
      description: "Story",
      language: "en",
      cover_url: "https://example.invalid/cover"
    })

    for format <- ["epub", "mp3", "pdf"] do
      call("scope", %{publication_id: id, key: format, format: format})
    end

    assert %{
             "title" => "Book",
             "author" => "Writer",
             "language" => "en",
             "description" => "Story",
             "cover_url" => "https://example.invalid/cover",
             "scopes" => scopes
           } = call("details", %{id: id})

    assert length(scopes) == 3
    scope = Enum.find(scopes, &(&1["format"] == "pdf"))["id"]
    bytes = File.read!("test/fixtures/blank.pdf")
    attrs = %{scope_id: scope, size_bytes: byte_size(bytes)}
    assert request("register", Map.put(attrs, :object_key, "other")).status == 409
    assert request("register", %{attrs | size_bytes: 134_217_729}).status == 409
    %{"id" => file, "upload_url" => url} = call("register", attrs)
    uri = URI.parse(url)
    query = URI.decode_query(uri.query)
    assert query["X-Amz-SignedHeaders"] == "content-length;host;if-none-match"
    assert String.starts_with?(query["X-Amz-Credential"], "test-writer/")
    assert String.starts_with?(uri.path, "/fixture/publications/#{id}/#{scope}/1/")
    assert request("release", %{id: file}).status == 409
    assert request("check", %{id: file, sha256: "fake"}).status == 409
    Req.Test.stub(R2, fn conn -> Plug.Conn.send_resp(conn, 503, "") end)

    assert %{"error" => "verification_unavailable"} =
             json_response(request("check", %{id: file}), 409)

    Req.Test.stub(R2, fn conn ->
      assert conn.method == "GET" and conn.request_path == uri.path
      Plug.Conn.send_resp(conn, 200, bytes)
    end)

    assert %{"status" => "verified"} = call("check", %{id: file})
    assert request("publish", %{id: id}).status == 409
    assert %{"status" => "available"} = call("release", %{id: file})
    assert %{"status" => "published"} = call("publish", %{id: id})
    %{"id" => bad} = call("register", attrs)

    Req.Test.stub(R2, fn conn ->
      Plug.Conn.send_resp(conn, 200, String.duplicate("x", byte_size(bytes)))
    end)

    assert %{"status" => "rejected"} = call("check", %{id: bad})
    assert request("replace", %{id: bad}).status == 409
    assert request("check", %{id: bad}).status == 409
    %{"id" => next} = call("register", attrs)
    Req.Test.stub(R2, fn conn -> Plug.Conn.send_resp(conn, 200, bytes) end)
    call("check", %{id: next})
    assert request("release", %{id: next}).status == 409
    assert %{"status" => "available"} = call("replace", %{id: next})
    assert request("release", %{id: file}).status == 409
    result = call("details", %{id: id})
    refute Jason.encode!(result) =~ "object_key"
    versions = Enum.find(result["scopes"], &(&1["id"] == scope))["files"]

    assert Enum.map(versions, &{&1["version"], &1["status"]}) == [
             {3, "available"},
             {2, "rejected"},
             {1, "retired"}
           ]

    assert %{"status" => "archived"} = call("archive", %{id: id})
    assert %{"status" => "published"} = call("republish", %{id: id})
  end
end
