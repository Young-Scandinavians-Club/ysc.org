defmodule Ysc.ExAwsUpgradeTest do
  @moduledoc """
  Guards the ex_aws 2.8.1 → 2.8.3 and ex_aws_s3 2.6.0 → 2.6.1 upgrades.

  2.8.2 (the production fix for this app):

  * `ExAws.Request.Req` sends `""` as `nil` so bodyless GET/HEAD/DELETE
    keep their method. Req treats a non-nil body as a request body and
    used to rewrite those into POST, which broke SigV4
    (https://github.com/ex-aws/ex_aws/issues/1246). We use
    `ExAws.Request.Req` for every ExAws call (`config :ex_aws,
    http_client: ExAws.Request.Req`), including `head_object/2` in
    `YscWeb.Workers.EventPhotoUploadWorker` and `delete_object/2`.
  * `:redirect` and `:receive_timeout` already on `:req_opts` are kept
    (`Keyword.put_new/3`). Test config sets `:req_opts` to HTTP/1 only.
  * Hackney HEAD returns a 3-tuple; unused (we do not use the hackney
    client). `client_error/2` no longer calls `json_codec.decode(nil)`.
  * Elixir floor is 1.17 / OTP 27 (we are 1.20 / OTP 27–28).

  2.8.3: JSON operations no longer send an empty `x-amz-content-sha256`
  (Amazon Location Places). We only call S3.

  2.6.1: `delete_multiple_objects/3` sends `delete` as a sub-resource so
  the 2.8.0 path encoder does not treat `/?delete` as a key. We call
  `delete_object/2`, not `delete_multiple_objects/3`. Elixir floor 1.17.

  2.8.0/2.6.0 security patches still apply (IMDSv2 redirects, S3 key
  `..` / `?`, bucket-as-host, XML/header injection). Do not add those
  CVEs to `ignore_advisories`. extras: none — restore castore 1.0.21,
  telemetry 1.4.2, nimble_options 1.1.1, nimble_pool 1.1.0.
  """
  use ExUnit.Case, async: true

  alias Ysc.ExAwsUpgradeTest.ReqMethodStub

  @mix_exs Path.expand("../../mix.exs", __DIR__)
  @mix_lock Path.expand("../../mix.lock", __DIR__)
  @ex_aws_changelog Path.expand("../../deps/ex_aws/CHANGELOG.md", __DIR__)
  @ex_aws_s3_mix Path.expand("../../deps/ex_aws_s3/mix.exs", __DIR__)
  @ex_aws_mix Path.expand("../../deps/ex_aws/mix.exs", __DIR__)
  @token_provider Path.expand(
                    "../../deps/ex_aws/lib/ex_aws/instance_meta_token_provider.ex",
                    __DIR__
                  )
  @s3_operation Path.expand(
                  "../../deps/ex_aws/lib/ex_aws/operation/s3.ex",
                  __DIR__
                )
  @json_operation Path.expand(
                    "../../deps/ex_aws/lib/ex_aws/operation/json.ex",
                    __DIR__
                  )
  @s3_utils Path.expand("../../deps/ex_aws_s3/lib/ex_aws/s3/utils.ex", __DIR__)
  @s3_lib Path.expand("../../deps/ex_aws_s3/lib/ex_aws/s3.ex", __DIR__)
  @req_adapter Path.expand(
                 "../../deps/ex_aws/lib/ex_aws/request/req.ex",
                 __DIR__
               )
  @hackney_adapter Path.expand(
                     "../../deps/ex_aws/lib/ex_aws/request/hackney.ex",
                     __DIR__
                   )
  @request_src Path.expand("../../deps/ex_aws/lib/ex_aws/request.ex", __DIR__)
  @config_exs Path.expand("../../config/config.exs", __DIR__)
  @event_photo_worker Path.expand(
                        "../../lib/ysc_web/workers/event_photo_upload_worker.ex",
                        __DIR__
                      )
  @avatar_cleanup Path.expand(
                    "../../lib/ysc_web/workers/avatar_cleanup_worker.ex",
                    __DIR__
                  )

  @ignored_cves [
    "EEF-CVE-2026-59697",
    "EEF-CVE-2026-59698",
    "EEF-CVE-2026-62269",
    "EEF-CVE-2026-120720",
    "EEF-CVE-2026-131902",
    "EEF-CVE-2026-62273",
    "EEF-CVE-2026-63581",
    "EEF-CVE-2026-63582",
    "EEF-CVE-2026-63583",
    "EEF-CVE-2026-65621",
    "EEF-CVE-2026-63585",
    "EEF-CVE-2026-63584"
  ]

  setup context do
    Req.Test.set_req_test_from_context(context)
    :ok
  end

  setup_all do
    {:ok, _} = Application.ensure_all_started(:ex_aws)
    {:ok, _} = Application.ensure_all_started(:ex_aws_s3)
    {:ok, _} = Application.ensure_all_started(:req)
    {:module, ExAws} = Code.ensure_loaded(ExAws)
    {:module, ExAws.S3} = Code.ensure_loaded(ExAws.S3)
    {:module, ExAws.Request.Req} = Code.ensure_loaded(ExAws.Request.Req)
    :ok
  end

  describe "2.8.3 / 2.6.1 Hex locks" do
    test "locks ex_aws to 2.8.3 and ex_aws_s3 to 2.6.1" do
      assert to_string(Application.spec(:ex_aws, :vsn)) == "2.8.3"
      assert to_string(Application.spec(:ex_aws_s3, :vsn)) == "2.6.1"
    end

    test "mix.exs pins the 2.8.3 / 2.6.1 floors" do
      mix_exs = File.read!(@mix_exs)
      assert mix_exs =~ ~s({:ex_aws, "~> 2.8.3"})
      assert mix_exs =~ ~s({:ex_aws_s3, "~> 2.6.1"})
      refute mix_exs =~ ~s({:ex_aws, "~> 2.8"})
      refute mix_exs =~ ~s({:ex_aws_s3, "~> 2.6"})
    end

    test "companion lock is 2.8.3 / 2.6.1 and extras stay put" do
      lock = File.read!(@mix_lock)
      assert lock =~ ~s|"ex_aws": {:hex, :ex_aws, "2.8.3"|
      assert lock =~ ~s|"ex_aws_s3": {:hex, :ex_aws_s3, "2.6.1"|
      refute lock =~ ~s|"ex_aws": {:hex, :ex_aws, "2.8.1"|
      refute lock =~ ~s|"ex_aws": {:hex, :ex_aws, "2.8.2"|
      refute lock =~ ~s|"ex_aws_s3": {:hex, :ex_aws_s3, "2.6.0"|
      assert lock =~ ~s|"castore": {:hex, :castore, "1.0.21"|
      assert lock =~ ~s|"telemetry": {:hex, :telemetry, "1.4.2"|
      assert lock =~ ~s|"nimble_options": {:hex, :nimble_options, "1.1.1"|
      assert lock =~ ~s|"nimble_pool": {:hex, :nimble_pool, "1.1.0"|
      assert lock =~ ~s|"phoenix_template": {:hex, :phoenix_template, "1.0.4"|
      assert lock =~ ~s|"hackney": {:hex, :hackney, "4.10.2"|
    end

    test "does not ignore the patched ex_aws advisories" do
      mix_exs = File.read!(@mix_exs)

      ignore =
        mix_exs
        |> String.split("ignore_advisories: [", parts: 2)
        |> Enum.at(1)
        |> String.split("]", parts: 2)
        |> hd()

      Enum.each(@ignored_cves, fn cve ->
        refute ignore =~ cve
      end)
    end

    test "request and S3 APIs we use still exist" do
      {:module, ExAws} = Code.ensure_loaded(ExAws)
      {:module, ExAws.S3} = Code.ensure_loaded(ExAws.S3)
      assert function_exported?(ExAws, :request, 1)
      assert function_exported?(ExAws, :request, 2)
      assert function_exported?(ExAws.S3, :put_object, 3)
      assert function_exported?(ExAws.S3, :get_object, 2)
      assert function_exported?(ExAws.S3, :head_object, 2)
      assert function_exported?(ExAws.S3, :delete_object, 2)
      assert function_exported?(ExAws.S3, :presigned_url, 5)
      assert function_exported?(ExAws.S3, :upload, 3)
    end

    test "both packages require Elixir 1.17" do
      assert File.read!(@ex_aws_mix) =~ ~s(elixir: "~> 1.17")
      assert File.read!(@ex_aws_s3_mix) =~ ~s(elixir: "~> 1.17")
    end
  end

  describe "2.8.2 / 2.8.3 changelogs" do
    test "ex_aws documents the Req GET rewrite and JSON sha256 fixes" do
      changelog = File.read!(@ex_aws_changelog)
      assert changelog =~ "v2.8.3"
      assert changelog =~ "v2.8.2"
      assert changelog =~ "v2.8.1"
      assert changelog =~ "v2.8.0"

      sections = String.split(changelog, "v2.")

      v282 = Enum.find(sections, &String.starts_with?(&1, "8.2 "))
      assert v282
      assert v282 =~ "Req client rewriting bodyless `GET` requests into `POST`"
      assert v282 =~ "Don't clobber `:redirect` and `:receive_timeout`"
      assert v282 =~ "CaseClauseError"
      assert v282 =~ "Gracefully handle error responses with a"
      refute v282 =~ "Breaking"

      v283 = Enum.find(sections, &String.starts_with?(&1, "8.3 "))
      assert v283
      assert v283 =~ "x-amz-content-sha256"
      refute v283 =~ "Breaking"
    end

    test "ex_aws_s3 2.6.1 ships the delete sub-resource" do
      mix = File.read!(@ex_aws_s3_mix)
      assert mix =~ ~s(@version "2.6.1")

      source = File.read!(@s3_lib)
      assert source =~ ~s(request(:post, bucket, "/",)
      assert source =~ ~s(resource: "delete")
      refute source =~ ~s(request(:post, bucket, "/?delete")
    end
  end

  describe "2.8.2 Req adapter" do
    test "normalizes empty bodies to nil and keeps req_opts with put_new" do
      source = File.read!(@req_adapter)

      assert source =~
               "defp normalize_body(body) when body in [nil, \"\"], do: nil"

      assert source =~ "body: normalize_body(body)"
      assert source =~ "Keyword.put_new(opts, :redirect, follow)"
      assert source =~ "Keyword.put_new(opts, :receive_timeout, recv_timeout)"
      refute source =~ "Keyword.put(opts, :redirect, follow)"
      refute source =~ "Keyword.put(opts, :receive_timeout, recv_timeout)"
    end

    test "hackney HEAD 3-tuple is handled (unused client)" do
      source = File.read!(@hackney_adapter)
      assert source =~ "{:ok, status, headers} ->"
      assert source =~ "body: nil"
    end

    test "client_error does not decode a nil body" do
      source = File.read!(@request_src)
      assert source =~ "def client_error(%{status_code: status, body: nil}"
    end

    test "JSON operations no longer send an empty x-amz-content-sha256" do
      source = File.read!(@json_operation)
      refute source =~ ~s({"x-amz-content-sha256", ""})
    end

    test "bodyless GET stays GET instead of being rewritten to POST" do
      Req.Test.stub(ReqMethodStub, fn conn ->
        send(self(), {:ex_aws_req_method, conn.method})
        Plug.Conn.send_resp(conn, 200, "ok")
      end)

      assert {:ok, %{status_code: 200, body: "ok"}} =
               ExAws.Request.Req.request(
                 :get,
                 "http://example.com/object",
                 "",
                 [],
                 plug: {Req.Test, ReqMethodStub}
               )

      assert_received {:ex_aws_req_method, "GET"}
    end

    test "bodyless HEAD stays HEAD" do
      Req.Test.stub(ReqMethodStub, fn conn ->
        send(self(), {:ex_aws_req_method, conn.method})
        Plug.Conn.send_resp(conn, 200, "")
      end)

      assert {:ok, %{status_code: 200}} =
               ExAws.Request.Req.request(
                 :head,
                 "http://example.com/object",
                 "",
                 [],
                 plug: {Req.Test, ReqMethodStub}
               )

      assert_received {:ex_aws_req_method, "HEAD"}
    end

    test "PUT with a body stays PUT" do
      Req.Test.stub(ReqMethodStub, fn conn ->
        send(self(), {:ex_aws_req_method, conn.method})
        Plug.Conn.send_resp(conn, 200, "stored")
      end)

      assert {:ok, %{status_code: 200, body: "stored"}} =
               ExAws.Request.Req.request(
                 :put,
                 "http://example.com/object",
                 "payload",
                 [],
                 plug: {Req.Test, ReqMethodStub}
               )

      assert_received {:ex_aws_req_method, "PUT"}
    end
  end

  describe "app usage" do
    test "ExAws still uses the Req HTTP client" do
      config = File.read!(@config_exs)
      assert config =~ "http_client: ExAws.Request.Req"
    end

    test "event photo worker still HEADs objects through ExAws" do
      source = File.read!(@event_photo_worker)
      assert source =~ "ExAws.S3.head_object(s3_key)"
      assert source =~ "ExAws.request()"
    end

    test "avatar cleanup still deletes objects through ExAws" do
      source = File.read!(@avatar_cleanup)
      assert source =~ "ExAws.S3.delete_object(key)"
      assert source =~ "ExAws.request()"
    end
  end

  describe "2.8.0 / 2.6.0 security patches still apply" do
    test "ex_aws documents the 2026-11-24 CVEs" do
      changelog = File.read!(@ex_aws_changelog)
      assert changelog =~ "GHSA-mww9-g5mj-j664"
      assert changelog =~ "GHSA-96q9-mcc7-hqj8"
      assert changelog =~ "GHSA-rcv9-2jx2-63xh"
      assert changelog =~ "no longer follows HTTP redirects"
    end

    test "IMDSv2 token request disables redirect following" do
      source = File.read!(@token_provider)
      assert source =~ "follow_redirect: false"
    end

    test "virtual-host S3 operations validate the bucket name" do
      source = File.read!(@s3_operation)
      assert source =~ "bucket_as_host_allowlist"
    end

    test "S3 utils XML-escape caller-supplied values" do
      source = File.read!(@s3_utils)
      assert source =~ "xml_escape" or source =~ "escape_xml"
    end
  end
end
