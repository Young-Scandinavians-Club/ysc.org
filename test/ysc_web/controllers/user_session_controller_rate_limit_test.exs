defmodule YscWeb.UserSessionControllerRateLimitTest do
  use YscWeb.ConnCase, async: false

  import Ysc.AccountsFixtures

  describe "POST /users/log-in identifier rate limiting" do
    setup do
      token =
        Ysc.Test.AuthRateLimitHelper.capture!(
          ip_limit: 10_000,
          identifier_limit: 2
        )

      on_exit(fn -> Ysc.Test.AuthRateLimitHelper.restore!(token) end)

      :ok
    end

    test "returns 429 when same email exceeds identifier limit", %{conn: conn} do
      # Isolate IP + identifier buckets from parallel auth tests.
      conn = Map.put(conn, :remote_ip, unique_test_ip())

      conn3 =
        request_until_identifier_limited(conn, fn conn, email ->
          params = %{"user" => %{"email" => email, "password" => "wrong"}}
          post(conn, ~p"/users/log-in", params)
        end)

      assert conn3.status == 429
      assert get_resp_header(conn3, "retry-after") != []
      assert conn3.resp_body =~ "Too many attempts"
    end
  end

  describe "GET /users/log-in/passkey identifier rate limiting" do
    setup do
      token =
        Ysc.Test.AuthRateLimitHelper.capture!(
          ip_limit: 10_000,
          identifier_limit: 2
        )

      on_exit(fn -> Ysc.Test.AuthRateLimitHelper.restore!(token) end)

      :ok
    end

    test "returns 429 when same user_id exceeds identifier limit", %{
      conn: conn
    } do
      conn = Map.put(conn, :remote_ip, unique_test_ip())

      conn3 =
        request_until_identifier_limited(
          conn,
          fn conn, encoded_user_id ->
            get(conn, ~p"/users/log-in/passkey", %{"user_id" => encoded_user_id})
          end,
          &passkey_user_id/0
        )

      assert conn3.status == 429
      assert get_resp_header(conn3, "retry-after") != []
      assert conn3.resp_body =~ "Too many attempts"
    end
  end

  # Hammer :fix_window resets on a 60s wall-clock boundary. If that happens
  # between the two allowed hits and the denying request, the third call is
  # a fresh first hit (302). Retry on a new identifier instead of sleeping.
  defp request_until_identifier_limited(
         conn,
         request_fun,
         identifier_fun \\ &unique_email/0,
         retries \\ 2
       ) do
    identifier = identifier_fun.()
    request_fun.(conn, identifier)
    request_fun.(conn, identifier)
    conn3 = request_fun.(conn, identifier)

    cond do
      conn3.status == 429 ->
        conn3

      conn3.status == 302 and retries > 0 ->
        request_until_identifier_limited(
          conn,
          request_fun,
          identifier_fun,
          retries - 1
        )

      true ->
        flunk(
          "expected 429 after exhausting the identifier limit, got #{inspect(conn3.status)}"
        )
    end
  end

  defp unique_email do
    "rate_limit_login_#{System.unique_integer([:positive])}@example.com"
  end

  defp passkey_user_id do
    user = user_fixture()
    Base.url_encode64(user.id, padding: false)
  end

  defp unique_test_ip do
    n = System.unique_integer([:positive])
    a = rem(div(n, 256 * 256), 254) + 1
    b = rem(div(n, 256), 256)
    c = rem(n, 256)
    {10, a, b, c}
  end
end
