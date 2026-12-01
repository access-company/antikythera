# Copyright(c) 2015-2024 ACCESS CO., LTD. All rights reserved.

use Croma

defmodule Antikythera.Httpc do
  @default_max_body 10 * 1024 * 1024
  # To fetch log files created by `GearLog.Writer` this must be larger than the max log file size.
  @maximum_max_body 150 * 1024 * 1024
  defun default_max_body() :: pos_integer, do: @default_max_body
  defun maximum_max_body() :: pos_integer, do: @maximum_max_body

  @max_retry_attempts 3
  @default_recv_timeout 5000
  @default_max_redirect 5
  @redirect_statuses [301, 302, 303, 307, 308]
  @file_body_chunk_size 1024 * 1024

  @moduledoc """
  HTTP client library.

  This is a wrapper around [`hackney`](https://github.com/benoitc/hackney), an HTTP client library.
  `Httpc` supports the following features:

  - gzip-compression is tranparently handled
  - headers are represented by maps instead of lists
  - header names are always lower case
  - TCP connections are automatically re-established when closed by server due to keepalive timeout

  ## Body format

  The `body` argument in `post/4`, `put/4`, `patch/4`, `request/5` takes either:

  - `binary` - Sends raw data
  - `iolist` - Sends raw data list (for more details see [documentation for built-in types](https://hexdocs.pm/elixir/typespecs.html#built-in-types))
  - `{:form, [{key, value}]}` - Sends key-value data as x-www-form-urlencoded
  - `{:json, map}` - Converts map into JSON and sends as application/json
  - `{:file, path}` - Sends given file contents. The file is read and sent in chunks, so that it is not loaded in memory at once.
    The file is sent by HTTP/1.1 on a new connection, which is not taken from the connection pool (see `:pool`)
    and is closed after the response is received.

  ## Options

  - `:timeout` - Timeout to establish a connection, in milliseconds. Default is `8000`.
  - `:recv_timeout` - Timeout used when receiving a response. Default is `#{@default_recv_timeout}`.
  - `:params` - An enumerable of 2-tuples that will be URL-encoded and appended to the URL as query string parameters.
  - `:cookie` - An enumerable of name-value pairs of cookies. `Httpc` automatically URL-encodes the given names/values for you.
  - `:basic_auth` - A pair of `{username, password}` tuple to be used for HTTP basic authentication.
  - `:proxy` - A proxy to be used for the request; it can be a regular URL or a `{host, port}` tuple.
  - `:proxy_auth` - Proxy authentication `{username, password}` tuple.
  - `:ssl` - SSL options supported by the `ssl` erlang module.
  - `:skip_ssl_verification` - Whether to verify server's SSL certificate or not. Defaults to `false`.
    Specify `skip_ssl_verification: true` when accessing insecure server with HTTPS.
  - `:max_body` - Maximum content-length of the response body (compressed size if it's compressed).
    Defaults to `#{@default_max_body}` (#{div(@default_max_body, 1024 * 1024)}MB)
    and must not exceed #{div(@maximum_max_body, 1024 * 1024)}MB.
    Responses having body larger than the specified size will be rejected with `{:error, :body_too_large}`.
  - `:follow_redirect` - A boolean that causes redirects to be followed. Defaults to `false`.
    A 307 or 308 response is followed by sending the same request to the new location.
    A 301, 302 or 303 response is followed by sending a GET request (HEAD for a HEAD request) without body
    and without `content-type`, `content-length`, `content-encoding` and `transfer-encoding` headers.
    `authorization`, `cookie` and `host` headers and the `:basic_auth` and `:cookie` options are not sent to
    a location of a different scheme, host or port.
    A redirect response without `location` header results in `{:error, :no_location_header}`.
    A redirect to a location whose scheme is not `http` or `https`, or which has no host,
    results in `{:error, {:invalid_redirect_location, location}}`.
    The body of a redirect response is also limited by `:max_body`.
  - `:max_redirect` - An integer denoting the maximum number of redirects to follow if `follow_redirect: true` is given.
    Defaults to `#{@default_max_redirect}`. When exceeded, `{:error, {:max_redirect, max_redirect}}` is returned.
  - `:skip_body_decompression` - By default gzip-compressed body is automatically decompressed (i.e. defaults to `false`).
    Pass `skip_body_decompression: true` if compressed body is what you need.
  - `:connect_options` - Subset of TCP/IP options supported by the `gen_tcp` erlang module.
    Currently, the following options are supported:
      - `:inet | :inet6` - Specify the address family to use for the connection.
  - `:pool` - An `Antikythera.Context.t` whose executor pool's dedicated connection pool should be used,
    so that requests don't share TCP connections with other executor pools (gears/tenants).

  ## Recommendation

  For gear applications, it is recommended to use `Antikythera.GearApplication.HttpcWithLogging`
  instead of directly using this module. `HttpcWithLogging` provides automatic logging of HTTP
  requests including timing information, request/response details, and error handling, which
  is valuable for monitoring and debugging purposes.
  """

  require AntikytheraCore.Logger, as: L

  alias Croma.Result, as: R
  alias Antikythera.{MapUtil, Url, Context}
  alias Antikythera.Http.{Status, Method, Headers, SetCookie, SetCookiesMap}

  defmodule ReqBody do
    @moduledoc """
    Type for `Antikythera.Httpc`'s request body.
    """

    @type json_obj :: %{(atom | String.t()) => any}
    @type t :: binary | iolist | {:form, [{term, term}]} | {:json, json_obj} | {:file, Path.t()}

    defun valid?(t :: term) :: boolean do
      b when is_binary(b) -> true
      io when is_list(io) -> true
      {:form, l} when is_list(l) -> true
      {:json, m} when is_map(m) -> true
      {:file, b} when is_binary(b) -> true
      _otherwise -> false
    end

    def convert_body_and_headers_by_body_type(body, headers) do
      case body do
        {:json, map} ->
          Poison.encode(map)
          |> R.map(fn json ->
            {json, Map.put(headers, "content-type", "application/json")}
          end)
          |> R.map_error(fn e -> {:invalid, e.value} end)

        {:file, path} ->
          case File.stat(path) do
            {:ok, %File.Stat{size: size}} ->
              headers2 =
                headers
                |> Map.put_new("content-type", :mimerl.filename(path))
                |> Map.put("content-length", Integer.to_string(size))

              {:ok, {body, headers2}}

            {:error, _reason} = error ->
              error
          end

        other_body ->
          # {:form, l} can be left as-is because hackney handles this internally
          {:ok, {other_body, headers}}
      end
    end
  end

  defmodule Response do
    @moduledoc """
    A struct to represent an HTTP response.

    Response headers are converted to a `Antikythera.Http.Headers.t` and all header names are lower-cased.
    `set-cookie` response headers are handled separately and stored in `cookies` field as a `Antikythera.Http.SetCookiesMap.t`.
    """

    use Croma.Struct,
      fields: [
        status: Status.Int,
        body: Croma.Binary,
        headers: Headers,
        cookies: SetCookiesMap
      ]
  end

  defun request(
          method :: v[Method.t()],
          url :: v[Url.t()],
          body :: v[ReqBody.t()],
          headers :: v[Headers.t()] \\ %{},
          options :: Keyword.t() \\ []
        ) :: R.t(Response.t()) do
    downcased_headers = Map.new(headers, fn {k, v} -> {String.downcase(k), v} end)
    headers_with_encoding = Map.put_new(downcased_headers, "accept-encoding", "gzip")
    options_map = normalize_options(options)

    %URI{} =
      uri =
      with %URI{path: nil} = uri <- URI.parse(url) do
        L.info("URL with empty path detected: url=#{url}")
        uri
      end

    url_with_params =
      case options_map[:params] do
        nil ->
          url

        params ->
          query_string =
            case uri.query do
              nil -> URI.encode_query(params)
              qs -> qs <> "&" <> URI.encode_query(params)
            end

          %URI{uri | query: query_string} |> URI.to_string()
      end

    hackney_opts = hackney_options(options_map)

    ReqBody.convert_body_and_headers_by_body_type(body, headers_with_encoding)
    |> R.bind(fn {hackney_body, headers} ->
      request_impl(method, url_with_params, headers, hackney_body, hackney_opts, options_map)
    end)
  end

  defun request!(
          method :: Method.t(),
          url :: Url.t(),
          body :: ReqBody.t(),
          headers :: Headers.t() \\ %{},
          options :: Keyword.t() \\ []
        ) :: Response.t() do
    request(method, url, body, headers, options) |> R.get!()
  end

  Enum.each([:get, :delete, :options, :head], fn method ->
    defun unquote(method)(
            url :: Url.t(),
            headers :: Headers.t() \\ %{},
            options :: Keyword.t() \\ []
          ) :: R.t(Response.t()) do
      request(unquote(method), url, "", headers, options)
    end

    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    defun unquote(:"#{method}!")(
            url :: Url.t(),
            headers :: Headers.t() \\ %{},
            options :: Keyword.t() \\ []
          ) :: Response.t() do
      request!(unquote(method), url, "", headers, options)
    end
  end)

  Enum.each([:post, :put, :patch], fn method ->
    defun unquote(method)(
            url :: Url.t(),
            body :: ReqBody.t(),
            headers :: Headers.t(),
            options :: Keyword.t() \\ []
          ) :: R.t(Response.t()) do
      request(unquote(method), url, body, headers, options)
    end

    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    defun unquote(:"#{method}!")(
            url :: Url.t(),
            body :: ReqBody.t(),
            headers :: Headers.t(),
            options :: Keyword.t() \\ []
          ) :: Response.t() do
      request!(unquote(method), url, body, headers, options)
    end
  end)

  defp request_impl(method, url_with_params, headers, body, hackney_opts, options_map) do
    redirects_left = if follow_redirects?(options_map), do: max_redirect(options_map)

    send_request_with_redirects(
      method,
      url_with_params,
      Map.to_list(headers),
      body,
      hackney_opts,
      options_map,
      redirects_left
    )
  end

  defp follow_redirects?(options_map), do: options_map[:follow_redirect] == true

  defp max_redirect(options_map) do
    case Map.get(options_map, :max_redirect) || @default_max_redirect do
      max when is_integer(max) and max >= 0 -> max
    end
  end

  # Redirects are followed here rather than by hackney's `:follow_redirect`,
  # since hackney doesn't send the request headers to the new location.
  # The method change and the credential stripping follow hackney's `:follow_redirect`
  # (`follow_redirect/10` and `maybe_strip_auth_on_redirect/3` in `hackney.erl`).
  defp send_request_with_redirects(
         method,
         url,
         headers_list,
         body,
         hackney_opts,
         options_map,
         redirects_left
       ) do
    result =
      send_request_with_retry(method, url, headers_list, body, hackney_opts, options_map, 0)

    case result do
      {:ok, %Response{status: status} = response}
      when status in @redirect_statuses and redirects_left != nil ->
        follow_redirect(
          response,
          method,
          url,
          headers_list,
          body,
          hackney_opts,
          options_map,
          redirects_left
        )

      _ ->
        result
    end
  end

  defp follow_redirect(
         %Response{status: status, headers: resp_headers},
         method,
         url,
         headers_list,
         body,
         hackney_opts,
         options_map,
         redirects_left
       ) do
    case resp_headers do
      %{"location" => _} when redirects_left == 0 ->
        {:error, {:max_redirect, max_redirect(options_map)}}

      %{"location" => location} ->
        new_uri = URI.merge(url, location)

        if redirectable_uri?(new_uri) do
          new_url = URI.to_string(new_uri)

          {new_method, new_headers_list, new_body} =
            redirected_request(method, status, headers_list, body)

          {new_headers_list2, new_hackney_opts} =
            drop_credentials_for_other_origin(url, new_url, new_headers_list, hackney_opts)

          send_request_with_redirects(
            new_method,
            new_url,
            new_headers_list2,
            new_body,
            new_hackney_opts,
            options_map,
            redirects_left - 1
          )
        else
          {:error, {:invalid_redirect_location, location}}
        end

      _no_location ->
        {:error, :no_location_header}
    end
  end

  # hackney accepts other schemes such as `http+unix`, which must not be reachable by a redirect.
  defp redirectable_uri?(uri) do
    case uri do
      %URI{scheme: scheme, host: host}
      when scheme in ["http", "https"] and host not in [nil, ""] ->
        true

      _ ->
        false
    end
  end

  # Same as hackney's `:follow_redirect` except that the request headers are kept and HEAD is not changed to GET.
  defp redirected_request(method, status, headers_list, body) when status in [307, 308],
    do: {method, headers_list, body}

  defp redirected_request(method, _status, headers_list, _body) do
    new_method = if method == :head, do: :head, else: :get
    body_headers = ["content-type", "content-length", "content-encoding", "transfer-encoding"]
    {new_method, Enum.reject(headers_list, fn {name, _} -> name in body_headers end), ""}
  end

  defp drop_credentials_for_other_origin(url, new_url, headers_list, hackney_opts) do
    if :hackney_url.same_origin(url, new_url) do
      {headers_list, hackney_opts}
    else
      {
        Enum.reject(headers_list, fn {name, _} -> name in ["authorization", "cookie", "host"] end),
        Enum.reject(hackney_opts, &match?({name, _} when name in [:basic_auth, :cookie], &1))
      }
    end
  end

  defguardp is_file_body(body) when is_tuple(body) and elem(body, 0) == :file

  defp send_request_with_retry(
         method,
         url,
         headers_list,
         body,
         hackney_opts,
         options_map,
         attempts
       ) do
    case send_request(method, url, headers_list, body, hackney_opts, options_map) do
      {:ok, _} = ok ->
        ok

      # The connection has been closed, e.g. a pooled keep-alive connection closed by the server.
      # `:einval` is the error of an operation on such an already-closed socket.
      # A `{:file, path}` body is always sent on a new connection (see `hackney_request/5`), so it is not retried.
      {:error, reason} when reason in [:closed, :einval] and not is_file_body(body) ->
        L.info(
          "{:error, #{inspect(reason)}} returned by hackney: attempts=#{attempts} url=#{url}"
        )

        attempts2 = attempts + 1

        if attempts2 < @max_retry_attempts do
          # Since hackney's socket pool may have not yet cleaned up the closed socket, we should wait for a moment
          :timer.sleep(10)

          send_request_with_retry(
            method,
            url,
            headers_list,
            body,
            hackney_opts,
            options_map,
            attempts2
          )
        else
          {:error, reason}
        end

      {:error, _} = error ->
        error
    end
  end

  defp send_request(method, url, headers_list, body, hackney_opts, options_map) do
    case hackney_request(method, url, headers_list, body, hackney_opts) do
      # HEAD method
      {:ok, resp_status, resp_headers} ->
        make_response(resp_status, resp_headers, "", options_map)

      {:ok, resp_status, resp_headers, resp_body} ->
        make_response(resp_status, resp_headers, resp_body, options_map)

      {:error, reason} ->
        {:error, reason}
    end
  end

  # hackney doesn't send a `{:file, path}` body by itself, so the file is streamed in chunks.
  # The file is sent by HTTP/1.1 on a new connection, which is closed after the response is received,
  # to work around hackney's streaming request, which doesn't apply `:recv_timeout`
  # to a reused connection nor wait for an HTTP/2 response with any timeout.
  defp hackney_request(method, url, headers_list, {:file, path}, hackney_opts) do
    case :hackney.request(method, url, headers_list, :stream, file_request_options(hackney_opts)) do
      {:ok, conn} ->
        result =
          with :ok <- send_file(conn, path),
               :ok <- :hackney.finish_send_body(conn),
               {:ok, status, resp_headers, _conn} <- :hackney.start_response(conn),
               {:ok, resp_body} <- :hackney.body(conn) do
            {:ok, status, resp_headers, resp_body}
          end

        :hackney.close(conn)
        result

      {:error, _} = error ->
        error
    end
  end

  defp hackney_request(method, url, headers_list, body, hackney_opts) do
    :hackney.request(method, url, headers_list, body, hackney_opts)
  end

  defp file_request_options(hackney_opts) do
    hackney_opts
    |> List.keystore(:pool, 0, {:pool, false})
    |> List.keystore(:protocols, 0, {:protocols, [:http1]})
  end

  defp send_file(conn, path) do
    case File.open(path, [:read, :raw, :binary], &send_file_chunks(conn, &1)) do
      {:ok, result} -> result
      {:error, _} = error -> error
    end
  end

  defp send_file_chunks(conn, io_device) do
    with {:ok, chunk} <- :file.read(io_device, @file_body_chunk_size),
         :ok <- :hackney.send_body(conn, chunk) do
      send_file_chunks(conn, io_device)
    else
      :eof -> :ok
      {:error, _} = error -> error
    end
  end

  defp make_response(status, headers_list, body1, options_map) do
    headers_grouped =
      Enum.group_by(headers_list, fn {k, _} -> String.downcase(k) end, &elem(&1, 1))

    cond do
      # A redirect response is not returned when redirects are followed;
      # `follow_redirect/8` uses only its `location` header. Thus its body and cookies are not processed,
      # so that they don't make the request fail. Its body size is still limited by hackney's `:max_body_size`.
      status in @redirect_statuses and follow_redirects?(options_map) ->
        headers_map = join_header_values(Map.delete(headers_grouped, "set-cookie"))
        {:ok, %Response{status: status, body: "", headers: headers_map, cookies: %{}}}

      byte_size(body1) <= options_map[:max_body] ->
        {body2, headers_map, cookies_map} =
          make_response_impl(headers_grouped, body1, options_map[:skip_body_decompression])

        {:ok, %Response{status: status, body: body2, headers: headers_map, cookies: cookies_map}}

      true ->
        {:error, :body_too_large}
    end
  end

  defp join_header_values(headers_grouped) do
    MapUtil.map_values(headers_grouped, fn {_, vs} -> Enum.join(vs, ", ") end)
  end

  defp make_response_impl(headers_grouped1, body1, skip_body_decompression) do
    {cookie_strings, headers_grouped2} = Map.pop(headers_grouped1, "set-cookie", [])
    headers_map1 = join_header_values(headers_grouped2)

    {body2, headers_map2} =
      if body1 != "" and !skip_body_decompression and headers_map1["content-encoding"] == "gzip" do
        decompress_body(body1, headers_map1)
      else
        {body1, headers_map1}
      end

    cookies_map = Map.new(cookie_strings, &SetCookie.parse!/1)
    {body2, headers_map2, cookies_map}
  end

  defp decompress_body(body, headers_map) do
    uncompressed = :zlib.gunzip(body)
    content_length = Integer.to_string(byte_size(uncompressed))

    new_headers_map =
      headers_map |> Map.delete("content-encoding") |> Map.put("content-length", content_length)

    {uncompressed, new_headers_map}
  end

  defp normalize_options(options) do
    options_map1 = Map.new(options)

    # `:recv_timeout` is always given to hackney, since hackney keeps the previous request's one on a reused connection.
    options_map2 =
      Map.put(options_map1, :recv_timeout, options_map1[:recv_timeout] || @default_recv_timeout)

    case options_map2[:max_body] do
      nil -> Map.put(options_map2, :max_body, @default_max_body)
      max when max in 0..@maximum_max_body -> options_map2
    end
  end

  defp hackney_options(options_map) do
    # hackney stops reading the body when it exceeds `:max_body_size`. Since hackney keeps `:max_body_size` per
    # connection, which is shared by concurrent requests on HTTP/2, the request's `:max_body` is also checked by
    # `make_response/4`.
    base_opts = [{:path_encode_fun, &encode_path/1}, {:max_body_size, options_map[:max_body]}]

    Enum.reduce(options_map, base_opts, fn {k, v}, opts ->
      case convert_option(k, v) do
        nil -> opts
        opt -> [opt | opts]
      end
    end)
  end

  defunp convert_option(name, value) :: any do
    :timeout, value ->
      {:connect_timeout, value}

    :recv_timeout, value ->
      {:recv_timeout, value}

    # :params are used in URL, not a hackney option
    :cookie, cs ->
      {:cookie, Enum.map(cs, fn {n, v} -> {URI.encode_www_form(n), URI.encode_www_form(v)} end)}

    :basic_auth, {_u, _p} = t ->
      {:basic_auth, t}

    :proxy, proxy ->
      {:proxy, proxy}

    :proxy_auth, {_u, _p} = t ->
      {:proxy_auth, t}

    :ssl, ssl ->
      {:ssl_options, ssl}

    :skip_ssl_verification, true ->
      :insecure

    # :max_body is given as `:max_body_size` by `hackney_options/1`
    # :follow_redirect and :max_redirect are handled by `send_request_with_redirects/7`, not by hackney

    :connect_options, connect_options ->
      {:connect_options, Enum.filter(connect_options, &filter_hackney_connect_option/1)}

    :pool, %Context{} = context ->
      case pool_name_from_context(context) do
        nil -> nil
        name -> {:pool, name}
      end

    # :skip_body_decompression is used in processing response body, not here
    _, _ ->
      nil
  end

  defunpt pool_name_from_context(context :: v[Context.t()]) :: v[nil | String.t()] do
    case context.executor_pool_id do
      nil -> nil
      id -> AntikytheraCore.Httpc.connection_pool_name(id)
    end
  end

  defunpt filter_hackney_connect_option(option :: :gen_tcp.connect_option()) :: v[boolean] do
    option in [:inet, :inet6]
  end

  defunpt encode_path(path :: String.t()) :: String.t() do
    encode_path_impl(path, "")
  end

  defp hex(n) when n <= 9, do: n + ?0
  defp hex(n), do: n + ?A - 10

  defmacrop is_hex(c) do
    quote do
      unquote(c) in ?0..?9 or unquote(c) in ?A..?F or unquote(c) in ?a..?f
    end
  end

  defunp encode_path_impl(path :: String.t(), acc :: String.t()) :: String.t() do
    "", acc ->
      acc

    <<?%, a::8, b::8, rest::binary>>, acc when is_hex(a) and is_hex(b) ->
      encode_path_impl(rest, <<acc::binary, ?%, a, b>>)

    <<c::8, rest::binary>>, acc ->
      import Bitwise

      case URI.char_unescaped?(c) do
        true -> encode_path_impl(rest, <<acc::binary, c>>)
        false -> encode_path_impl(rest, <<acc::binary, ?%, hex(bsr(c, 4)), hex(band(c, 15))>>)
      end
  end
end

defmodule Antikythera.Httpc.Mockable do
  @moduledoc """
  Just wrapping `Httpc` without any modification.
  Can be mocked with `:meck.expect(Httpc.Mockable, :request, ...)` without interfering other Httpc action.
  """

  defdelegate request(method, url, body, headers, options), to: Antikythera.Httpc
  defdelegate request!(method, url, body, headers, options), to: Antikythera.Httpc

  Enum.each([:get, :delete, :options, :head], fn method ->
    defdelegate unquote(method)(url, headers, options), to: Antikythera.Httpc
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    defdelegate unquote(:"#{method}!")(url, headers, options), to: Antikythera.Httpc
  end)

  Enum.each([:post, :put, :patch], fn method ->
    defdelegate unquote(method)(url, body, headers, options), to: Antikythera.Httpc
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    defdelegate unquote(:"#{method}!")(url, body, headers, options), to: Antikythera.Httpc
  end)
end
