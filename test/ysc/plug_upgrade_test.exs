defmodule Ysc.PlugUpgradeTest do
  @moduledoc """
  Guards the plug 1.20.6 → 1.21.0 upgrade.

  1.21.0 patches CVE-2026-155471 (LOW / GHSA-98gh-x2cw-f3v8):
  `Plug.Upload` tmp dirs are created for the VM user with mode 0700.
  JSON `:length` defaults to 1MB (was 8MB). Multipart `:length` now
  limits only in-memory parts (default 1MB); uploaded files use
  `:file_length` (default 8MB). Passing only `:length` warns and copies
  it to `:file_length`. RFC 9110 reason phrases for 413/414/416 keep
  the previous atoms as aliases. QUERY is CSRF-safe and parsed (unused).

  We do not call `decode/4`, `get_csrf_token_for/1`, or pass
  `multipart_to_params`. The endpoint keeps `:length` 30_000_000 for
  Trix + JSON webhooks and sets `:file_length` 30_000_000 so Trix's
  25 MB cap still fits without the new warning. `CacheRawBody` remains
  a `body_reader` MFA. Layouts import `Phoenix.Controller.get_csrf_token/0`.
  1.20.6 CSRF host / escaped quotes / multipart line-break fixes and
  1.20.5 query/JSON/multipart caps still apply. Phoenix still lists
  `plug ~> 1.14`, so mix.exs keeps an override pin.
  extras: none (telemetry 1.4.3, phoenix_template 1.1.0, cowboy 2.23.0,
  ranch 2.5.0).
  """
  use ExUnit.Case, async: true

  import Bitwise
  import ExUnit.CaptureIO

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
  @upload_supervisor Path.expand(
                       "../../deps/plug/lib/plug/upload/supervisor.ex",
                       __DIR__
                     )
  @status_src Path.expand("../../deps/plug/lib/plug/conn/status.ex", __DIR__)
  @parsers_src Path.expand("../../deps/plug/lib/plug/parsers.ex", __DIR__)
  @router_src Path.expand("../../deps/plug/lib/plug/router.ex", __DIR__)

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
      refute mix_exs =~ ~s({:plug, "~> 1.20.5", override: true})
    end

    test "companion lock is 1.21.0 with extras unchanged" do
      lock = File.read!(@mix_lock)
      assert lock =~ ~s|"plug": {:hex, :plug, "1.21.0"|
      refute lock =~ ~s|"plug": {:hex, :plug, "1.20.6"|
      assert lock =~ ~s|"telemetry": {:hex, :telemetry, "1.4.3"|
      assert lock =~ ~s|"phoenix_template": {:hex, :phoenix_template, "1.1.0"|
      assert lock =~ ~s|"cowboy": {:hex, :cowboy, "2.23.0"|
      assert lock =~ ~s|"ranch": {:hex, :ranch, "2.5.0"|
    end

    test "does not ignore the patched advisories" do
      mix_exs = File.read!(@mix_exs)

      ignore =
        mix_exs
        |> String.split("ignore_advisories: [", parts: 2)
        |> Enum.at(1)
        |> String.split("]", parts: 2)
        |> hd()

      refute ignore =~ "CVE-2026-155471"
      refute ignore =~ "GHSA-98gh-x2cw-f3v8"
      refute ignore =~ "CVE-2026-130409"
      refute ignore =~ "CVE-2026-135639"
      refute ignore =~ "EEF-CVE-2026-120287"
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
      assert endpoint =~ "length: 30_000_000"
      assert endpoint =~ "file_length: 30_000_000"

      assert endpoint =~
               "body_reader: {YscWeb.Plugs.CacheRawBody, :read_body, []}"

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
    test "documents parser defaults, file_length, and Plug.Upload ownership" do
      changelog = File.read!(@changelog)
      assert changelog =~ "## v1.21.0 (2026-12-22)"
      assert changelog =~ "Lower the default `:length` from 8MB to 1MB"
      assert changelog =~ "`:file_length`"
      assert changelog =~ "When only `:length` is given"
      assert changelog =~ "CVE-2026-155471"
      assert changelog =~ "RFC 9110 reason phrases"
    end
  end

  describe "1.21.0 JSON and multipart parser defaults" do
    test "JSON parser stores a default 1MB length" do
      source = File.read!(@json_src)
      assert source =~ "opts = Keyword.put_new(opts, :length, 1_000_000)"

      {_reader, _decoder, opts} = Plug.Parsers.JSON.init(json_decoder: Jason)
      assert Keyword.fetch!(opts, :length) == 1_000_000
    end

    test "multipart defaults to 1MB in-memory and 8MB files" do
      source = File.read!(@multipart_src)
      assert source =~ "{1_000_000, file_limit || 8_000_000}"
      assert source =~ "{file_limit, opts} = Keyword.pop(opts, :file_length)"

      {_m2p, {file_limit, limit}, _opts} = Plug.Parsers.MULTIPART.init([])
      assert limit == 1_000_000
      assert file_limit == 8_000_000
    end

    test "length without file_length warns and copies the cap to files" do
      stderr =
        capture_io(:stderr, fn ->
          {_m2p, {file_limit, limit}, _opts} =
            Plug.Parsers.MULTIPART.init(length: 8_000_000)

          assert limit == 8_000_000
          assert file_limit == 8_000_000
        end)

      assert stderr =~
               ":length was given to Plug.Parsers.MULTIPART without :file_length"
    end

    test "setting both length and file_length does not warn" do
      stderr =
        capture_io(:stderr, fn ->
          {_m2p, {file_limit, limit}, _opts} =
            Plug.Parsers.MULTIPART.init(
              length: 1_000_000,
              file_length: 30_000_000
            )

          assert limit == 1_000_000
          assert file_limit == 30_000_000
        end)

      refute stderr =~ ":file_length"
    end

    test "a file larger than file_length is too large" do
      opts = Plug.Parsers.MULTIPART.init(length: 1_000_000, file_length: 4)

      body =
        "--b\r\ncontent-disposition: form-data; name=\"file\"; filename=\"a.txt\"\r\n\r\nHELLO\r\n--b--\r\n"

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

    test "a named file under file_length still parses to Plug.Upload" do
      opts =
        Plug.Parsers.MULTIPART.init(length: 1_000_000, file_length: 8_000_000)

      body =
        "--b\r\ncontent-disposition: form-data; name=\"file\"; filename=\"a.txt\"\r\n\r\nhello\r\n--b--\r\n"

      conn =
        :post
        |> Plug.Test.conn("/", body)
        |> Plug.Conn.put_req_header(
          "content-type",
          "multipart/form-data; boundary=b"
        )

      assert {:ok, %{"file" => %Plug.Upload{filename: "a.txt"} = upload},
              %Plug.Conn{}} =
               Plug.Parsers.MULTIPART.parse(
                 conn,
                 "multipart",
                 "form-data",
                 [],
                 opts
               )

      assert File.read!(upload.path) == "hello"
    end
  end

  describe "1.21.0 Plug.Upload tmp directory ownership" do
    test "supervisor creates a 0700 plug- directory" do
      source = File.read!(@upload_supervisor)
      assert source =~ "defp make_private_dir(root, suffix, strict?)"
      assert source =~ "File.chmod(path, 0o700)"
      assert source =~ ~S[root <> "/plug-" <> suffix]
    end

    test "random_file writes under a user-only directory" do
      path = Plug.Upload.random_file!("ysc-plug")
      # Supervisor mkdir is `/tmp/plug-<rand>` (0700); each process then
      # adds `/plug-<sec>` underneath. Other users cannot traverse the root.
      root = Path.dirname(Path.dirname(path))
      stat = File.stat!(root)
      assert (stat.mode &&& 0o777) == 0o700
      assert Path.basename(root) =~ ~r/^plug-/
      assert Path.basename(Path.dirname(path)) =~ ~r/^plug-/
    end
  end

  describe "1.21.0 RFC 9110 status phrases keep aliases" do
    test "413 is Content Too Large and request_entity_too_large still maps" do
      source = File.read!(@status_src)
      assert source =~ "{413, :request_entity_too_large}"
      assert Plug.Conn.Status.reason_phrase(413) == "Content Too Large"
      assert Plug.Conn.Status.reason_atom(413) == :content_too_large
      assert Plug.Conn.Status.code(:content_too_large) == 413
      assert Plug.Conn.Status.code(:request_entity_too_large) == 413
    end
  end

  describe "1.21.0 QUERY method is unused here" do
    test "CSRF treats QUERY as unprotected and parsers accept it" do
      csrf_src = File.read!(@csrf_src)
      assert csrf_src =~ ~s|@unprotected_methods ~w(QUERY HEAD GET OPTIONS)|

      assert File.read!(@parsers_src) =~
               ~s|@methods ~w(QUERY POST PUT PATCH DELETE)|

      assert File.read!(@router_src) =~
               "defmacro query(path, options, contents \\\\ [])"

      refute File.read!(@router) =~ "defmacro query("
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
      opts = Plug.Parsers.MULTIPART.init(length: 100, file_length: 8_000_000)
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
      opts = Plug.Parsers.MULTIPART.init(length: 100, file_length: 8_000_000)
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
