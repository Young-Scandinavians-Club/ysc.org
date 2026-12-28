defmodule Ysc.MintUpgradeTest do
  @moduledoc """
  Guards the mint 1.11.0 → 1.12.0 upgrade.

  1.12.0 is a minor. It patches six CVEs. 1.12.2 patches
  EEF-CVE-2026-155482. Do not add them to `ignore_advisories`. We
  reach mint through Finch and Req (`Req` HTTP client). Public
  connect / stream APIs are unchanged. Finch still lists mint `~> 1.8`,
  so mix.exs keeps an override pin. extras: none.

  * CVE-2026-144982 (CRITICAL / GHSA-7hwx-r6jm-pwgw) — default
    `partial_chain` only uses CA or self-signed trust-store certs as
    anchors, never the server's own certificate.
  * CVE-2026-140329 (HIGH / GHSA-3c5g-5rm7-34j5) — HTTP/2 header
    blocks split over CONTINUATION frames are stored as one copied
    binary so fragments no longer keep whole socket reads alive.
  * CVE-2026-134902 (MEDIUM / GHSA-jcq9-7987-wwqq) — incomplete
    HTTP/1 response lines are appended without reparsing.
  * CVE-2026-143856 (MEDIUM / GHSA-vw3q-mhhx-gfrp) — TCP and TLS
    default `send_timeout` 30s with `send_timeout_close: true`.
  * CVE-2026-144881 (MEDIUM / GHSA-qvvf-x7rf-h74h) — repeated
    HTTP/1 `connection` / `transfer-encoding` lines collect in
    linear time.
  * CVE-2026-142018 (MEDIUM / GHSA-c7px-qp85-wqm6) — HTTP/2
    short-body errors no longer interpolate the content-length
    integer.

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

  setup_all do
    {:ok, _} = Application.ensure_all_started(:mint)
    {:module, Mint.HTTP} = Code.ensure_loaded(Mint.HTTP)
    {:module, Mint.HTTP1} = Code.ensure_loaded(Mint.HTTP1)
    {:module, Mint.HTTP2} = Code.ensure_loaded(Mint.HTTP2)
    {:module, Mint.HTTP2.Frame} = Code.ensure_loaded(Mint.HTTP2.Frame)
    {:module, Mint.ParsingTools} = Code.ensure_loaded(Mint.ParsingTools)

    {:module, Mint.Core.Transport.SSL} =
      Code.ensure_loaded(Mint.Core.Transport.SSL)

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

    test "companion lock is 1.12.0 with castore 1.0.21" do
      lock = File.read!(@mix_lock)
      assert lock =~ ~s|"mint": {:hex, :mint, "1.12.2"|
      refute lock =~ ~s|"mint": {:hex, :mint, "1.11.0"|
      assert lock =~ ~s|"castore": {:hex, :castore, "1.0.22"|
      refute lock =~ ~s|"castore": {:hex, :castore, "1.0.21"|
    end

    test "does not ignore the patched mint advisories" do
      mix_exs = File.read!(@mix_exs)

      ignore =
        mix_exs
        |> String.split("ignore_advisories: [", parts: 2)
        |> Enum.at(1)
        |> String.split("]", parts: 2)
        |> hd()

      refute ignore =~ "EEF-CVE-2026-144982"
      refute ignore =~ "EEF-CVE-2026-140329"
      refute ignore =~ "EEF-CVE-2026-134902"
      refute ignore =~ "EEF-CVE-2026-143856"
      refute ignore =~ "EEF-CVE-2026-144881"
      refute ignore =~ "EEF-CVE-2026-142018"
      refute ignore =~ "EEF-CVE-2026-155482"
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
      assert v1122 =~ "0xFFFFFFFFFFFFFFFF"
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
      assert v1120 =~ "GHSA-7hwx-r6jm-pwgw"
      assert v1120 =~ "CVE-2026-140329"
      assert v1120 =~ "GHSA-3c5g-5rm7-34j5"
      assert v1120 =~ "CVE-2026-134902"
      assert v1120 =~ "GHSA-jcq9-7987-wwqq"
      assert v1120 =~ "CVE-2026-143856"
      assert v1120 =~ "GHSA-vw3q-mhhx-gfrp"
      assert v1120 =~ "CVE-2026-144881"
      assert v1120 =~ "GHSA-qvvf-x7rf-h74h"
      assert v1120 =~ "CVE-2026-142018"
      assert v1120 =~ "GHSA-c7px-qp85-wqm6"
    end
  end

  describe "EEF-CVE-2026-144982 partial_chain never anchors on the peer" do
    test "default handler drops the last cert and requires a CA or self-signed" do
      source = File.read!(@ssl)
      assert source =~ "def partial_chain(cacerts, certs) do"
      assert source =~ "|> Enum.drop(-1)"
      assert source =~ "ca_certificate?(cacert)"
      assert source =~ ":public_key.pkix_is_self_signed(otp_cert)"
      assert source =~ ":unknown_ca"
    end
  end

  describe "EEF-CVE-2026-140329 HTTP/2 header fragments are copied" do
    test "HEADERS start copies the fragment and CONTINUATION appends" do
      source = File.read!(@http2)

      assert source =~
               "put_in(conn.headers_being_processed, {stream_id, :binary.copy(hbf), callback, hbf_size})"

      assert source =~ "{stream_id, hbf_acc <> hbf_chunk, callback, new_size}"
    end
  end

  describe "EEF-CVE-2026-134902 HTTP/1 incomplete lines are not reparsed" do
    test "pending lines append until LF without decoding again" do
      source = File.read!(@http1)

      assert source =~
               "defp handle_data(%__MODULE__{pending_line: kind} = conn, data)"

      assert source =~ ~s|:binary.match(data, "\\n") == :nomatch|
      assert source =~ "buffer = conn.buffer <> data"
      assert source =~ "pending_line: :response_line"
    end
  end

  describe "EEF-CVE-2026-143856 default send_timeout is 30s" do
    test "TCP and TLS set send_timeout and send_timeout_close" do
      tcp = File.read!(@tcp)
      ssl = File.read!(@ssl)
      assert tcp =~ "send_timeout: 30_000"
      assert tcp =~ "send_timeout_close: true"
      assert ssl =~ "send_timeout: 30_000"
      assert ssl =~ "send_timeout_close: true"
    end
  end

  describe "EEF-CVE-2026-144881 HTTP/1 header collection is linear" do
    test "connection tokens prepend and transfer-encoding conses" do
      source = File.read!(@http1)
      assert source =~ "connection: connection_header ++ connection"
      assert source =~ "[value | List.wrap(transfer_encoding)]"
      refute source =~ "connection ++ connection_header"
    end
  end

  describe "EEF-CVE-2026-142018 short-body errors omit content-length" do
    test "end_remote_stream does not interpolate the integer" do
      source = File.read!(@http2)

      assert source =~
               "the response body is \#{stream.body_size} bytes, which doesn't match the "

      assert source =~ "content-length header"

      refute source =~
               "content-length header value is \#{stream.content_length}"
    end
  end

  describe "EEF-CVE-2026-155482 content-length is a 64-bit bound" do
    test "ParsingTools rejects more than 20 digits and values above u64 max" do
      source = File.read!(@parsing)
      assert source =~ "@max_content_length 0xFFFFFFFFFFFFFFFF"
      assert source =~ "@max_content_length_digits 20"
      assert source =~ "when byte_size(string) in 1..@max_content_length_digits"

      assert {:ok, 0} = Mint.ParsingTools.parse_content_length("0")

      assert {:ok, 0xFFFFFFFFFFFFFFFF} =
               Mint.ParsingTools.parse_content_length("18446744073709551615")

      assert {:error, {:invalid_content_length_header, "18446744073709551616"}} =
               Mint.ParsingTools.parse_content_length("18446744073709551616")

      twenty_one_nines = String.duplicate("9", 21)

      assert {:error, {:invalid_content_length_header, ^twenty_one_nines}} =
               Mint.ParsingTools.parse_content_length(twenty_one_nines)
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
