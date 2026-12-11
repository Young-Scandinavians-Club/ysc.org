defmodule Ysc.HpaxUpgradeTest do
  @moduledoc """
  Guards the hpax 1.1.0 → 1.1.1 upgrade.

  1.1.1 patches three MEDIUM advisories. Do not add them to
  `ignore_advisories`. mint lists hpax `~> 1.1`; we do not call HPAX.
  Finch/Req still reach mint for HTTP/2.

  * CVE-2026-144493 (GHSA-w8f2-6855-r9xf) — `HPAX.decode/2` copies
    string literals before adding them to the dynamic table, so a
    65-byte raw value no longer keeps the whole socket read alive.
  * CVE-2026-129527 (GHSA-7989-xcgc-c464) — `:never_store` headers
    encode as never-indexed literals that reference only the static
    table, so encoded size no longer shows whether a matching value is
    already in the dynamic table. Mint does not use `:never_store`.
  * CVE-2026-139970 (GHSA-q77q-96f5-6mh9) — `HPAX.resize/2` no longer
    grows an encoding table past the `max_table_size` given to
    `HPAX.new/2`. Mint already caps the value it passes at 4,096.
  """
  use ExUnit.Case, async: true

  @mix_exs Path.expand("../../mix.exs", __DIR__)
  @mix_lock Path.expand("../../mix.lock", __DIR__)
  @changelog Path.expand("../../deps/hpax/CHANGELOG.md", __DIR__)
  @hpax_src Path.expand("../../deps/hpax/lib/hpax.ex", __DIR__)
  @table_src Path.expand("../../deps/hpax/lib/hpax/table.ex", __DIR__)

  setup_all do
    {:ok, _} = Application.ensure_all_started(:hpax)
    {:module, HPAX} = Code.ensure_loaded(HPAX)
    :ok
  end

  describe "1.1.1 Hex lock and public APIs" do
    test "locks the Hex package to 1.1.1" do
      assert to_string(Application.spec(:hpax, :vsn)) == "1.1.1"
    end

    test "mix.exs pins the 1.1.1 floor override" do
      mix_exs = File.read!(@mix_exs)
      assert mix_exs =~ ~s({:hpax, "~> 1.1.1", override: true})
      refute mix_exs =~ ~s({:hpax, "~> 1.1.0", override: true})
    end

    test "companion lock is 1.1.1" do
      lock = File.read!(@mix_lock)
      assert lock =~ ~s|"hpax": {:hex, :hpax, "1.1.1"|
      refute lock =~ ~s|"hpax": {:hex, :hpax, "1.1.0"|
      assert lock =~ ~s|"mint": {:hex, :mint, "1.11.0"|
    end

    test "does not ignore the patched hpax advisories" do
      mix_exs = File.read!(@mix_exs)

      ignore =
        mix_exs
        |> String.split("ignore_advisories: [", parts: 2)
        |> Enum.at(1)
        |> String.split("]", parts: 2)
        |> hd()

      refute ignore =~ "EEF-CVE-2026-144493"
      refute ignore =~ "EEF-CVE-2026-129527"
      refute ignore =~ "EEF-CVE-2026-139970"
    end

    test "encode, decode, and resize APIs mint uses still load" do
      assert function_exported?(HPAX, :new, 1)
      assert function_exported?(HPAX, :new, 2)
      assert function_exported?(HPAX, :encode, 2)
      assert function_exported?(HPAX, :encode, 3)
      assert function_exported?(HPAX, :decode, 2)
      assert function_exported?(HPAX, :resize, 2)
      assert function_exported?(HPAX, :protocol_resize, 2)
    end
  end

  describe "1.1.1 changelog" do
    test "documents the three 2026-12-11 CVEs and has no Breaking heading" do
      changelog = File.read!(@changelog)

      v111 =
        changelog
        |> String.split("\n## ")
        |> Enum.find(&String.starts_with?(&1, "v1.1.1"))

      assert v111
      refute v111 =~ "Breaking"
      assert v111 =~ "CVE-2026-144493"
      assert v111 =~ "GHSA-w8f2-6855-r9xf"
      assert v111 =~ "CVE-2026-129527"
      assert v111 =~ "GHSA-7989-xcgc-c464"
      assert v111 =~ "CVE-2026-139970"
      assert v111 =~ "GHSA-q77q-96f5-6mh9"
      assert v111 =~ "never-indexed"
      assert v111 =~ "HPAX.resize/2"
    end
  end

  describe "CVE-2026-129527 never_store does not index dynamic matches" do
    test "a stored value encoded with never_store is the same size as a miss" do
      table = HPAX.new(4096)
      secret = "secret-token"
      miss = "wrong-guess!"

      {_stored, table} = HPAX.encode([{:store, secret, secret}], table)
      {match_iodata, _} = HPAX.encode([{:never_store, secret, secret}], table)
      {miss_iodata, _} = HPAX.encode([{:never_store, secret, miss}], table)

      match_bin = IO.iodata_to_binary(match_iodata)
      miss_bin = IO.iodata_to_binary(miss_iodata)

      # 1.1.0 emitted a one-byte indexed field when the value was already
      # in the table. 1.1.1 always emits a never-indexed literal.
      assert byte_size(match_bin) > 1
      assert byte_size(match_bin) == byte_size(miss_bin)
      assert <<0b0001::4, _::4, _::binary>> = match_bin
    end

    test "never_store encode looks up only the static table" do
      source = File.read!(@hpax_src)

      assert source =~
               "defp encode_header(:never_store, name, value, table, huffman?)"

      assert source =~ "Table.lookup_static_name(name)"
      assert source =~ "encode_literal_header_never_indexed"
    end
  end

  describe "CVE-2026-139970 resize does not grow past new/2" do
    test "resize to a peer-chosen 4 GiB still evicts under the 4096 floor" do
      table = HPAX.new(4096) |> HPAX.resize(4_294_967_295)

      {_iodata, table} =
        HPAX.encode([{:store, "canary", "canary-value"}], table)

      table =
        Enum.reduce(1..80, table, fn i, acc ->
          {_iodata, acc} =
            HPAX.encode([{:store, "h#{i}", String.duplicate("x", 50)}], acc)

          acc
        end)

      {again, _} = HPAX.encode([{:store, "canary", "canary-value"}], table)
      again_bin = IO.iodata_to_binary(again)

      # If resize had raised max_table_size, canary would still be a
      # one-byte indexed field. After eviction it is a literal.
      assert byte_size(again_bin) > 1
    end

    test "resize caps at max_encoder_table_size in source" do
      source = File.read!(@table_src)

      assert source =~
               "new_max_table_size = min(new_protocol_max_table_size, table.max_encoder_table_size)"
    end
  end

  describe "CVE-2026-144493 table entries copy string literals" do
    test "a 65-byte raw value does not keep a 16 KiB parent read alive" do
      parent = :crypto.strong_rand_bytes(16_384)
      value = binary_part(parent, 0, 65)
      assert :binary.referenced_byte_size(value) == 16_384

      {block, _} = HPAX.encode([{:store, "a", value}], HPAX.new(4096))
      block = IO.iodata_to_binary(block)

      socket_read =
        block <>
          binary_part(parent, byte_size(block), 16_384 - byte_size(block))

      header_block = binary_part(socket_read, 0, byte_size(block))

      assert {:ok, [{"a", decoded}], _table} =
               HPAX.decode(header_block, HPAX.new(4096))

      assert decoded == value
      assert byte_size(decoded) == 65
      assert :binary.referenced_byte_size(decoded) == 65
    end

    test "incremental-indexing decode copies name and value in source" do
      source = File.read!(@hpax_src)
      assert source =~ "{:binary.copy(name), :binary.copy(value), rest}"
      assert source =~ "{name, :binary.copy(value), rest}"

      assert source =~
               "Strings decoded from the block are copied before they're added to the table"
    end
  end
end
