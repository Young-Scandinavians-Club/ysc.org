defmodule Ysc.PlugUpgradeTest do
  @moduledoc """
  Guards the plug 1.20.5 → 1.21.0 upgrade.

  1.20.5 patches CVE-2026-130409: `Plug.Conn.Query` caps params at
  `:max_params` (default 10_000) and `Plug.Parsers.JSON` caps decode
  heap at `:max_parse_heap_size` (default 4_000_000 words / 32MB).
  CVE-2026-135639 caps headers per multipart part at `:max_headers`
  (default 10). `decode/4` is deprecated in favor of `decode/3`;
  `multipart_to_params` must be a module, not an MFA.

  1.20.6 raises in `get_csrf_token_for/1` for URLs browsers may resolve
  to a different host, handles escaped quotes in `Plug.Conn.Utils.params/1`,
  and rejects line breaks in multipart part header names and values.

  1.21.0 patches EEF-CVE-2026-155471: `Plug.Upload` owner-checks its
  temp dir (mode 0700). JSON and in-memory multipart `:length` default
  8MB → 1MB; uploaded files use `:file_length` (default 8MB). The
  endpoint sets both `length` and `file_length` to 30_000_000 for Trix.

  We do not call `decode/4`, `get_csrf_token_for/1`, or pass
  `multipart_to_params`. Both endpoints use `Plug.Parsers` with
  `:urlencoded` / `:multipart` / `:json` (Jason). `CacheRawBody`
  remains a `body_reader` MFA (unchanged). Layouts import
  `Phoenix.Controller.get_csrf_token/0`. The 30 MB `:length` /
  `:file_length` is for Trix multipart uploads, not JSON webhooks.
  1.20.4 empty-header `:length` charging (EEF-CVE-2026-120287) still
  applies. Phoenix still lists `plug ~> 1.14`, so mix.exs keeps an
  override pin. extras: none (telemetry stays 1.4.3, phoenix_template
  stays 1.1.0).
  """
  use ExUnit.Case, async: true

  @mix_exs Path.expand("../../mix.exs", __DIR__)
  @mix_lock Path.expand("../../mix.lock", __DIR__)
  @multipart_src Path.expand(
                   "../../deps/plug/lib/plug/parsers/multipart.ex",
                   __DIR__
                 )
  @json_src Path.expand("../../deps/plug/lib/plug/parsers/json.ex", __DIR__)
  @query_src Path.expand("../../deps/plug/lib/plug/conn/query.ex", __DIR__)
  @conn_src Path.expand("../../deps/plug/lib/plug/conn.ex", __DIR__)
  @csrf_src Path.expand("../../deps/plug/lib/plug/csrf_protection.ex", __DIR__)
  @utils_src Path.expand("../../deps/plug/lib/plug/conn/utils.ex", __DIR__)
  @multipart_erl Path.expand("../../deps/plug/src/plug_multipart.erl", __DIR__)
  @changelog Path.expand("../../deps/plug/CHANGELOG.md", __DIR__)
  @endpoint Path.expand("../../lib/ysc_web/endpoint.ex", __DIR__)
  @web_ex Path.expand("../../lib/ysc_web.ex", __DIR__)
  @router Path.expand("../../lib/ysc_web/router.ex", __DIR__)
  @cache_raw_body Path.expand(
                    "../../lib/ysc_web/plugs/cache_raw_body.ex",
                    __DIR__
                  )

  setup_all do
    {:ok, _} = Application.ensure_all_started(:plug)
    {:ok, _} = Application.ensure_all_started(:jason)

    {:module, Plug.Parsers.MULTIPART} =
      Code.ensure_loaded(Plug.Parsers.MULTIPART)

    {:module, Plug.Parsers.JSON} = Code.ensure_loaded(Plug.Parsers.JSON)
    {:module, Plug.Conn.Query} = Code.ensure_loaded(Plug.Conn.Query)
    {:module, Plug.Conn.Utils} = Code.ensure_loaded(Plug.Conn.Utils)
    {:module, Plug.CSRFProtection} = Code.ensure_loaded(Plug.CSRFProtection)
    :ok
  end

  describe "1.21.0 Hex lock and public APIs" do
    test "locks the Hex package to 1.21.0" do
      assert to_string(Application.spec(:plug, :vsn)) == "1.21.0"
    end

    test "mix.exs pins the patched floor" do
      mix_exs = File.read!(@mix_exs)
      assert mix_exs =~ ~s({:plug, "~> 1.21.0", override: true})
      refute mix_exs =~ ~s({:plug, "~> 1.20.6", override: true})
      refute mix_exs =~ ~s({:plug, "~> 1.20.4", override: true})
      refute mix_exs =~ ~s({:plug, "~> 1.20.5", override: true})
    end

    test "companion lock is 1.21.0 with telemetry 1.4.3 and phoenix_template 1.1.0" do
      lock = File.read!(@mix_lock)
      assert lock =~ ~s|"plug": {:hex, :plug, "1.21.0"|
      refute lock =~ ~s|"plug": {:hex, :plug, "1.20.6"|
      refute lock =~ ~s|"plug": {:hex, :plug, "1.20.4"|
      refute lock =~ ~s|"plug": {:hex, :plug, "1.20.5"|
      assert lock =~ ~s|"telemetry": {:hex, :telemetry, "1.4.3"|
      refute lock =~ ~s|"telemetry": {:hex, :telemetry, "1.4.2"|
      assert lock =~ ~s|"phoenix_template": {:hex, :phoenix_template, "1.1.0"|
    end

    test "does not ignore the patched advisories" do
      mix_exs = File.read!(@mix_exs)

      ignore =
        mix_exs
        |> String.split("ignore_advisories: [", parts: 2)
        |> Enum.at(1)
        |> String.split("]", parts: 2)
        |> hd()

      refute ignore =~ "CVE-2026-130409"
      refute ignore =~ "CVE-2026-135639"
      refute ignore =~ "EEF-CVE-2026-120287"
      refute ignore =~ "EEF-CVE-2026-155471"
      refute ignore =~ "GHSA-98gh-x2cw-f3v8"
    end

    test "parser, query, CSRF, and params APIs we use still exist" do
      assert function_exported?(Plug.Parsers.MULTIPART, :init, 1)
      assert function_exported?(Plug.Parsers.MULTIPART, :parse, 5)
      assert function_exported?(Plug.Parsers.JSON, :init, 1)
      assert function_exported?(Plug.Parsers.JSON, :parse, 5)
      assert function_exported?(Plug.Conn.Query, :decode, 3)
      assert function_exported?(Plug.Conn.Query, :decode_init, 1)
      assert function_exported?(Plug.Conn.Query, :encode, 1)
      assert function_exported?(Plug.Conn, :fetch_query_params, 2)
      assert function_exported?(Plug.CSRFProtection, :get_csrf_token, 0)
      assert function_exported?(Plug.CSRFProtection, :get_csrf_token_for, 1)
      assert function_exported?(Plug.Conn.Utils, :params, 1)
    end

    test "endpoint still enables urlencoded, multipart, and json parsers" do
      endpoint = File.read!(@endpoint)
      assert endpoint =~ "parsers: [:urlencoded, :multipart, :json]"
      assert endpoint =~ "json_decoder: Phoenix.json_library()"

      assert endpoint =~
               "body_reader: {YscWeb.Plugs.CacheRawBody, :read_body, []}"

      assert endpoint =~ "length: 30_000_000"
      assert endpoint =~ "file_length: 30_000_000"
      refute endpoint =~ "multipart_to_params"
      refute endpoint =~ "max_parse_heap_size"
      refute endpoint =~ "max_headers"
    end

    test "browser pipeline still uses protect_from_forgery and get_csrf_token/0" do
      assert File.read!(@router) =~ "plug :protect_from_forgery"

      assert File.read!(@web_ex) =~
               "only: [get_csrf_token: 0, view_module: 1, view_template: 1]"

      refute File.read!(@web_ex) =~ "get_csrf_token_for"
    end

    test "app code does not call deprecated decode/4 or MFA multipart_to_params" do
      lib_files =
        Path.wildcard(Path.expand("../../lib/**/*.{ex,exs}", __DIR__))

      Enum.each(lib_files, fn path ->
        source = File.read!(path)
        refute source =~ "Plug.Conn.Query.decode(", "decode/4 in #{path}"

        refute source =~ "multipart_to_params:",
               "MFA multipart_to_params in #{path}"

        refute source =~ "get_csrf_token_for",
               "get_csrf_token_for/1 in #{path}"
      end)
    end

    test "CacheRawBody stays a body_reader MFA, not multipart_to_params" do
      source = File.read!(@cache_raw_body)

      assert source =~
               "body_reader: {YscWeb.Plugs.CacheRawBody, :read_body, []}"

      refute source =~ "multipart_to_params"

      {:module, YscWeb.Plugs.CacheRawBody} =
        Code.ensure_loaded(YscWeb.Plugs.CacheRawBody)

      assert function_exported?(YscWeb.Plugs.CacheRawBody, :read_body, 2)
    end
  end

  describe "1.21.0 changelog" do
    test "documents Plug.Upload owner check and parser length split" do
      changelog = File.read!(@changelog)
      assert changelog =~ "## v1.21.0 (2026-12-22)"
      assert changelog =~ "CVE-2026-155471"
      assert changelog =~ "`:file_length`"
      assert changelog =~ "Lower the default `:length` from 8MB to 1MB"
    end
  end

  describe "1.20.6 and 1.20.5 changelog" do
    test "documents CSRF host, escaped quotes, and multipart line-break fixes" do
      changelog = File.read!(@changelog)
      assert changelog =~ "## v1.20.6 (2026-12-12)"
      assert changelog =~ "Raise in `get_csrf_token_for/1`"

      assert changelog =~
               "Handle escaped quotes when splitting parameters in `params/1`"

      assert changelog =~
               "Reject line breaks in multipart part header names and values"
    end

    test "documents query-param, JSON heap, and multipart header limits" do
      changelog = File.read!(@changelog)
      assert changelog =~ "## v1.20.5 (2026-12-10)"
      assert changelog =~ "CVE-2026-130409"
      assert changelog =~ "CVE-2026-135639"
      assert changelog =~ "Limit the amount of parameters parsed in a query"
      assert changelog =~ "Limit the amount of heap memory used when decoding"
      assert changelog =~ "Limit the amount of headers in each multipart"
      assert changelog =~ "`decode/4` is deprecated in favor of `decode/3`"
      assert changelog =~ "`multipart_to_params` must be a module"
    end
  end

  describe "1.20.6 CSRF get_csrf_token_for/1 host checks" do
    test "raises for URLs browsers may resolve to another host" do
      csrf_src = File.read!(@csrf_src)
      assert csrf_src =~ "unsafe_relative_path?"
      assert csrf_src =~ ~S[<<"/", c, _::binary>> when c not in ~c"/\\\t\n\r"]
      assert csrf_src =~ ~s["http:evil.example"]
    end

    test "a same-origin relative path still returns get_csrf_token/0" do
      Plug.CSRFProtection.load_state(String.duplicate("k", 64), nil)
      token = Plug.CSRFProtection.get_csrf_token()
      assert is_binary(token)
      assert Plug.CSRFProtection.get_csrf_token_for("/search") == token
      assert Plug.CSRFProtection.get_csrf_token_for("/") == token
    end

    test "backslash-relative and scheme-without-host URLs raise ArgumentError" do
      Plug.CSRFProtection.load_state(String.duplicate("k", 64), nil)

      assert_raise ArgumentError, ~r/unsafe characters detected in URL/, fn ->
        Plug.CSRFProtection.get_csrf_token_for("/\\evil.example")
      end

      assert_raise ArgumentError,
                   ~r/expected a relative URL or a URL with a host/,
                   fn ->
                     Plug.CSRFProtection.get_csrf_token_for("http:evil.example")
                   end
    end
  end

  describe "1.20.6 escaped quotes in Plug.Conn.Utils.params/1" do
    test "split_semicolon keeps quoted backslash-escaped quotes" do
      source = File.read!(@utils_src)
      assert source =~ "defp split_semicolon(<<"
      assert source =~ "acc, true, len)"
      assert source =~ ~S|params(~S[foo="bar\"; baz=bat"; key=value])|
    end

    test "an escaped quote inside a quoted value does not split the parameter" do
      assert Plug.Conn.Utils.params(~S[foo="bar\"; baz=bat"; key=value]) == %{
               "foo" => ~S[bar"; baz=bat],
               "key" => "value"
             }
    end
  end

  describe "1.20.6 multipart header line breaks" do
    test "erlang parser rejects CR/LF in header names and values" do
      erl = File.read!(@multipart_erl)

      assert erl =~
               "parse_hd_name(<< C, _/bits >>, _, _) when C =:= $\\r; C =:= $\\n ->"

      assert erl =~ "error(invalid_header_name);"
      assert erl =~ "error(invalid_header_value)"
    end

    test "a CR in a part header name is a ParseError" do
      opts =
        Plug.Parsers.MULTIPART.init(length: 8_000_000, file_length: 8_000_000)

      body =
        "--b\r\ncontent-disposition: form-data; name=\"x\"\r\nfoo\rbar: v\r\n\r\nhello\r\n--b--\r\n"

      conn =
        :post
        |> Plug.Test.conn("/", body)
        |> Plug.Conn.put_req_header(
          "content-type",
          "multipart/form-data; boundary=b"
        )

      assert_raise Plug.Parsers.ParseError, fn ->
        Plug.Parsers.MULTIPART.parse(
          conn,
          "multipart",
          "form-data",
          [],
          opts
        )
      end
    end

    test "a bare CR in a part header value is a ParseError" do
      opts =
        Plug.Parsers.MULTIPART.init(length: 8_000_000, file_length: 8_000_000)

      body =
        "--b\r\ncontent-disposition: form-data; name=\"x\"\r\nx-h: v\rfoo\r\n\r\nhello\r\n--b--\r\n"

      conn =
        :post
        |> Plug.Test.conn("/", body)
        |> Plug.Conn.put_req_header(
          "content-type",
          "multipart/form-data; boundary=b"
        )

      assert_raise Plug.Parsers.ParseError, fn ->
        Plug.Parsers.MULTIPART.parse(
          conn,
          "multipart",
          "form-data",
          [],
          opts
        )
      end
    end
  end

  describe "CVE-2026-130409 query max_params" do
    test "decode_init defaults to 10_000 params" do
      source = File.read!(@query_src)
      assert source =~ "@max_params 10_000"
      assert source =~ "check_params!(count, max)"
    end

    test "nested keys under the limit still decode" do
      assert Plug.Conn.Query.decode(
               "user[name]=jane&user[email]=jane@example.com",
               %{},
               max_params: 3
             ) == %{
               "user" => %{
                 "email" => "jane@example.com",
                 "name" => "jane"
               }
             }
    end

    test "too many nested keys raise InvalidQueryError" do
      assert_raise Plug.Conn.InvalidQueryError,
                   ~r/maximum number of query params is 2/,
                   fn ->
                     Plug.Conn.Query.decode("a[b][c]=1", %{}, max_params: 2)
                   end
    end

    test "fetch_query_params applies max_params" do
      conn = Plug.Test.conn(:get, "/?a=1&b=2&c=3")

      assert_raise Plug.Conn.InvalidQueryError,
                   ~r/maximum number of query params is 2/,
                   fn ->
                     Plug.Conn.fetch_query_params(conn, max_params: 2)
                   end
    end

    test "a small query still fetches under the default cap" do
      conn =
        :get
        |> Plug.Test.conn("/?search[query]=Findable")
        |> Plug.Conn.fetch_query_params()

      assert conn.query_params == %{"search" => %{"query" => "Findable"}}
    end
  end

  describe "CVE-2026-130409 JSON max_parse_heap_size" do
    test "JSON parser stores a default 4_000_000 word heap cap" do
      source = File.read!(@json_src)
      assert source =~ "@max_parse_heap_size 4_000_000"
      assert source =~ "max_heap_size: %{size: max_parse_heap_size, kill: true"

      assert source =~
               "the JSON body needs more memory to decode than the :max_parse_heap_size"

      {_reader, _decoder, opts} = Plug.Parsers.JSON.init(json_decoder: Jason)
      assert Keyword.fetch!(opts, :max_parse_heap_size) == 4_000_000
    end

    test "a small JSON object still parses in the request process" do
      opts = Plug.Parsers.JSON.init(json_decoder: Jason)
      body = ~s({"id": 1})

      conn =
        :post
        |> Plug.Test.conn("/", body)
        |> Plug.Conn.put_req_header("content-type", "application/json")

      assert {:ok, %{"id" => 1}, %Plug.Conn{}} =
               Plug.Parsers.JSON.parse(
                 conn,
                 "application",
                 "json",
                 [],
                 opts
               )
    end

    test "decoding that exceeds the heap cap raises RequestTooLargeError" do
      opts =
        Plug.Parsers.JSON.init(
          json_decoder: Jason,
          max_parse_heap_size: 16_000,
          length: 200_000
        )

      body = "[" <> String.duplicate("0,", 30_000) <> "0]"

      conn =
        :post
        |> Plug.Test.conn("/", body)
        |> Plug.Conn.put_req_header("content-type", "application/json")

      exception =
        assert_raise Plug.Parsers.RequestTooLargeError,
                     ~r/:max_parse_heap_size option allows/,
                     fn ->
                       Plug.Parsers.JSON.parse(
                         conn,
                         "application",
                         "json",
                         [],
                         opts
                       )
                     end

      assert Plug.Exception.status(exception) == 413
    end
  end

  describe "CVE-2026-135639 multipart max_headers" do
    test "read_part_headers defaults to 10 headers per part" do
      conn_src = File.read!(@conn_src)

      assert conn_src =~
               "`:max_headers` - maximum number of headers in a part, defaults to `10`"

      assert conn_src =~ "Keyword.get(opts, :max_headers, 10)"

      erl = File.read!(@multipart_erl)
      assert erl =~ "parse_hd_name(_, {_, 0}, _) ->"
      assert erl =~ "{error, too_large}"
    end

    test "a part with more than 10 headers is too large" do
      opts =
        Plug.Parsers.MULTIPART.init(length: 8_000_000, file_length: 8_000_000)

      extra = Enum.map(1..10, fn i -> "x-h#{i}: v\r\n" end)

      body =
        "--b\r\ncontent-disposition: form-data; name=\"x\"\r\n#{Enum.join(extra)}\r\nhello\r\n--b--\r\n"

      conn =
        :post
        |> Plug.Test.conn("/", body)
        |> Plug.Conn.put_req_header(
          "content-type",
          "multipart/form-data; boundary=b"
        )

      assert {:error, :too_large, %Plug.Conn{}} =
               Plug.Parsers.MULTIPART.parse(
                 conn,
                 "multipart",
                 "form-data",
                 [],
                 opts
               )
    end

    test "a named part with a single header still parses" do
      opts =
        Plug.Parsers.MULTIPART.init(length: 8_000_000, file_length: 8_000_000)

      body =
        "--b\r\ncontent-disposition: form-data; name=\"x\"\r\n\r\nhello\r\n--b--\r\n"

      conn =
        :post
        |> Plug.Test.conn("/", body)
        |> Plug.Conn.put_req_header(
          "content-type",
          "multipart/form-data; boundary=b"
        )

      assert {:ok, %{"x" => "hello"}, %Plug.Conn{}} =
               Plug.Parsers.MULTIPART.parse(
                 conn,
                 "multipart",
                 "form-data",
                 [],
                 opts
               )
    end
  end

  describe "1.20.4 empty-header parts still apply" do
    test "changelog still documents CVE-2026-120287" do
      changelog = File.read!(@changelog)
      assert changelog =~ "CVE-2026-120287"
      assert changelog =~ "Count empty headers towards the length limit"
    end

    test "headers_size charges framing even when headers are empty" do
      source = File.read!(@multipart_src)
      assert source =~ "Charge the framing too, otherwise parts without headers"
      assert source =~ "Enum.reduce(headers, 6 + 30, fn {key, value}, acc ->"
    end

    test "headerless parts charge framing and hit :length" do
      opts = Plug.Parsers.MULTIPART.init(length: 100, file_length: 100)
      body = headerless_multipart(20)

      conn =
        :post
        |> Plug.Test.conn("/", body)
        |> Plug.Conn.put_req_header(
          "content-type",
          "multipart/form-data; boundary=b"
        )

      assert {:error, :too_large, %Plug.Conn{}} =
               Plug.Parsers.MULTIPART.parse(
                 conn,
                 "multipart",
                 "form-data",
                 [],
                 opts
               )
    end

    test "empty-name header lines charge toward :length" do
      opts = Plug.Parsers.MULTIPART.init(length: 100, file_length: 100)
      empty_headers = String.duplicate(":\r\n", 20)
      body = "--b\r\n#{empty_headers}\r\n\r\n--b--\r\n"

      conn =
        :post
        |> Plug.Test.conn("/", body)
        |> Plug.Conn.put_req_header(
          "content-type",
          "multipart/form-data; boundary=b"
        )

      assert {:error, :too_large, %Plug.Conn{}} =
               Plug.Parsers.MULTIPART.parse(
                 conn,
                 "multipart",
                 "form-data",
                 [],
                 opts
               )
    end
  end

  defp headerless_multipart(part_count) when part_count > 0 do
    rest = List.duplicate("\r\n--b\r\n\r\n", part_count - 1)
    IO.iodata_to_binary(["--b\r\n\r\n", rest, "\r\n--b--\r\n"])
  end
end
