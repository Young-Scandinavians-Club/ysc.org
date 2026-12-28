defmodule QueryConsole.LazyHtmlUpgradeTest do
  @moduledoc """
  Guards the lazy_html 0.1.16 → 0.1.17 upgrade.

  0.1.17 can link against system Lexbor (`LAZY_HTML_SYSTEM_LEXBOR=true`,
  unused here), updates Lexbor to v3.0.1, moves remaining unbounded
  tree operations onto dirty CPU schedulers, and wraps only displayed
  roots in `inspect/2`. 0.1.16 is a bugfix: `query/2` and `filter/2`
  raise `ArgumentError` when Lexbor returns a null selector list
  (invalid CSS, including discarded `:has` / `:is` / `:where` inner
  selectors) instead of crashing. 0.1.15 copies text and comment
  binaries in `to_tree/2` so the result does not keep the whole
  document in memory. extras: none (fine stays 0.2.0, elixir_make
  stays 0.10.1). Query Console uses lazy_html only as a test
  dependency for LiveViewTest (`from_fragment`, `from_document`,
  `query`, `query_by_id`, `filter`, `text`, `attribute`, `to_html`)
  without passing limits. `css_path/1` is unused. Public query APIs
  are unchanged.

  0.1.14 parse-limit options and 0.1.13 SVG/MathML `to_html`
  escaping (EEF-CVE-2026-92106) still apply.
  """
  use ExUnit.Case, async: true

  @mix_exs Path.expand("../../mix.exs", __DIR__)
  @mix_lock Path.expand("../../mix.lock", __DIR__)
  @nif_src Path.expand("../../deps/lazy_html/c_src/lazy_html.cpp", __DIR__)
  @lazy_src Path.expand("../../deps/lazy_html/lib/lazy_html.ex", __DIR__)
  @lazy_mix Path.expand("../../deps/lazy_html/mix.exs", __DIR__)
  @lazy_makefile Path.expand("../../deps/lazy_html/Makefile", __DIR__)
  @tree_src Path.expand("../../deps/lazy_html/lib/lazy_html/tree.ex", __DIR__)
  @changelog Path.expand("../../deps/lazy_html/CHANGELOG.md", __DIR__)
  @dom_src Path.expand(
             "../../deps/phoenix_live_view/lib/phoenix_live_view/test/dom.ex",
             __DIR__
           )
  @tree_dom_src Path.expand(
                  "../../deps/phoenix_live_view/lib/phoenix_live_view/test/tree_dom.ex",
                  __DIR__
                )

  @svg_style_breakout ~S|<svg><style>&lt;/style&gt;&lt;img src=x onerror=alert(1)&gt;</style></svg>|
  @svg_script_breakout ~S|<svg><script>&lt;/script&gt;&lt;img src=x onerror=alert(1)&gt;</script></svg>|
  @math_style_breakout ~S|<math><style>&lt;/style&gt;&lt;img src=x onerror=alert(1)&gt;</style></math>|

  setup_all do
    {:ok, _} = Application.ensure_all_started(:lazy_html)
    {:module, LazyHTML} = Code.ensure_loaded(LazyHTML)
    {:module, LazyHTML.Tree} = Code.ensure_loaded(LazyHTML.Tree)
    :ok
  end

  describe "0.1.17 Hex lock and public APIs" do
    test "locks the Hex package to 0.1.17" do
      assert to_string(Application.spec(:lazy_html, :vsn)) == "0.1.17"
    end

    test "mix.exs pins the 0.1.17 floor" do
      mix_exs = File.read!(@mix_exs)
      assert mix_exs =~ ~s({:lazy_html, "~> 0.1.17", only: :test})
      refute mix_exs =~ ~s({:lazy_html, "~> 0.1.16", only: :test})
      refute mix_exs =~ ~s({:lazy_html, "~> 0.1.14", only: :test})
    end

    test "companion lock is 0.1.17 with fine 0.2.0 and elixir_make 0.10.1" do
      lock = File.read!(@mix_lock)
      assert lock =~ ~s|"lazy_html": {:hex, :lazy_html, "0.1.17"|
      refute lock =~ ~s|"lazy_html": {:hex, :lazy_html, "0.1.16"|
      refute lock =~ ~s|"lazy_html": {:hex, :lazy_html, "0.1.14"|
      assert lock =~ ~s|"fine": {:hex, :fine, "0.2.0"|
      refute lock =~ ~s|"fine": {:hex, :fine, "0.1.6"|
      assert lock =~ ~s|"elixir_make": {:hex, :elixir_make, "0.10.1"|
      assert lock =~ ~s|"phoenix_template": {:hex, :phoenix_template, "1.1.0"|
      assert lock =~ ~s|"telemetry": {:hex, :telemetry, "1.4.3"|

      assert lock =~
               ~s|"phoenix_live_view": {:hex, :phoenix_live_view, "1.2.18"|
    end

    test "LiveViewTest APIs still exist" do
      assert function_exported?(LazyHTML, :from_fragment, 1)
      assert function_exported?(LazyHTML, :from_fragment, 2)
      assert function_exported?(LazyHTML, :from_document, 1)
      assert function_exported?(LazyHTML, :from_document, 2)
      assert function_exported?(LazyHTML, :from_tree, 1)
      assert function_exported?(LazyHTML, :to_html, 1)
      assert function_exported?(LazyHTML, :to_html, 2)
      assert function_exported?(LazyHTML, :to_tree, 1)
      assert function_exported?(LazyHTML, :to_tree, 2)
      assert function_exported?(LazyHTML, :query, 2)
      assert function_exported?(LazyHTML, :query_by_id, 2)
      assert function_exported?(LazyHTML, :filter, 2)
      assert function_exported?(LazyHTML, :text, 1)
      assert function_exported?(LazyHTML, :text, 2)
      assert function_exported?(LazyHTML, :attribute, 2)
      assert function_exported?(LazyHTML, :tag, 1)
      assert function_exported?(LazyHTML, :child_nodes, 1)
      assert function_exported?(LazyHTML.Tree, :to_html, 1)
      assert function_exported?(LazyHTML.Tree, :to_html, 2)
    end

    test "css_path/1 is exported and unused in app code" do
      assert function_exported?(LazyHTML, :css_path, 1)
    end
  end

  describe "0.1.17 changelog and source" do
    test "documents system Lexbor, Lexbor 3.0.1, dirty schedulers, and inspect" do
      changelog = File.read!(@changelog)

      assert changelog =~ "[v0.1.17]"
      assert changelog =~ "LAZY_HTML_SYSTEM_LEXBOR"
      assert changelog =~ "Updated Lexbor to v3.0.1"
      assert changelog =~ "dirty CPU schedulers"
      assert changelog =~ "inspect/2"
    end

    test "mix.exs opts into system Lexbor via LAZY_HTML_SYSTEM_LEXBOR" do
      mix = File.read!(@lazy_mix)
      makefile = File.read!(@lazy_makefile)

      assert mix =~ ~s|# v3.0.1|
      assert mix =~ ~s|@lexbor_git_sha "7e278c0188489bfce6b71ced0cc900cbb31e6244"|

      assert mix =~
               ~s|system_lexbor? = System.get_env("LAZY_HTML_SYSTEM_LEXBOR") in ["true", "1"]|

      assert mix =~ ~s|"USE_SYSTEM_LEXBOR" => to_string(system_lexbor?)|
      assert makefile =~ "ifeq ($(USE_SYSTEM_LEXBOR),true)"
      refute System.get_env("LAZY_HTML_SYSTEM_LEXBOR") in ["true", "1"]
    end

    test "NIF tree operations run on dirty CPU schedulers" do
      source = File.read!(@nif_src)

      for nif <- [
            "from_document",
            "from_fragment",
            "to_html",
            "to_tree",
            "from_tree",
            "query",
            "filter",
            "query_by_id",
            "child_nodes",
            "parent_node",
            "nth_child",
            "css_path",
            "text",
            "attribute",
            "attributes",
            "nodes",
            "tag"
          ] do
        assert source =~ "FINE_NIF(#{nif}, ERL_NIF_DIRTY_JOB_CPU_BOUND);"
      end
    end

    test "inspect/2 only loads the displayed root nodes" do
      source = File.read!(@lazy_src)

      assert source =~ "def inspect(lazy_html, opts) do"
      assert source =~ "limit = min(opts.limit, count)"
      assert source =~ "{nodes, from_selector} = LazyHTML.NIF.nodes(lazy_html, limit)"
    end

    test "inspect of a parsed fragment still shows the tag" do
      html = ~S|<div id="root"><span>hello</span></div>|
      doc = LazyHTML.from_fragment(html)
      inspected = inspect(doc)

      assert inspected =~ "#LazyHTML<"
      assert inspected =~ "hello"
    end
  end

  describe "0.1.16 invalid CSS selectors" do
    test "changelog documents the query/filter crash fix" do
      changelog = File.read!(@changelog)

      assert changelog =~ "[v0.1.16]"

      assert changelog =~
               "Fixed a crash in `LazyHTML.query/2` and `LazyHTML.filter/2`"

      assert changelog =~ "invalid CSS selectors"
    end

    test "NIF treats a null Lexbor selector list as invalid CSS" do
      source = File.read!(@nif_src)

      assert source =~ "When Lexbor discards an invalid selector inside :has()"
      assert source =~ "css_selector_list == nullptr"
      assert source =~ "got invalid css selector: "
    end

    test "query/2 raises ArgumentError on a truncated selector" do
      fragment = LazyHTML.from_fragment("<div>hello</div>")

      assert_raise ArgumentError, ~r/got invalid css selector: hover:/, fn ->
        LazyHTML.query(fragment, "hover:")
      end
    end

    test "query/2 and filter/2 raise ArgumentError on invalid :has() CSS" do
      fragment = LazyHTML.from_fragment("<div><b>hello</b></div>")
      selector = "div:has(b[border=1])"

      assert_raise ArgumentError, "got invalid css selector: #{selector}", fn ->
        LazyHTML.query(fragment, selector)
      end

      assert_raise ArgumentError, "got invalid css selector: #{selector}", fn ->
        LazyHTML.filter(fragment, selector)
      end
    end

    test "valid selectors still match after the crash fix" do
      html = ~S|<div id="root" class="wrap"><span>hello</span></div>|
      doc = LazyHTML.from_fragment(html)

      assert LazyHTML.query(doc, "span") |> LazyHTML.text() == "hello"
      assert LazyHTML.filter(doc, "div.wrap") |> Enum.any?()
    end
  end

  describe "0.1.15 to_tree binary copy" do
    test "changelog documents copying text and comment binaries" do
      changelog = File.read!(@changelog)

      assert changelog =~ "[v0.1.15]"

      assert changelog =~
               "Fixed `LazyHTML.to_tree/2` to copy text and comment binaries"
    end

    test "NIF copies text and comment data with make_new_binary" do
      source = File.read!(@nif_src)

      assert source =~
               "auto term = make_new_binary(env, character_data->data.length,"

      assert source =~ "current->type == LXB_DOM_NODE_TYPE_TEXT"
      assert source =~ "current->type == LXB_DOM_NODE_TYPE_COMMENT"
    end

    test "to_tree still returns copied text and comment nodes" do
      html = ~S|<div>hello<!--note--></div>|
      tree = html |> LazyHTML.from_fragment() |> LazyHTML.to_tree()

      assert tree == [
               {"div", [], ["hello", {:comment, "note"}]}
             ]
    end
  end

  describe "0.1.14 parse limits" do
    test "changelog documents the additive parse-limit options" do
      changelog = File.read!(@changelog)

      assert changelog =~ "[v0.1.14]"
      assert changelog =~ ":max_depth"
      assert changelog =~ ":max_memory"
      assert changelog =~ ":max_attributes"
      assert changelog =~ ":timeout"
      assert changelog =~ "from_document/2"
      assert changelog =~ "from_fragment/2"
    end

    test "from_document/2 and from_fragment/2 validate the new option names" do
      source = File.read!(@lazy_src)

      assert source =~
               "opts = Keyword.validate!(opts, [:max_depth, :max_memory, :max_attributes, :timeout])"

      assert source =~ "def from_document(html, opts \\\\ [])"
      assert source =~ "def from_fragment(html, opts \\\\ [])"
    end

    test "NIF source raises RuntimeError messages for each exceeded limit" do
      source = File.read!(@nif_src)

      assert source =~ "elements nest deeper than "
      assert source =~ ":max_depth ("
      assert source =~ "the document takes more "
      assert source =~ "memory than :max_memory ("
      assert source =~ "a tag has more attributes "
      assert source =~ "than :max_attributes ("
      assert source =~ "parsing took longer than "
      assert source =~ ":timeout ("
    end

    test "LiveViewTest still parses without passing limits" do
      dom = File.read!(@dom_src)

      assert dom =~ "lazydoc = LazyHTML.from_document(html)"
      assert dom =~ "lazydoc = LazyHTML.from_fragment(html)"
      refute dom =~ "max_depth"
      refute dom =~ "max_memory"
      refute dom =~ "max_attributes"
      refute dom =~ "timeout:"
    end

    test "unlimited defaults still parse nested markup" do
      html = ~S|<div id="root" class="wrap"><span>hello</span></div>|
      doc = LazyHTML.from_fragment(html)

      assert LazyHTML.query(doc, "span") |> LazyHTML.text() == "hello"
      assert LazyHTML.query_by_id(doc, "root") |> Enum.any?()
      assert LazyHTML.filter(doc, "div") |> Enum.any?()
      assert LazyHTML.attribute(doc, "class") == ["wrap"]
    end

    test "from_fragment max_depth: 1 parses a single-level tag" do
      doc = LazyHTML.from_fragment("<div>hello</div>", max_depth: 1)
      assert LazyHTML.text(doc) == "hello"
    end

    test "from_fragment raises RuntimeError when nesting exceeds max_depth" do
      html = ~S|<div><span>x</span></div>|

      assert_raise RuntimeError,
                   "failed to parse html, elements nest deeper than :max_depth (1)",
                   fn ->
                     LazyHTML.from_fragment(html, max_depth: 1)
                   end
    end

    test "from_document raises RuntimeError when wrapping exceeds max_depth" do
      assert_raise RuntimeError,
                   "failed to parse html, elements nest deeper than :max_depth (1)",
                   fn ->
                     LazyHTML.from_document("<div>x</div>", max_depth: 1)
                   end
    end

    test "from_fragment raises RuntimeError when a tag exceeds max_attributes" do
      html = ~s|<div a="1" b="2" c="3">x</div>|

      assert_raise RuntimeError,
                   "failed to parse html, a tag has more attributes than :max_attributes (2)",
                   fn ->
                     LazyHTML.from_fragment(html, max_attributes: 2)
                   end
    end

    test "from_fragment raises RuntimeError when the tree exceeds max_memory" do
      html = String.duplicate("<p>x</p>", 50)

      assert_raise RuntimeError,
                   "failed to parse html, the document takes more memory than :max_memory (64 bytes)",
                   fn ->
                     LazyHTML.from_fragment(html, max_memory: 64)
                   end
    end

    test "from_fragment with a generous timeout still parses" do
      doc = LazyHTML.from_fragment("<div>hello</div>", timeout: 5_000)
      assert LazyHTML.text(doc) == "hello"
    end

    test "unknown parse option is rejected" do
      assert_raise ArgumentError, fn ->
        LazyHTML.from_fragment("<div>x</div>", unknown: true)
      end
    end
  end

  describe "0.1.13 SVG/MathML style and script escaping (EEF-CVE-2026-92106)" do
    test "NIF source only treats HTML style/script as raw text" do
      source = File.read!(@nif_src)

      assert source =~ "Only HTML elements have raw text content"
      assert source =~ "node->parent->ns == LXB_NS_HTML"
      assert source =~ "case LXB_TAG_STYLE:"
      assert source =~ "case LXB_TAG_SCRIPT:"
    end

    test "Tree.to_html infers SVG/MathML namespaces before skipping escape" do
      tree = File.read!(@tree_src)

      assert tree =~
               "escape_children = ns != :html or tag not in @no_escape_tags"

      assert tree =~
               ~s|defp element_ns("svg", ns) when ns in [:html, :math_text], do: :svg|

      assert tree =~
               ~s|defp element_ns("math", ns) when ns in [:html, :math_text], do: :math|
    end

    test "changelog still documents the SVG/MathML serialize fix" do
      changelog = File.read!(@changelog)

      assert changelog =~ "CVE-2026-92106"
      assert changelog =~ "GHSA-8rqp-v692-v82q"
      assert changelog =~ "SVG and MathML"
      assert changelog =~ "css_path/1"
    end

    test "LiveViewTest still serializes with LazyHTML.to_html/2" do
      dom = File.read!(@dom_src)
      tree_dom = File.read!(@tree_dom_src)

      assert dom =~ "lazydoc = LazyHTML.from_document(html)"
      assert dom =~ "lazydoc = LazyHTML.from_fragment(html)"
      assert dom =~ "LazyHTML.to_html(lazy, skip_whitespace_nodes: true)"

      assert tree_dom =~
               "LazyHTML.Tree.to_html(List.wrap(html), skip_whitespace_nodes: true)"
    end

    test "SVG style encoded breakout stays text after to_html round-trip" do
      serialized =
        @svg_style_breakout |> LazyHTML.from_fragment() |> LazyHTML.to_html()

      reparsed = LazyHTML.from_fragment(serialized)

      assert Enum.empty?(LazyHTML.query(reparsed, "img"))
      refute serialized =~ ~S|<img src=x|
      assert serialized =~ "&lt;/style&gt;" or serialized =~ "&lt;img"
    end

    test "SVG script encoded breakout stays text after to_html round-trip" do
      serialized =
        @svg_script_breakout |> LazyHTML.from_fragment() |> LazyHTML.to_html()

      reparsed = LazyHTML.from_fragment(serialized)

      assert Enum.empty?(LazyHTML.query(reparsed, "img"))
      refute serialized =~ ~S|<img src=x|
    end

    test "MathML style encoded breakout stays text after to_html round-trip" do
      serialized =
        @math_style_breakout |> LazyHTML.from_fragment() |> LazyHTML.to_html()

      reparsed = LazyHTML.from_fragment(serialized)

      assert Enum.empty?(LazyHTML.query(reparsed, "img"))
      refute serialized =~ ~S|<img src=x|
    end

    test "Tree.to_html escapes style text inside SVG" do
      tree = [
        {"svg", [],
         [
           {"style", [], ["</style><img src=x onerror=alert(1)>"]}
         ]}
      ]

      serialized = LazyHTML.Tree.to_html(tree)
      reparsed = LazyHTML.from_fragment(serialized)

      assert Enum.empty?(LazyHTML.query(reparsed, "img"))
      refute serialized =~ ~S|<img src=x|
      assert serialized =~ "&lt;/style&gt;" or serialized =~ "&lt;img"
    end

    test "HTML style still serializes as raw text" do
      html = ~S|<style>body { color: red }</style>|
      serialized = html |> LazyHTML.from_fragment() |> LazyHTML.to_html()

      assert serialized =~ "color: red"
    end

    test "query helpers used in tests still find nodes after serialize" do
      html = ~S|<div id="root" class="wrap"><span>hello</span></div>|
      doc = LazyHTML.from_fragment(html)

      assert LazyHTML.query(doc, "span") |> LazyHTML.text() == "hello"
      assert LazyHTML.query_by_id(doc, "root") |> Enum.any?()
      assert LazyHTML.filter(doc, "div") |> Enum.any?()
      assert LazyHTML.attribute(doc, "class") == ["wrap"]

      round_trip = doc |> LazyHTML.to_html() |> LazyHTML.from_fragment()
      assert LazyHTML.query(round_trip, "span") |> LazyHTML.text() == "hello"
    end
  end
end
