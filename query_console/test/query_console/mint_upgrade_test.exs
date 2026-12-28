defmodule QueryConsole.MintUpgradeTest do
  @moduledoc """
  Guards the mint 1.11.0 → 1.12.0 upgrade.

  1.12.0 is a minor. It patches six CVEs. 1.12.2 patches
  EEF-CVE-2026-155482. Do not add them to `ignore_advisories`. Query
  Console reaches mint through Finch and Req (`Req.post/2` for SSO
  token exchange). Public connect / stream APIs are unchanged. Finch
  still lists mint `~> 1.8`, so mix.exs keeps an override pin. mint
  1.12.0 still requires hpax `~> 1.1` (1.1.1 is the security floor);
  we do not call HPAX.

  * CVE-2026-144982 — default `partial_chain` never anchors on the
    server's own certificate.
  * CVE-2026-140329 — HTTP/2 CONTINUATION fragments are copied.
  * CVE-2026-134902 — incomplete HTTP/1 lines are not reparsed.
  * CVE-2026-143856 — default `send_timeout` 30s.
  * CVE-2026-144881 — linear collection of connection headers.
  * CVE-2026-142018 — short-body errors omit huge content-length.

  1.11.0 still covers CVE-2026-91043 / 92103 / 94194.
  """
  use ExUnit.Case, async: true

  @mix_exs Path.expand("../../mix.exs", __DIR__)
  @mix_lock Path.expand("../../mix.lock", __DIR__)
  @http1 Path.expand("../../deps/mint/lib/mint/http1.ex", __DIR__)
  @http2 Path.expand("../../deps/mint/lib/mint/http2.ex", __DIR__)
  @frame Path.expand("../../deps/mint/lib/mint/http2/frame.ex", __DIR__)
  @ssl Path.expand("../../deps/mint/lib/mint/core/transport/ssl.ex", __DIR__)
  @tcp Path.expand("../../deps/mint/lib/mint/core/transport/tcp.ex", __DIR__)
  @changelog Path.expand("../../deps/mint/CHANGELOG.md", __DIR__)
  @parsing Path.expand("../../deps/mint/lib/mint/parsing_tools.ex", __DIR__)
  @sso_src Path.expand("../../lib/query_console/sso.ex", __DIR__)

  setup_all do
    {:ok, _} = Application.ensure_all_started(:mint)
    {:module, Mint.HTTP} = Code.ensure_loaded(Mint.HTTP)
    {:module, Mint.HTTP1} = Code.ensure_loaded(Mint.HTTP1)
    {:module, Mint.HTTP2} = Code.ensure_loaded(Mint.HTTP2)
    {:module, Mint.HTTP2.Frame} = Code.ensure_loaded(Mint.HTTP2.Frame)
    {:module, Mint.ParsingTools} = Code.ensure_loaded(Mint.ParsingTools)
    {:module, Req} = Code.ensure_loaded(Req)
    :ok
  end

  describe "1.12.0 Hex lock and public APIs" do
    test "locks the Hex package to 1.12.0" do
      assert to_string(Application.spec(:mint, :vsn)) == "1.12.2"
    end

    test "mix.exs pins the patched floor" do
      mix_exs = File.read!(@mix_exs)
      assert mix_exs =~ ~s({:mint, "~> 1.12.0", override: true})
      refute mix_exs =~ ~s({:mint, "~> 1.11.0", override: true})
    end

    test "companion hpax lock is 1.1.1 as required by mint 1.12" do
      lock = File.read!(@mix_lock)
      assert lock =~ ~s|"mint": {:hex, :mint, "1.12.2"|
      refute lock =~ ~s|"mint": {:hex, :mint, "1.11.0"|
      assert lock =~ ~s|"hpax": {:hex, :hpax, "1.1.1"|
    end

    test "connect and stream APIs Finch and Req use still exist" do
      assert function_exported?(Mint.HTTP, :connect, 3)
      assert function_exported?(Mint.HTTP, :connect, 4)
      assert function_exported?(Mint.HTTP, :request, 5)
      assert function_exported?(Mint.HTTP, :stream, 2)
      assert function_exported?(Mint.HTTP, :stream_request_body, 3)
      assert function_exported?(Mint.HTTP, :close, 1)
      assert function_exported?(Mint.HTTP1, :connect, 3)
      assert function_exported?(Mint.HTTP2, :connect, 3)
      assert function_exported?(Req, :post, 2)
    end

    test "SSO still exchanges tokens with Req.post, not Mint" do
      sso = File.read!(@sso_src)
      assert sso =~ "Req.post(conf.token_url, json: body)"
      refute sso =~ "Mint."
    end
  end

  describe "1.12.2 changelog" do
    test "documents CVE-2026-155482" do
      changelog = File.read!(@changelog)

      v1122 =
        changelog
        |> String.split("\n## ")
        |> Enum.find(&String.starts_with?(&1, "v1.12.2"))

      assert v1122
      assert v1122 =~ "CVE-2026-155482"
      assert v1122 =~ "GHSA-342q-p7p7-qqcm"
    end
  end

  describe "1.12.0 changelog" do
    test "documents the six CVEs" do
      changelog = File.read!(@changelog)

      v1120 =
        changelog
        |> String.split("\n## ")
        |> Enum.find(&String.starts_with?(&1, "v1.12.0"))

      assert v1120
      assert v1120 =~ "CVE-2026-144982"
      assert v1120 =~ "CVE-2026-140329"
      assert v1120 =~ "CVE-2026-134902"
      assert v1120 =~ "CVE-2026-143856"
      assert v1120 =~ "CVE-2026-144881"
      assert v1120 =~ "CVE-2026-142018"
    end
  end

  describe "1.12.0 security patches" do
    test "partial_chain drops the peer and requires a CA or self-signed" do
      source = File.read!(@ssl)
      assert source =~ "|> Enum.drop(-1)"
      assert source =~ "ca_certificate?(cacert)"
    end

    test "HTTP/2 header fragments are copied" do
      source = File.read!(@http2)
      assert source =~ ":binary.copy(hbf)"
      assert source =~ "hbf_acc <> hbf_chunk"
    end

    test "incomplete HTTP/1 lines append without reparsing" do
      source = File.read!(@http1)
      assert source =~ "pending_line: kind"
      assert source =~ "conn.buffer <> data"
    end

    test "TCP and TLS default send_timeout is 30s" do
      assert File.read!(@tcp) =~ "send_timeout: 30_000"
      assert File.read!(@ssl) =~ "send_timeout: 30_000"
    end

    test "connection tokens prepend and transfer-encoding conses" do
      source = File.read!(@http1)
      assert source =~ "connection_header ++ connection"
      assert source =~ "[value | List.wrap(transfer_encoding)]"
    end

    test "short-body errors omit the content-length integer" do
      source = File.read!(@http2)

      refute source =~
               "content-length header value is \#{stream.content_length}"
    end
  end

  describe "EEF-CVE-2026-155482 content-length is a 64-bit bound" do
    test "ParsingTools rejects more than 20 digits and values above u64 max" do
      source = File.read!(@parsing)
      assert source =~ "@max_content_length 0xFFFFFFFFFFFFFFFF"
      assert source =~ "@max_content_length_digits 20"

      assert {:ok, 0} = Mint.ParsingTools.parse_content_length("0")

      assert {:error, {:invalid_content_length_header, "18446744073709551616"}} =
               Mint.ParsingTools.parse_content_length("18446744073709551616")
    end
  end

  describe "EEF-CVE-2026-92103 HTTP/2 frame length before buffering" do
    test "decode_next rejects an oversized declared length with no payload" do
      # 24-bit length 1_000_000, DATA, flags 0, stream 1 — header only.
      header = <<1_000_000::24, 0x00, 0x00, 0::1, 1::31>>

      assert {:error, :payload_too_big} =
               Mint.HTTP2.Frame.decode_next(header, 16_384)
    end

    test "frame decoder checks length against max_frame_size before matching payload" do
      source = File.read!(@frame)

      assert source =~
               "def decode_next(<<length::24, _header::binary-size(6), _rest::binary>>, max_frame_size)"

      assert source =~ "when length > max_frame_size do"
      assert source =~ "{:error, :payload_too_big}"
    end
  end

  describe "EEF-CVE-2026-91043 decoded header list size" do
    test "HTTP/2 checks decoded headers against client max_header_list_size" do
      source = File.read!(@http2)
      assert source =~ "error = header_list_size_error(conn, headers) ->"
      assert source =~ "defp header_list_size_error(conn, headers) do"
      assert source =~ "max_size = conn.client_settings.max_header_list_size"
    end
  end

  describe "EEF-CVE-2026-94194 chunked as final transfer coding" do
    test "HTTP/1 uses chunked framing only when chunked is last" do
      source = File.read!(@http1)
      assert source =~ ~s|if List.last(codings) == "chunked" do|
      assert source =~ "{:ok, {:chunked, nil}}"
      assert source =~ "{:ok, :until_closed}"
    end
  end
end
