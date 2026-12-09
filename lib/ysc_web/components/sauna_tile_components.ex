defmodule YscWeb.SaunaTileComponents do
  @moduledoc """
  Preview of an engraved sauna wall tile.

  The tile is a landscape 4"x8" terra-cotta brick. The engraving sits on a grid
  of square cells, 23 across and 3 down, one character per cell (the grid on
  the paper order form). With clip art, the first 4 columns hold the art and the
  text starts in column 5.
  """
  use Phoenix.Component

  alias Ysc.SaunaTiles.TileOrder

  @doc """
  Renders the tile.

  `lines` is a list of up to three strings; `clip_art` is a clip art atom or
  `nil`. Text beyond the available columns is clipped here (the changeset
  rejects it), so the preview never lies about what fits.
  """
  attr :id, :string, default: "sauna-tile-preview"
  attr :lines, :list, default: ["", "", ""]
  attr :clip_art, :atom, default: nil
  attr :show_grid, :boolean, default: false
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

    assigns = assign(assigns, cells: cells, offset: offset)

    ~H"""
    <div
      id={@id}
      class={["sauna-tile", @class]}
      role="img"
      aria-label="Preview of your engraved sauna tile"
    >
      <div class="sauna-tile-grid">
        <img
          :if={@clip_art}
          id={"#{@id}-art"}
          src={"/images/sauna_tiles/#{@clip_art}.svg"}
          alt=""
          class="sauna-tile-art"
        />
        <%= for {row, row_index} <- Enum.with_index(@cells), {char, col_index} <- Enum.with_index(row) do %>
          <span
            id={"#{@id}-r#{row_index}c#{col_index}"}
            class={["sauna-tile-cell", @show_grid && "sauna-tile-cell-guide"]}
          >{if char == " ", do: " ", else: char}</span>
        <% end %>
      </div>
    </div>
    """
  end
end
