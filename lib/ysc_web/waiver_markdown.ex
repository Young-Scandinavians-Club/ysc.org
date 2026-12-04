defmodule YscWeb.WaiverMarkdown do
  @moduledoc """
  Minimal, XSS-safe Markdown renderer for the waiver text.

  The waiver and property rules use a small Markdown subset: `#`/`##`/`###`
  headings, `**bold**`, `` `code` ``, `- ` lists, `> ` quotes, paragraphs and
  `[text](https://…)` links. Everything is HTML-escaped *first*, then the subset
  is turned into tags, so nothing the (admin-edited) content contains can inject
  markup or script. No dependency is needed for this.
  """

  @doc "Renders `markdown` to a `Phoenix.HTML.safe` value."
  @spec to_html(String.t() | nil) :: Phoenix.HTML.safe()
  def to_html(nil), do: Phoenix.HTML.raw("")

  def to_html(markdown) when is_binary(markdown) do
    markdown
    |> String.replace("\r\n", "\n")
    |> String.split(~r/\n{2,}/, trim: true)
    |> Enum.map_join("\n", &block/1)
    |> Phoenix.HTML.raw()
  end

  defp block(chunk) do
    lines = String.split(chunk, "\n")

    cond do
      Enum.all?(lines, &list_item?/1) ->
        items =
          Enum.map_join(lines, "", &"<li>#{inline(strip_bullet(&1))}</li>")

        ~s(<ul class="list-disc pl-6 space-y-1">#{items}</ul>)

      Enum.all?(lines, &String.starts_with?(&1, ">")) ->
        text =
          lines |> Enum.map_join("<br>", &inline(String.trim_leading(&1, "> ")))

        ~s(<blockquote class="border-l-4 border-zinc-300 pl-4 text-zinc-600">#{text}</blockquote>)

      match?([_ | _], lines) and heading?(hd(lines)) ->
        [first | rest] = lines

        heading(first) <>
          if(rest == [], do: "", else: "\n" <> block(Enum.join(rest, "\n")))

      true ->
        ~s(<p>#{Enum.map_join(lines, "<br>", &inline/1)}</p>)
    end
  end

  defp list_item?(line), do: Regex.match?(~r/^\s*[-*] /, line)
  defp strip_bullet(line), do: Regex.replace(~r/^\s*[-*] /, line, "")
  defp heading?(line), do: Regex.match?(~r/^\#{1,6} /, line)

  defp heading(line) do
    [hashes, text] =
      Regex.run(~r/^(\#{1,6}) (.*)$/, line, capture: :all_but_first)

    level = min(byte_size(hashes) + 1, 6)

    ~s(<h#{level} class="font-semibold text-zinc-900 mt-2">#{inline(text)}</h#{level}>)
  end

  defp inline(text) do
    text
    |> Phoenix.HTML.html_escape()
    |> Phoenix.HTML.safe_to_string()
    |> then(&Regex.replace(~r/\*\*(.+?)\*\*/u, &1, "<strong>\\1</strong>"))
    |> then(&Regex.replace(~r/`([^`]+)`/u, &1, "<code>\\1</code>"))
    |> then(
      &Regex.replace(
        ~r/\[([^\]]+)\]\((https?:\/\/[^\s)"']+)\)/u,
        &1,
        ~s(<a href="\\2" class="text-blue-700 underline" target="_blank" rel="noopener noreferrer">\\1</a>)
      )
    )
  end
end
