defmodule YscWeb.Dev.NotificationSamplesTest do
  use ExUnit.Case, async: true

  alias YscWeb.Dev.NotificationSamples

  test "the waiver invitation email can be picked from the preview list" do
    names = NotificationSamples.list_emails() |> Enum.map(& &1.name)

    assert "waiver_invitation" in names

    assert {:ok, YscWeb.Emails.WaiverInvitation} =
             NotificationSamples.email_module("waiver_invitation")
  end
end
