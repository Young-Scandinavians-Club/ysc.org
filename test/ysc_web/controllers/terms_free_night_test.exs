defmodule YscWeb.TermsFreeNightTest do
  use YscWeb.ConnCase, async: true

  test "the terms of service state the free night rules", %{conn: conn} do
    html = conn |> get(~p"/terms-of-service") |> html_response(200)

    assert html =~ ~s(id="free-clear-lake-night")
    assert html =~ "Book within 12 months"
    assert html =~ "Paying to rejoin after your membership has lapsed"
  end
end
