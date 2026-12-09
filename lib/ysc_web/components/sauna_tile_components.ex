defmodule YscWeb.SaunaTileComponents do
  @moduledoc """
  An engraved sauna wall tile, as a read-only preview or as the editor itself.

  The tile is a landscape 4"x8" terra-cotta brick. The engraving is a grid of
  character boxes, 23 across and 3 down, one character per box (the grid on the
  paper order form), filling the tile top to bottom with padding only at the
  edge. With clip art, the first 4 columns hold the art and the text starts in
  column 5.

  In edit mode every box is an input (driven by the `SaunaTileGrid` hook), so a
  donor can put a character in any box, not just continue from the start of the
  line. A line is stored as one string where empty boxes are spaces.
  """
  use Phoenix.Component

  alias Ysc.SaunaTiles.TileOrder

  @doc """
  Renders the tile.

  `lines` is a list of up to three strings; `clip_art` is a clip art atom or
  `nil`. With `editable`, pass the design `form` (fields `line_1..3`): the boxes
  are inputs that update hidden `tile[line_n]` inputs. Read-only, text beyond the
  available columns is clipped (the changeset rejects it), so the preview never
  lies about what fits.
  """
  attr :id, :string, default: "sauna-tile-preview"
  attr :lines, :list, default: ["", "", ""]
  attr :clip_art, :atom, default: nil
  attr :show_grid, :boolean, default: false
  attr :editable, :boolean, default: false
  attr :form, :any, default: nil, doc: "the design form, required when editable"
  attr :class, :any, default: nil

  def tile_preview(assigns) do
    offset = if assigns.clip_art, do: TileOrder.art_columns(), else: 0
    columns = TileOrder.columns()

    cells =
      for index <- 0..(TileOrder.line_count() - 1) do
        graphemes =
          assigns.lines
          |> Enum.at(index, "")
          |> to_string()
          |> String.graphemes()

        for col <- 0..(columns - 1) do
          if col < offset, do: nil, else: Enum.at(graphemes, col - offset)
        end
      end

    assigns =
      assign(assigns,
        cells: cells,
        offset: offset,
        line_fields: TileOrder.line_fields(),
        preview_aria_label: preview_aria_label(assigns.lines)
      )

    ~H"""
    <div
      id={@id}
      class={["sauna-tile", @editable && @show_grid && "sauna-tile-guides", @class]}
      role={if @editable, do: "group", else: "img"}
      aria-label={
        if @editable,
          do: "Your engraved sauna tile. One character per box.",
          else: @preview_aria_label
      }
      phx-hook={@editable && "SaunaTileGrid"}
    >
      <%!--
        In edit mode the boxes belong to the browser while the donor types
        (phx-update="ignore"), so a server patch never steals focus or drops
        characters. The id changes with the clip art, which re-renders the grid
        with the new number of boxes from the server's current lines.
      --%>
      <div
        id={@editable && "#{@id}-grid-#{@clip_art || "none"}"}
        phx-update={@editable && "ignore"}
        class="sauna-tile-grid"
      >
        <input
          :for={{field, index} <- Enum.with_index(@line_fields)}
          :if={@editable}
          type="hidden"
          id={"#{@id}-line-#{index}"}
          name={@form[field].name}
          value={Enum.at(@lines, index, "")}
          data-line={index}
        />
        <img
          :if={@clip_art}
          id={"#{@id}-art"}
          src={"/images/sauna_tiles/#{@clip_art}.svg"}
          alt=""
          class="sauna-tile-art"
        />
        <%= for {row, row_index} <- Enum.with_index(@cells), {char, col_index} <- Enum.with_index(row) do %>
          <%= cond do %>
            <% col_index < @offset -> %>
              <span id={"#{@id}-r#{row_index}c#{col_index}"} class="sauna-tile-cell"></span>
            <% @editable -> %>
              <input
                type="text"
                id={"#{@id}-r#{row_index}c#{col_index}"}
                value={char}
                data-box
                data-row={row_index}
                data-col={col_index - @offset}
                autocomplete="off"
                autocapitalize="off"
                spellcheck="false"
                aria-label={"Line #{row_index + 1}, box #{col_index - @offset + 1}"}
                class="sauna-tile-cell sauna-tile-input"
              />
            <% true -> %>
              <span
                id={"#{@id}-r#{row_index}c#{col_index}"}
                class={["sauna-tile-cell", @show_grid && "sauna-tile-cell-guide"]}
              >{if char == " ", do: "\u00A0", else: char}</span>
          <% end %>
        <% end %>
      </div>
    </div>
    """
  end

  defp preview_aria_label(lines) do
    details =
      lines
      |> List.wrap()
      |> Enum.with_index(1)
      |> Enum.flat_map(fn {line, n} ->
        text = line |> to_string() |> String.trim()

        if text == "", do: [], else: ["Line #{n}: #{text}"]
      end)

    case details do
      [] ->
        "Preview of your engraved sauna tile"

      parts ->
        "Preview of your engraved sauna tile. " <> Enum.join(parts, ". ")
    end
  end
end
