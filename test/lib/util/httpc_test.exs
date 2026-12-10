# Copyright(c) 2015-2024 ACCESS CO., LTD. All rights reserved.

defmodule Antikythera.HttpcTest do
  use Croma.TestCase
  use ExUnitProperties
  use Mimic

  setup :verify_on_exit!

  test "encode_path/1 should percent-encode ascii chars as in URI.encode/1" do
    assert Httpc.encode_path("") == ""

    Enum.each(0..127, fn c ->
      s = <<c>>
      assert Httpc.encode_path(s) == URI.encode(s)
    end)
  end

  test "validate ReqBody" do
    assert Httpc.ReqBody.valid?("hoge")
    assert Httpc.ReqBody.valid?("*")

    assert Httpc.ReqBody.valid?([
             :crypto.strong_rand_bytes(1),
             :crypto.strong_rand_bytes(5),
             :crypto.strong_rand_bytes(10)
           ])

    assert Httpc.ReqBody.valid?({:form, [foo: "bar", hoge: "fuga"]})
    assert Httpc.ReqBody.valid?({:json, %{"str" => "foo", :atom => %{"bar" => "baz"}}})
    assert Httpc.ReqBody.valid?({:file, "/path/to/file"})
    refute Httpc.ReqBody.valid?(:not_string)
    refute Httpc.ReqBody.valid?({:form, :not_list})
    refute Httpc.ReqBody.valid?({:json, :not_map})
    refute Httpc.ReqBody.valid?({:file, :not_string})
  end

  property "encod_path/1 should percent-encode chars as in URI.encode/1" do
    check all(s <- string(:printable)) do
      assert Httpc.encode_path(s) == URI.encode(s)
    end
  end

  property "encod_path/1 should be idempotent so that it keeps already encoded chars" do
    check all(s <- string(:printable)) do
      encoded = Httpc.encode_path(s)
      assert Httpc.encode_path(encoded) == encoded
    end
  end

  test "post/4 returns {:invalid, value} if an error occurred" do
    # `2017/1/0` is a wrong `Time`. The `Poison.Encoder` implementation will raise an error.
    wrong_time = {Antikythera.Time, {2017, 1, 0}, {0, 0, 0}, 0}
    expect = {:error, {:invalid, wrong_time}}

    actual = Httpc.post("http://example.com", {:json, %{t: wrong_time}}, %{})
    assert actual == expect
  end

  @url "http://example.com/"

  defp expect_hackney_request(n, result) do
    expect(:hackney, :request, n, fn :get, @url, _headers, _body, _opts -> result end)
  end

  for reason <- [:closed, :einval] do
    test "request/5 should retry when hackney returns {:error, #{inspect(reason)}}" do
      expect_hackney_request(1, {:error, unquote(reason)})
      expect_hackney_request(1, {:ok, 200, [], "ok"})
      assert {:ok, %Httpc.Response{status: 200, body: "ok"}} = Httpc.get(@url, %{})
    end

    test "request/5 should give up retrying {:error, #{inspect(reason)}} after the max attempts" do
      # 3 is `@max_retry_attempts` in `Antikythera.Httpc`
      expect_hackney_request(3, {:error, unquote(reason)})
      assert Httpc.get(@url, %{}) == {:error, unquote(reason)}
    end
  end

  test "request/5 should not retry on other errors" do
    expect_hackney_request(1, {:error, :timeout})
    assert Httpc.get(@url, %{}) == {:error, :timeout}
  end

  test "request/5 should pass the given :max_body and the default :recv_timeout to hackney" do
    expect(:hackney, :request, fn :get, @url, _headers, _body, opts ->
      assert Keyword.fetch!(opts, :max_body_size) == 100
      assert Keyword.fetch!(opts, :recv_timeout) == 5000
      {:ok, 200, [], "ok"}
    end)

    assert {:ok, %Httpc.Response{status: 200}} = Httpc.get(@url, %{}, max_body: 100)
  end

  test "request/5 should pass the given :recv_timeout to hackney" do
    expect(:hackney, :request, fn :get, @url, _headers, _body, opts ->
      assert Keyword.fetch!(opts, :recv_timeout) == 60_000
      {:ok, 200, [], "ok"}
    end)

    assert {:ok, %Httpc.Response{status: 200}} = Httpc.get(@url, %{}, recv_timeout: 60_000)
  end

  test "request/5 should return {:error, :body_too_large} when the body exceeds :max_body" do
    expect_hackney_request(1, {:ok, 200, [], String.duplicate("a", 101)})
    assert Httpc.get(@url, %{}, max_body: 100) == {:error, :body_too_large}

    expect_hackney_request(1, {:ok, 200, [], String.duplicate("a", 100)})
    assert {:ok, %Httpc.Response{status: 200}} = Httpc.get(@url, %{}, max_body: 100)
  end

  test "request/5 should return {:error, :body_too_large} when hackney stops reading the body" do
    expect_hackney_request(1, {:error, :body_too_large})
    assert Httpc.get(@url, %{}, max_body: 100) == {:error, :body_too_large}
  end

  test "request/5 should not let hackney follow redirects" do
    expect(:hackney, :request, fn :get, @url, _headers, _body, opts ->
      refute Keyword.has_key?(opts, :follow_redirect)
      refute Keyword.has_key?(opts, :max_redirect)
      {:ok, 200, [], "ok"}
    end)

    assert {:ok, %Httpc.Response{status: 200}} =
             Httpc.get(@url, %{}, follow_redirect: true, max_redirect: 3)
  end

  test "request/5 should not retry when the connection is closed while receiving the body" do
    expect_hackney_request(1, {:error, {:closed, "partial body"}})
    assert Httpc.get(@url, %{}) == {:error, {:closed, "partial body"}}
  end

  describe "{:file, path} body" do
    # The test process is used as the hackney connection, as it receives the sent chunks.
    defp expect_streamed_request(method, assert_headers) do
      conn = self()

      expect(:hackney, :request, fn ^method, @url, headers, :stream, opts ->
        assert_headers.(headers)
        assert Keyword.fetch!(opts, :pool) == false
        assert Keyword.fetch!(opts, :protocols) == [:http1]
        {:ok, conn}
      end)

      stub(:hackney, :send_body, fn ^conn, chunk ->
        send(conn, {:chunk, chunk})
        :ok
      end)

      expect(:hackney, :finish_send_body, fn ^conn -> :ok end)
      expect(:hackney, :start_response, fn ^conn -> {:ok, 200, [], conn} end)
      expect(:hackney, :body, fn ^conn -> {:ok, "ok"} end)
      expect(:hackney, :close, fn ^conn -> :ok end)
    end

    defp received_chunks(acc \\ []) do
      receive do
        {:chunk, chunk} -> received_chunks([chunk | acc])
      after
        0 -> Enum.reverse(acc)
      end
    end

    @tag :tmp_dir
    test "should stream the file contents with content-length and content-type guessed from the file name on a new connection",
         %{tmp_dir: tmp_dir} do
      path = Path.join(tmp_dir, "data.json")
      File.write!(path, ~s({"a":1}))

      expect_streamed_request(:post, fn headers ->
        assert {"content-type", "application/json"} in headers
        assert {"content-length", "7"} in headers
      end)

      assert {:ok, %Httpc.Response{status: 200, body: "ok"}} =
               Httpc.post(@url, {:file, path}, %{})

      assert received_chunks() == [~s({"a":1})]
    end

    @tag :tmp_dir
    test "should keep the given content-type", %{tmp_dir: tmp_dir} do
      path = Path.join(tmp_dir, "data.json")
      File.write!(path, "text")

      expect_streamed_request(:put, fn headers ->
        assert {"content-type", "text/plain"} in headers
      end)

      assert {:ok, _} = Httpc.put(@url, {:file, path}, %{"Content-Type" => "text/plain"})
    end

    @tag :tmp_dir
    test "should send a large file in chunks", %{tmp_dir: tmp_dir} do
      path = Path.join(tmp_dir, "large.bin")
      content = :crypto.strong_rand_bytes(2 * 1024 * 1024 + 1)
      File.write!(path, content)

      expect_streamed_request(:post, fn headers ->
        assert {"content-length", Integer.to_string(byte_size(content))} in headers
      end)

      assert {:ok, _} = Httpc.post(@url, {:file, path}, %{})
      chunks = received_chunks()
      assert Enum.map(chunks, &byte_size/1) == [1024 * 1024, 1024 * 1024, 1]
      assert IO.iodata_to_binary(chunks) == content
    end

    @tag :tmp_dir
    test "should close the connection and return the error when sending the body fails", %{
      tmp_dir: tmp_dir
    } do
      path = Path.join(tmp_dir, "data.bin")
      File.write!(path, "data")
      conn = self()

      expect(:hackney, :request, fn :post, @url, _headers, :stream, _opts -> {:ok, conn} end)
      expect(:hackney, :send_body, fn ^conn, "data" -> {:error, :timeout} end)
      expect(:hackney, :close, fn ^conn -> :ok end)

      assert Httpc.post(@url, {:file, path}, %{}) == {:error, :timeout}
    end

    @tag :tmp_dir
    test "should not retry when the connection is closed", %{tmp_dir: tmp_dir} do
      path = Path.join(tmp_dir, "data.bin")
      File.write!(path, "data")
      conn = self()

      expect(:hackney, :request, fn :post, @url, _headers, :stream, _opts -> {:ok, conn} end)
      expect(:hackney, :send_body, fn ^conn, "data" -> {:error, :closed} end)
      expect(:hackney, :close, fn ^conn -> :ok end)

      assert Httpc.post(@url, {:file, path}, %{}) == {:error, :closed}
    end

    test "should return the error of reading the file" do
      assert Httpc.post(@url, {:file, "/nonexistent/file"}, %{}) == {:error, :enoent}
    end
  end

  describe "follow_redirect" do
    defp expect_redirect(method, url, status, location) do
      expect(:hackney, :request, fn ^method, ^url, _headers, _body, _opts ->
        {:ok, status, [{"Location", location}], ""}
      end)
    end

    test "should not follow redirects by default" do
      expect_hackney_request(1, {:ok, 302, [{"Location", "/next"}], ""})
      assert {:ok, %Httpc.Response{status: 302}} = Httpc.get(@url, %{})
    end

    for status <- [307, 308], method <- [:get, :post, :put] do
      test "should follow #{status} for #{method} with the same method, headers and body" do
        method = unquote(method)

        expect(:hackney, :request, fn ^method, @url, _, "body", _ ->
          {:ok, unquote(status), [{"Location", "/next?q=1"}], ""}
        end)

        expect(:hackney, :request, fn ^method,
                                      "http://example.com/next?q=1",
                                      headers,
                                      "body",
                                      opts ->
          assert {"authorization", "Bearer t"} in headers
          assert {"content-type", "text/plain"} in headers
          assert Keyword.fetch!(opts, :basic_auth) == {"u", "p"}
          {:ok, 200, [], ""}
        end)

        assert {:ok, %Httpc.Response{status: 200}} =
                 Httpc.request(
                   method,
                   @url,
                   "body",
                   %{"Authorization" => "Bearer t", "Content-Type" => "text/plain"},
                   follow_redirect: true,
                   basic_auth: {"u", "p"}
                 )
      end
    end

    for status <- [301, 302, 303], method <- [:get, :post, :put] do
      test "should follow #{status} for #{method} as GET without body" do
        expect(:hackney, :request, fn unquote(method), @url, _, "body", _ ->
          {:ok, unquote(status), [{"Location", "/next"}], ""}
        end)

        expect(:hackney, :request, fn :get, "http://example.com/next", headers, "", _ ->
          assert {"authorization", "Bearer t"} in headers
          refute List.keymember?(headers, "content-type", 0)
          refute List.keymember?(headers, "content-encoding", 0)
          refute List.keymember?(headers, "transfer-encoding", 0)
          {:ok, 200, [], ""}
        end)

        assert {:ok, %Httpc.Response{status: 200}} =
                 Httpc.request(
                   unquote(method),
                   @url,
                   "body",
                   %{
                     "Authorization" => "Bearer t",
                     "Content-Type" => "text/plain",
                     "Content-Encoding" => "gzip",
                     "Transfer-Encoding" => "chunked"
                   },
                   follow_redirect: true
                 )
      end
    end

    test "should keep HEAD for 301, 302 and 303" do
      expect_redirect(:head, @url, 302, "/next")

      expect(:hackney, :request, fn :head, "http://example.com/next", _, "", _ ->
        {:ok, 200, []}
      end)

      assert {:ok, %Httpc.Response{status: 200}} = Httpc.head(@url, %{}, follow_redirect: true)
    end

    for location <- [
          "https://example.com/next",
          "http://example.com:8080/next",
          "http://other.example.com/next"
        ] do
      test "should drop credentials when redirected to another origin: #{location}" do
        expect_redirect(:get, @url, 302, unquote(location))

        expect(:hackney, :request, fn :get, unquote(location), headers, _, opts ->
          refute List.keymember?(headers, "authorization", 0)
          refute List.keymember?(headers, "cookie", 0)
          refute List.keymember?(headers, "host", 0)
          assert {"x-custom", "v"} in headers
          refute Keyword.has_key?(opts, :basic_auth)
          refute Keyword.has_key?(opts, :cookie)
          {:ok, 200, [], ""}
        end)

        assert {:ok, %Httpc.Response{status: 200}} =
                 Httpc.get(
                   @url,
                   %{
                     "authorization" => "Bearer t",
                     "cookie" => "a=b",
                     "host" => "example.com",
                     "x-custom" => "v"
                   },
                   follow_redirect: true,
                   basic_auth: {"u", "p"},
                   cookie: [{"c", "d"}]
                 )
      end
    end

    test "should keep credentials when redirected to the same origin with a differently cased host" do
      expect_redirect(:get, @url, 302, "http://EXAMPLE.com:80/next")

      expect(:hackney, :request, fn :get, "http://EXAMPLE.com/next", headers, _, opts ->
        assert {"authorization", "Bearer t"} in headers
        assert Keyword.fetch!(opts, :basic_auth) == {"u", "p"}
        {:ok, 200, [], ""}
      end)

      assert {:ok, %Httpc.Response{status: 200}} =
               Httpc.get(@url, %{"authorization" => "Bearer t"},
                 follow_redirect: true,
                 basic_auth: {"u", "p"}
               )
    end

    test "should return {:error, :no_location_header} for a redirect without location header" do
      expect_hackney_request(1, {:ok, 302, [], ""})
      assert Httpc.get(@url, %{}, follow_redirect: true) == {:error, :no_location_header}
    end

    for location <- [
          "http+unix://%2Fvar%2Frun%2Fdocker.sock/containers/json",
          "ftp://example.com/"
        ] do
      test "should not follow a redirect to an invalid URL: #{location}" do
        expect_redirect(:get, @url, 302, unquote(location))

        assert Httpc.get(@url, %{}, follow_redirect: true) ==
                 {:error, {:invalid_redirect_location, unquote(location)}}
      end
    end

    test "should follow a redirect without processing its body and cookies" do
      expect(:hackney, :request, fn :get, @url, _, _, _ ->
        {:ok, 302,
         [
           {"Location", "/next"},
           {"Content-Encoding", "gzip"},
           {"Set-Cookie", "a=b"}
         ], "not gzip"}
      end)

      expect(:hackney, :request, fn :get, "http://example.com/next", _, _, _ ->
        {:ok, 200, [], "ok"}
      end)

      assert {:ok, %Httpc.Response{status: 200, body: "ok"}} =
               Httpc.get(@url, %{}, follow_redirect: true)
    end

    test "should not follow a redirect whose body exceeds :max_body" do
      expect(:hackney, :request, fn :get, @url, _, _, _ ->
        {:ok, 302, [{"Location", "/next"}], "larger than max_body"}
      end)

      assert Httpc.get(@url, %{}, follow_redirect: true, max_body: 2) == {:error, :body_too_large}
    end

    test "should follow a redirect to a URL which is not an `Antikythera.Url.t`" do
      expect_redirect(:get, @url, 302, "http://my_host.internal/a//b")

      expect(:hackney, :request, fn :get, "http://my_host.internal/a//b", _, _, _ ->
        {:ok, 200, [], ""}
      end)

      assert {:ok, %Httpc.Response{status: 200}} = Httpc.get(@url, %{}, follow_redirect: true)
    end

    test "should reject an invalid :max_redirect only when following redirects" do
      for max_redirect <- [-1, false] do
        assert_raise CaseClauseError, fn ->
          Httpc.get(@url, %{}, follow_redirect: true, max_redirect: max_redirect)
        end
      end

      expect_hackney_request(1, {:ok, 200, [], ""})
      assert {:ok, %Httpc.Response{status: 200}} = Httpc.get(@url, %{}, max_redirect: -1)
    end

    test "should return {:error, {:max_redirect, max}} when redirected more than :max_redirect" do
      expect_redirect(:get, @url, 302, "/1")
      expect_redirect(:get, "http://example.com/1", 302, "/2")

      assert Httpc.get(@url, %{}, follow_redirect: true, max_redirect: 1) ==
               {:error, {:max_redirect, 1}}
    end
  end

  test "filter_hackney_connect_option/1 should accept only IP address family" do
    assert Httpc.filter_hackney_connect_option(:inet)
    assert Httpc.filter_hackney_connect_option(:inet6)
    refute Httpc.filter_hackney_connect_option(:local)
    refute Httpc.filter_hackney_connect_option({:fd, 0})
  end

  test "pool_name_from_context/1 should derive a hackney pool name from the context's executor pool ID" do
    gear_context =
      Antikythera.Test.ConnHelper.make_conn(%{executor_pool_id: {:gear, :testgear}}).context

    assert Httpc.pool_name_from_context(gear_context) == "gear-testgear"

    tenant_context =
      Antikythera.Test.ConnHelper.make_conn(%{
        executor_pool_id: {:tenant, "abcdefghij0123456789"}
      }).context

    assert Httpc.pool_name_from_context(tenant_context) == "tenant-abcdefghij0123456789"
  end

  test "pool_name_from_context/1 should return nil when there is no executor pool" do
    context = Antikythera.Test.ConnHelper.make_conn(%{executor_pool_id: nil}).context
    assert Httpc.pool_name_from_context(context) == nil
  end
end
