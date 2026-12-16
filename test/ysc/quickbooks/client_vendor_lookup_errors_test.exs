defmodule Ysc.Quickbooks.ClientVendorLookupErrorsTest do
  @moduledoc """
  `Client.get_or_create_vendor/2` looks a vendor up before creating it. The
  lookup is typed `{:ok, id} | {:error, atom()}`, so a failure other than
  `:not_found` (an expired refresh token, a QuickBooks outage, missing
  credentials) has to come back as an error instead of raising. Raising turned
  an ordinary QuickBooks outage into a `CaseClauseError` in the expense report
  sync job.

  Not async: it clears the QuickBooks credentials in the application env.
  """
  use Ysc.DataCase, async: false

  alias Ysc.Quickbooks.Client

  setup do
    original = Application.get_env(:ysc, :quickbooks)
    Application.put_env(:ysc, :quickbooks, [])

    on_exit(fn ->
      case original do
        nil -> Application.delete_env(:ysc, :quickbooks)
        value -> Application.put_env(:ysc, :quickbooks, value)
      end
    end)

    :ok
  end

  describe "get_or_create_vendor/2 when QuickBooks cannot be reached" do
    test "returns the error from the display-name lookup" do
      assert {:error, :quickbooks_access_token_not_configured} =
               Client.get_or_create_vendor("Anders Gustafsson", %{})
    end

    test "returns the error when the email lookup fails first too" do
      params = %{email: "anders@example.com"}

      assert {:error, :quickbooks_access_token_not_configured} =
               Client.get_or_create_vendor("Anders Gustafsson", params)
    end
  end

  describe "query_vendor_by_display_name/2" do
    test "reports a failed lookup as an error, not as :not_found" do
      assert {:error, reason} = Client.query_vendor_by_display_name("Anders")
      assert reason != :not_found
    end
  end
end
