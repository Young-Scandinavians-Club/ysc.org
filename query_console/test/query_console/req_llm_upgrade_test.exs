defmodule QueryConsole.ReqLLMUpgradeTest do
  @moduledoc """
  Guards the req_llm 1.32.0 → 1.33.0 upgrade.

  1.33.0 is a minor with no Breaking heading. It adds a Google request-cache
  option, OpenAI GPT-6.3 Astra persistent reasoning, catalog-gateway
  transcription, Bedrock `base_url` / bedrock-runtime compatible APIs, and
  Vertex `embedContent` multimodal embeddings. It requires `llm_db >=
  2026.12.2` (lock 2026.11.6 → 2026.12.3) and `mint >= 1.12.1` (already
  locked). extras: zoi 0.19.0 → 0.20.1, msgpax 2.4.0 (llm_db MessagePack
  CDB). mix precommit unlocked unused toml. lotus 2.0.0 still lists
  `req_llm ~> 1.29`.

  Query Console does not call ReqLLM in app code. Lotus uses
  `generate_text/3`, `stream_text/3`, `tool/1`, `Context`, `Response`,
  and `StreamResponse.process_stream/2` for OpenRouter HTTP when
  `OPENROUTER_API_KEY` is set. We do not use Google/OpenAI/Bedrock/Vertex
  APIs, `start_responses_session/2`, or Realtime WebSockets.
  `config/runtime.exs` still overlays `llm_db` `:custom` to cap kimi-k3
  `limits.output`.
  """
  use ExUnit.Case, async: true

  @mix_exs Path.expand("../../mix.exs", __DIR__)
  @mix_lock Path.expand("../../mix.lock", __DIR__)
  @changelog Path.expand("../../deps/req_llm/CHANGELOG.md", __DIR__)
  @runtime Path.expand("../../config/runtime.exs", __DIR__)
  @lotus_mix Path.expand("../../deps/lotus/mix.exs", __DIR__)
  @lotus_tool Path.expand("../../deps/lotus/lib/lotus/ai/tool.ex", __DIR__)
  @schema_src Path.expand("../../deps/req_llm/lib/req_llm/schema.ex", __DIR__)
  @compat_src Path.expand("../../deps/llm_db/lib/llm_db/req_llm_compat.ex", __DIR__)

  setup_all do
    {:ok, _} = Application.ensure_all_started(:req_llm)
    {:ok, _} = Application.ensure_all_started(:llm_db)
    {:ok, _} = Application.ensure_all_started(:lotus)
    {:module, ReqLLM} = Code.ensure_loaded(ReqLLM)
    {:module, ReqLLM.Schema} = Code.ensure_loaded(ReqLLM.Schema)
    {:module, ReqLLM.Context} = Code.ensure_loaded(ReqLLM.Context)
    {:module, ReqLLM.Response} = Code.ensure_loaded(ReqLLM.Response)
    {:module, ReqLLM.StreamResponse} = Code.ensure_loaded(ReqLLM.StreamResponse)
    {:module, Lotus.AI} = Code.ensure_loaded(Lotus.AI)
    :ok
  end

  describe "1.33.0 Hex lock and public APIs" do
    test "locks the Hex package to 1.33.0" do
      assert to_string(Application.spec(:req_llm, :vsn)) == "1.33.0"
    end

    test "mix.exs pins the 1.33.0 floor" do
      mix_exs = File.read!(@mix_exs)
      assert mix_exs =~ ~s({:req_llm, "~> 1.33.0"})
      refute mix_exs =~ ~s({:req_llm, "~> 1.29"})
      refute mix_exs =~ ~s({:req_llm, "~> 1.32"})
    end

    test "companion locks are llm_db 2026.12.3, zoi 0.20.1, msgpax 2.4.0" do
      lock = File.read!(@mix_lock)
      assert lock =~ ~s|"req_llm": {:hex, :req_llm, "1.33.0"|
      refute lock =~ ~s|"req_llm": {:hex, :req_llm, "1.32.0"|
      assert lock =~ ~s|"llm_db": {:hex, :llm_db, "2026.12.3"|
      refute lock =~ ~s|"llm_db": {:hex, :llm_db, "2026.11.6"|
      assert lock =~ ~s|"zoi": {:hex, :zoi, "0.20.1"|
      refute lock =~ ~s|"zoi": {:hex, :zoi, "0.19.0"|
      assert lock =~ ~s|"msgpax": {:hex, :msgpax, "2.4.0"|
      assert lock =~ ~s|"mint": {:hex, :mint, "1.12.1"|
      assert lock =~ ~s|"jsv": {:hex, :jsv, "0.28.3"|
      assert lock =~ ~s|"lotus": {:hex, :lotus, "2.0.0"|
      assert lock =~ ~s|"lotus_web": {:hex, :lotus_web, "2.0.0"|
      assert lock =~ ~s|"finch": {:hex, :finch, "0.25.0"|
      assert lock =~ ~s|"req": {:hex, :req, "0.7.5"|
      assert lock =~ ~s|"phoenix_template": {:hex, :phoenix_template, "1.1.0"|
      refute lock =~ ~s|"toml": {:hex, :toml,|
    end

    test "Lotus still lists req_llm ~> 1.29" do
      lotus_mix = File.read!(@lotus_mix)
      assert lotus_mix =~ ~s({:req_llm, "~> 1.29")
    end

    test "Lotus APIs ReqLLM still exports" do
      {:module, ReqLLM} = Code.ensure_loaded(ReqLLM)
      {:module, ReqLLM.Context} = Code.ensure_loaded(ReqLLM.Context)
      {:module, ReqLLM.Response} = Code.ensure_loaded(ReqLLM.Response)
      {:module, ReqLLM.StreamResponse} = Code.ensure_loaded(ReqLLM.StreamResponse)
      {:module, Lotus.AI} = Code.ensure_loaded(Lotus.AI)

      assert function_exported?(ReqLLM, :generate_text, 3)
      assert function_exported?(ReqLLM, :stream_text, 3)
      assert function_exported?(ReqLLM, :tool, 1)
      assert function_exported?(ReqLLM.Context, :new, 1)
      assert function_exported?(ReqLLM.Context, :system, 1)
      assert function_exported?(ReqLLM.Context, :user, 1)
      assert function_exported?(ReqLLM.Context, :assistant, 1)
      assert function_exported?(ReqLLM.Context, :to_list, 1)
      assert function_exported?(ReqLLM.Context, :execute_and_append_tools, 3)
      assert function_exported?(ReqLLM.Response, :text, 1)
      assert function_exported?(ReqLLM.Response, :usage, 1)
      assert function_exported?(ReqLLM.Response, :classify, 1)
      assert function_exported?(ReqLLM.StreamResponse, :process_stream, 2)
      assert function_exported?(Lotus.AI, :available?, 0)
      assert Lotus.AI.available?()
    end

    test "ReqLLM.tool/1 still accepts parameter_schema like Lotus" do
      tool =
        ReqLLM.tool(
          name: "echo",
          description: "Echo a string",
          parameter_schema: %{"type" => "object", "properties" => %{"q" => %{"type" => "string"}}},
          callback: fn args -> {:ok, args["q"]} end
        )

      assert tool.name == "echo"
      assert {:ok, "hi"} = ReqLLM.Tool.execute(tool, %{"q" => "hi"})
    end

    test "ReqLLM.Schema.validate/2 still works for JSON-schema maps" do
      schema_src = File.read!(@schema_src)
      assert schema_src =~ "def validate(data, schema)"

      schema = %{
        "type" => "object",
        "properties" => %{"name" => %{"type" => "string"}},
        "required" => ["name"]
      }

      assert {:ok, %{"name" => "Alice"}} =
               ReqLLM.Schema.validate(%{"name" => "Alice"}, schema)

      assert {:error, %ReqLLM.Error.Validation.Error{tag: :json_schema_validation_failed}} =
               ReqLLM.Schema.validate(%{"name" => 1}, schema)
    end
  end

  describe "1.33.0 changelog" do
    test "documents the catalog and mint floors without breaking changes" do
      changelog = File.read!(@changelog)

      v133 =
        changelog
        |> String.split("\n## ")
        |> Enum.find(&String.starts_with?(&1, "[v1.33.0]"))

      assert v133
      assert v133 =~ "(2026-12-17)"
      assert v133 =~ "require the LLMDB 2026.12.2 Hex catalog"
      assert v133 =~ "bump Mint to 1.12.1"
      assert v133 =~ "google: add a request cache control option"
      assert v133 =~ "openai: support GPT-6.3 Astra persistent reasoning"
      refute v133 =~ "Breaking"
    end
  end

  describe "1.33.0 extras and Query Console usage" do
    test "llm_db still overlays Application :custom from runtime.exs" do
      compat_src = File.read!(@compat_src)
      runtime = File.read!(@runtime)

      assert compat_src =~ "Application.get_env(:llm_db, :custom, %{})"
      assert compat_src =~ "Keyword.pop(fields, :models, %{})"

      assert runtime =~ "config :llm_db,"
      assert runtime =~ "custom: %{"
      assert runtime =~ "openrouter:"
      assert runtime =~ ~s("moonshotai/kimi-k3")
      assert runtime =~ "limits: %{output: max_tokens}"
    end

    test "custom overlay still loads against the packaged catalog" do
      {:module, LLMDB.ReqLLMCompat.Loader} =
        Code.ensure_loaded(LLMDB.ReqLLMCompat.Loader)

      custom = %{
        openrouter: [
          models: %{
            "moonshotai/kimi-k3" => %{limits: %{output: 4096}}
          }
        ]
      }

      assert {:ok, snapshot} = LLMDB.ReqLLMCompat.Loader.load(custom: custom)
      assert is_map(snapshot)
    end

    test "Lotus still builds ReqLLM tools with parameter_schema" do
      tool_src = File.read!(@lotus_tool)
      assert tool_src =~ "ReqLLM.generate_text(loop.model, messages, opts)"
      assert tool_src =~ "ReqLLM.stream_text(loop.model, messages, opts)"
      assert tool_src =~ "ReqLLM.StreamResponse.process_stream(stream,"
      assert tool_src =~ "ReqLLM.tool("
      assert tool_src =~ "parameter_schema: parameter_schema"
      assert tool_src =~ "ReqLLM.Response.text(response)"
      assert tool_src =~ "ReqLLM.Response.usage(response)"
    end
  end
end
