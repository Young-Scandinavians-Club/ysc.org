defmodule YscWeb.AdminSaunaTileExportController do
  @moduledoc """
  Downloads every sauna tile order as an Excel workbook.

  Routed in the full-admin scope (same access as `/admin/settings`, which links
  here). The workbook is built in memory and sent directly; nothing is written
  to disk, so there is no file to leak.
  """
  use YscWeb, :controller

  alias Ysc.SaunaTiles.Export

  def show(conn, _params) do
    {:ok, binary} = Export.build()

    send_download(conn, {:binary, binary},
      filename: Export.filename(),
      content_type:
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
    )
  end
end
