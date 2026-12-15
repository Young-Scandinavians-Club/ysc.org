defmodule Ysc.PostgrexUpgradeTest do
  @moduledoc """
  Guards the postgrex 0.23.0 → 0.23.1 upgrade.

  Hex retired 0.23.0 (`mix hex.audit` "Security issue when using SCRAM
  authentication"). 0.23.1 patches:

  * Reject SCRAM iteration counts below 1. Postgres can store a SCRAM
    secret with `i=0` and send that count during authentication; 0.23.0
    then looped forever in PBKDF2. 0.23.1 returns
    `{:error, %Postgrex.Error{}}` and uses `:crypto.pbkdf2_hmac/5`.
  * CVE-2026-151446 — `channel_binding: :require` now waits for a
    verified `SCRAM-SHA-256-PLUS` SASLFinal before accepting
    `AuthenticationOk`, so a server cannot finish auth without channel
    binding.

  We reach Postgres through Ecto / Postgrex (`Ysc.Repo`) and do not set
  `channel_binding: :require`. Public query APIs are unchanged. Do not
  add this CVE to `ignore_advisories`.
  """
  use ExUnit.Case, async: true

  @mix_exs Path.expand("../../mix.exs", __DIR__)
  @mix_lock Path.expand("../../mix.lock", __DIR__)
  @changelog Path.expand("../../deps/postgrex/CHANGELOG.md", __DIR__)
  @scram_src Path.expand("../../deps/postgrex/lib/postgrex/scram.ex", __DIR__)
  @protocol_src Path.expand(
                  "../../deps/postgrex/lib/postgrex/protocol.ex",
                  __DIR__
                )

  @scram_opts [password: "pw"]
  @scram_cb {"SCRAM-SHA-256", "n,,", ""}

  setup_all do
    {:ok, _} = Application.ensure_all_started(:postgrex)
    {:module, Postgrex} = Code.ensure_loaded(Postgrex)
    {:module, Postgrex.Error} = Code.ensure_loaded(Postgrex.Error)
    {:module, Postgrex.SCRAM} = Code.ensure_loaded(Postgrex.SCRAM)
    :ok
  end

  describe "0.23.1 Hex lock and public APIs" do
    test "locks the Hex package to 0.23.1" do
      assert to_string(Application.spec(:postgrex, :vsn)) == "0.23.1"
    end

    test "mix.exs pins the patched floor" do
      mix_exs = File.read!(@mix_exs)
      assert mix_exs =~ ~s({:postgrex, "~> 0.23.1"})
      refute mix_exs =~ ~s({:postgrex, "~> 0.23.0"})
      refute mix_exs =~ ~s({:postgrex, "~> 0.22"})
    end

    test "companion lock is 0.23.1" do
      lock = File.read!(@mix_lock)
      assert lock =~ ~s|"postgrex": {:hex, :postgrex, "0.23.1"|
      refute lock =~ ~s|"postgrex": {:hex, :postgrex, "0.23.0"|
    end

    test "does not ignore the patched postgrex advisory" do
      mix_exs = File.read!(@mix_exs)

      ignore =
        mix_exs
        |> String.split("ignore_advisories: [", parts: 2)
        |> Enum.at(1)
        |> String.split("]", parts: 2)
        |> hd()

      refute ignore =~ "EEF-CVE-2026-151446"
      refute ignore =~ "CVE-2026-151446"
    end

    test "query APIs we use still exist" do
      assert function_exported?(Postgrex, :start_link, 1)
      assert function_exported?(Postgrex, :query, 3)
      assert function_exported?(Postgrex, :query, 4)
      assert function_exported?(Postgrex, :query!, 3)
      assert function_exported?(Postgrex, :query!, 4)
    end
  end

  describe "0.23.1 changelog" do
    test "documents the SCRAM retirement fixes and has no Breaking heading" do
      changelog = File.read!(@changelog)

      v0231 =
        changelog
        |> String.split("\n## ")
        |> Enum.find(&String.starts_with?(&1, "v0.23.1"))

      assert v0231
      refute v0231 =~ "Breaking"
      assert v0231 =~ "CVE-2026-151446"
      assert v0231 =~ "Reject SCRAM iteration counts below 1"
      assert v0231 =~ "Enforce require channel binding"
    end
  end

  describe "SCRAM iteration count below 1" do
    test "client_final rejects i=0 without entering PBKDF2" do
      server_first =
        "r=#{String.duplicate("a", 32)},s=#{Base.encode64("salt")},i=0"

      assert {:error,
              %Postgrex.Error{
                message: "malformed SCRAM message (invalid iteration count)"
              }} =
               Postgrex.SCRAM.client_final(server_first, @scram_cb, @scram_opts)
    end

    test "client_final still builds a proof for a positive iteration count" do
      server_first =
        "r=#{String.duplicate("a", 32)},s=#{Base.encode64("salt")},i=4096"

      assert {:ok, {iodata, scram_state}} =
               Postgrex.SCRAM.client_final(server_first, @scram_cb, @scram_opts)

      message = IO.iodata_to_binary(iodata)
      assert message =~ "c="
      assert message =~ "p="
      assert scram_state.iterations == 4096
      assert scram_state.verified == false
    end

    test "salted password uses crypto pbkdf2_hmac" do
      source = File.read!(@scram_src)
      assert source =~ "if server_i < 1 do"
      assert source =~ ":crypto.pbkdf2_hmac(:sha256"
      refute source =~ "defp iterate("
    end
  end

  describe "CVE-2026-151446 require channel binding" do
    test "AuthenticationOk is accepted only after a verified PLUS exchange" do
      source = File.read!(@protocol_src)

      assert source =~
               "if status.channel_binding == :require and not channel_bound?(s) do"

      assert source =~
               ~s|defp channel_bound?(%{scram_cb: {"SCRAM-SHA-256-PLUS", _, _}, scram: %{verified: true}})|

      assert source =~ "auth_recv(%{s | scram: %{s.scram | verified: true}}"
    end
  end
end
