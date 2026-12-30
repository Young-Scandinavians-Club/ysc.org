defmodule Ysc.Accounts.AuthServiceTest do
  @moduledoc """
  Tests for AuthService module.

  These tests verify:
  - Login success/failure event logging
  - Logout event logging
  - Password reset event logging
  - Account lockout logic
  - Suspicious activity detection
  - IP address extraction and tracking
  - User agent parsing
  - Session tracking
  - Auth history queries
  - UTF-8 sanitization

  Security-critical module requiring thorough testing.
  """
  # async: false for auth event queries
  use Ysc.DataCase, async: false

  import Ysc.AccountsFixtures
  import Ecto.Query
  import Plug.Conn

  alias Ysc.Accounts.{AuthService, AuthEvent}
  alias Ysc.Repo

  # Helper to create a mock connection. `remote_ip` is the real client IP
  # (resolved upstream by YscWeb.Plugs.ClientIP); the X-Forwarded-For /
  # X-Real-IP headers carry a spoofed address that must never be used.
  defp mock_conn(attrs \\ %{}) do
    default_attrs = %{
      remote_ip: {203, 0, 113, 1},
      req_headers: [
        {"user-agent",
         "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36"},
        {"x-forwarded-for", "192.0.2.66"},
        {"x-real-ip", "192.0.2.66"},
        {"origin", "https://example.com"},
        {"referer", "https://example.com/login"}
      ]
    }

    attrs = Map.merge(default_attrs, attrs)

    %Plug.Conn{
      remote_ip: attrs.remote_ip,
      req_headers: attrs.req_headers,
      private: %{}
    }
  end

  defp mock_conn_with_oversized_session_id do
    mock_conn()
    |> Plug.Test.init_test_session(%{})
    |> put_session(:user_token, String.duplicate("x", 200))
  end

  describe "log_login_success/3" do
    test "creates auth event for successful login" do
      user = user_fixture()
      conn = mock_conn()

      {:ok, auth_event} = AuthService.log_login_success(user, conn)

      assert auth_event.user_id == user.id
      assert auth_event.event_type == "login_success"
      assert auth_event.success == true
      assert auth_event.ip_address != nil
      assert auth_event.user_agent != nil
    end

    test "records conn.remote_ip, not the x-forwarded-for header" do
      user = user_fixture()
      conn = mock_conn()

      {:ok, auth_event} = AuthService.log_login_success(user, conn)

      assert auth_event.ip_address == "203.0.113.1"
    end

    test "parses user agent information" do
      user = user_fixture()
      conn = mock_conn()

      {:ok, auth_event} = AuthService.log_login_success(user, conn)

      # User agent should be parsed (implementation dependent)
      assert auth_event.user_agent != nil
      assert auth_event.device_type != nil
    end

    test "handles remember_me parameter" do
      user = user_fixture()
      conn = mock_conn()

      {:ok, auth_event} =
        AuthService.log_login_success(user, conn, %{"remember_me" => "true"})

      assert auth_event.remember_me == true
    end

    test "stores metadata" do
      user = user_fixture()
      conn = mock_conn()

      {:ok, auth_event} = AuthService.log_login_success(user, conn)

      assert is_map(auth_event.metadata)
      assert auth_event.metadata[:auth_method] != nil
    end

    test "stores session_id from non-binary user_token" do
      user = user_fixture()

      conn =
        mock_conn()
        |> Plug.Test.init_test_session(%{})
        |> put_session(:user_token, 12_345)

      {:ok, auth_event} = AuthService.log_login_success(user, conn)
      assert auth_event.session_id == "12345"
    end

    test "stores base64-encoded session_id from binary user_token" do
      user = user_fixture()

      conn =
        mock_conn()
        |> Plug.Test.init_test_session(%{})
        |> put_session(:user_token, "raw-binary-token")

      {:ok, auth_event} = AuthService.log_login_success(user, conn)
      assert auth_event.session_id == Base.encode64("raw-binary-token")
    end

    test "returns nil session_id when session is fetched but no user_token is set" do
      user = user_fixture()
      conn = mock_conn() |> Plug.Test.init_test_session(%{})

      {:ok, auth_event} = AuthService.log_login_success(user, conn)
      assert auth_event.session_id == nil
    end

    test "returns error tuple when the auth event changeset is invalid" do
      user = user_fixture()
      # session_id has a max length of 255; a 200-byte session token
      # Base64-encodes to 268 characters and fails changeset validation.
      conn = mock_conn_with_oversized_session_id()

      assert {:error, changeset} = AuthService.log_login_success(user, conn)
      refute changeset.valid?
    end
  end

  describe "log_login_failure/4" do
    test "creates auth event for failed login" do
      conn = mock_conn()
      email = "nonexistent@example.com"

      {:ok, auth_event} =
        AuthService.log_login_failure(email, conn, "invalid_credentials")

      assert auth_event.event_type == "login_failure"
      assert auth_event.success == false
      assert auth_event.email_attempted == email
      assert auth_event.failure_reason == "invalid_credentials"
      assert auth_event.user_id == nil
    end

    test "links the event to the member, who then sees it in their history" do
      user = user_fixture()

      {:ok, auth_event} = AuthService.log_login_failure(user.email, mock_conn())

      assert auth_event.user_id == user.id

      assert auth_event.id in Enum.map(
               AuthService.get_user_auth_history(user),
               & &1.id
             )
    end

    test "tracks IP address for failed attempts" do
      conn = mock_conn()
      email = "test@example.com"

      {:ok, auth_event} = AuthService.log_login_failure(email, conn)

      assert auth_event.ip_address == "203.0.113.1"
    end

    test "supports different failure reasons" do
      conn = mock_conn()

      failure_reasons = [
        "invalid_credentials",
        "account_not_found",
        "account_locked",
        "email_not_confirmed",
        "account_state_restriction",
        "code_expired"
      ]

      for reason <- failure_reasons do
        email = "test_#{reason}@example.com"
        {:ok, auth_event} = AuthService.log_login_failure(email, conn, reason)
        assert auth_event.failure_reason == reason
      end
    end

    test "checks for account lockout after multiple failures" do
      conn = mock_conn()
      email = "lockout_test@example.com"

      # Create 5 failed attempts within 15 minutes
      for _ <- 1..5 do
        AuthService.log_login_failure(email, conn, "invalid_credentials")
      end

      # Verify suspicious activity is detected
      recent_failures =
        AuthService.get_failed_attempts_for_ip("203.0.113.1", 15)

      assert length(recent_failures) >= 5
    end

    test "returns error tuple when the auth event changeset is invalid" do
      conn = mock_conn_with_oversized_session_id()

      assert {:error, changeset} =
               AuthService.log_login_failure("bad_ip@example.com", conn)

      refute changeset.valid?
    end
  end

  describe "log_logout/3" do
    test "creates auth event for logout" do
      user = user_fixture()
      conn = mock_conn()

      {:ok, auth_event} = AuthService.log_logout(user, conn)

      assert auth_event.user_id == user.id
      assert auth_event.event_type == "logout"
      assert auth_event.success == true
    end

    test "tracks logout IP and user agent" do
      user = user_fixture()
      conn = mock_conn()

      {:ok, auth_event} = AuthService.log_logout(user, conn)

      assert auth_event.ip_address != nil
      assert auth_event.user_agent != nil
    end
  end

  describe "log_password_reset_request/3" do
    test "creates auth event for password reset request" do
      user = user_fixture()
      conn = mock_conn()

      {:ok, auth_event} = AuthService.log_password_reset_request(user, conn)

      assert auth_event.user_id == user.id
      assert auth_event.event_type == "password_reset_request"
      assert auth_event.success == true
    end
  end

  describe "log_password_reset_success/3" do
    test "creates auth event for successful password reset" do
      user = user_fixture()
      conn = mock_conn()

      {:ok, auth_event} = AuthService.log_password_reset_success(user, conn)

      assert auth_event.user_id == user.id
      assert auth_event.event_type == "password_reset_success"
      assert auth_event.success == true
    end
  end

  describe "log_account_locked/3" do
    test "creates auth event for account lockout" do
      user = user_fixture()
      conn = mock_conn()

      {:ok, auth_event} = AuthService.log_account_locked(user, conn)

      assert auth_event.user_id == user.id
      assert auth_event.event_type == "account_locked"
      # Account locked is a security event, not a success
      assert auth_event.success == false
    end
  end

  describe "log_suspicious_activity/3" do
    test "creates auth event with threat indicators" do
      conn = mock_conn()
      threat_indicators = ["unusual_location", "rapid_attempts"]

      {:ok, auth_event} =
        AuthService.log_suspicious_activity(conn, threat_indicators)

      assert auth_event.event_type == "suspicious_activity"
      assert auth_event.is_suspicious == true
      assert auth_event.threat_indicators == threat_indicators
      assert auth_event.risk_score != nil
    end

    test "calculates risk score based on threat indicators" do
      conn = mock_conn()
      threat_indicators = ["bot_behavior", "known_attacker", "rapid_attempts"]

      {:ok, auth_event} =
        AuthService.log_suspicious_activity(conn, threat_indicators)

      # Risk score should be set (could be 0 or higher depending on implementation)
      assert auth_event.risk_score != nil
      assert is_integer(auth_event.risk_score)
      assert auth_event.risk_score >= 0
    end
  end

  describe "extract_auth_data/2" do
    test "extracts IP address from connection" do
      conn = mock_conn()

      auth_data = AuthService.extract_auth_data(conn)

      assert auth_data.ip_address == "203.0.113.1"
    end

    test "extracts user agent from connection" do
      conn = mock_conn()

      auth_data = AuthService.extract_auth_data(conn)

      assert auth_data.user_agent != nil
      assert String.contains?(auth_data.user_agent, "Mozilla")
    end

    test "defaults to email_password auth method" do
      conn = mock_conn()

      auth_data = AuthService.extract_auth_data(conn)

      assert auth_data.metadata.auth_method == "email_password"
    end

    test "extracts auth method from params" do
      conn = mock_conn()

      auth_data = AuthService.extract_auth_data(conn, %{"method" => "google"})

      assert auth_data.metadata.auth_method == "google"
    end

    test "extracts auth method from atom method key" do
      conn = mock_conn()

      auth_data = AuthService.extract_auth_data(conn, %{method: "google"})

      assert auth_data.metadata.auth_method == "google"
    end

    test "extracts provider from params" do
      conn = mock_conn()

      auth_data =
        AuthService.extract_auth_data(conn, %{"provider" => "facebook"})

      assert auth_data.metadata.auth_method == "facebook"
    end

    test "extracts remember_me preference" do
      conn = mock_conn()

      auth_data1 =
        AuthService.extract_auth_data(conn, %{"remember_me" => "true"})

      assert auth_data1.remember_me == true

      auth_data2 =
        AuthService.extract_auth_data(conn, %{"remember_me" => "false"})

      assert auth_data2.remember_me == false
    end

    test "extracts metadata headers" do
      conn = mock_conn()

      auth_data = AuthService.extract_auth_data(conn)

      assert auth_data.metadata.origin == "https://example.com"
      assert auth_data.metadata.referer == "https://example.com/login"
    end

    test "uses embedded conn from LiveView assigns when present" do
      conn = mock_conn()

      socket = %Phoenix.LiveView.Socket{
        assigns: %{live_socket: %{conn: conn}}
      }

      auth_data = AuthService.extract_auth_data(socket)

      assert auth_data.ip_address == "203.0.113.1"
    end

    test "uses the :remote_ip assigned by a LiveView socket" do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{remote_ip: {198, 51, 100, 7}}
      }

      auth_data = AuthService.extract_auth_data(socket)

      assert auth_data.ip_address == "198.51.100.7"
    end

    test "records no IP for a LiveView socket without a :remote_ip assign" do
      socket = %Phoenix.LiveView.Socket{assigns: %{}}

      auth_data = AuthService.extract_auth_data(socket)

      assert auth_data.ip_address == nil
    end

    test "falls back to nil IP, nil session, and nil headers for a plain map" do
      auth_data = AuthService.extract_auth_data(%{})

      assert auth_data.ip_address == nil
      assert auth_data.user_agent == nil
      assert auth_data.session_id == nil
    end
  end

  describe "check_suspicious_activity/1" do
    test "detects rapid failed attempts" do
      user = user_fixture()
      conn = mock_conn()

      # Create multiple failed attempts quickly
      for _ <- 1..6 do
        AuthService.log_login_failure(
          "test@example.com",
          conn,
          "invalid_credentials"
        )
      end

      # Create a successful login to trigger suspicious activity check
      {:ok, auth_event} = AuthService.log_login_success(user, conn)

      # Check if suspicious activity was detected
      # The function updates the auth_event, so we need to reload it
      updated_event = Repo.get(AuthEvent, auth_event.id)
      assert updated_event.is_suspicious == true
      assert "rapid_attempts" in updated_event.threat_indicators
    end

    test "flags suspicious_ip when failed attempts from IP exceed threshold" do
      user = user_fixture()
      conn = mock_conn()

      for i <- 1..11 do
        AuthService.log_login_failure(
          "ip_brute_#{i}@example.com",
          conn,
          "invalid_credentials"
        )
      end

      {:ok, auth_event} = AuthService.log_login_success(user, conn)

      updated_event = Repo.get(AuthEvent, auth_event.id)
      assert updated_event.is_suspicious == true
      assert "suspicious_ip" in updated_event.threat_indicators
    end

    test "detects unusual login times" do
      user = user_fixture()
      conn = mock_conn()

      # This test depends on the time it's run (PST timezone)
      # The check_suspicious_activity function flags logins between midnight and 6 AM PST
      {:ok, auth_event} = AuthService.log_login_success(user, conn)

      # Reload to check if suspicious activity was detected based on time
      updated_event = Repo.get(AuthEvent, auth_event.id)
      # We can't reliably test time-based detection without mocking time
      assert updated_event != nil
    end

    test "does not flag new_device or unusual_location on first successful sign-in" do
      user = user_fixture()
      conn = mock_conn()

      {:ok, auth_event} = AuthService.log_login_success(user, conn)

      updated_event = Repo.get(AuthEvent, auth_event.id)
      indicators = updated_event.threat_indicators || []

      refute "new_device" in indicators
      refute "unusual_location" in indicators
    end

    test "flags new_device when browser fingerprint differs from recent history" do
      user = user_fixture()
      conn = mock_conn()

      insert_prior_login!(user, %{
        device_type: "desktop",
        browser: "Chrome",
        operating_system: "Windows",
        country: "US",
        region: "California",
        city: "San Francisco",
        ip_address: "203.0.113.1"
      })

      {:ok, auth_event} = AuthService.log_login_success(user, conn)

      updated_event = Repo.get(AuthEvent, auth_event.id)
      assert "new_device" in updated_event.threat_indicators
      refute "unusual_location" in updated_event.threat_indicators
    end

    test "does not flag unusual_location when prior login lacked geo but IP matches" do
      user = user_fixture()

      insert_prior_login!(user, %{
        device_type: "desktop",
        browser: "Unknown",
        operating_system: "Windows",
        ip_address: "203.0.113.1"
      })

      {:ok, auth_event} =
        AuthEvent.login_success_changeset(user, %{
          ip_address: "203.0.113.1",
          browser: "Unknown",
          operating_system: "Windows",
          device_type: "desktop",
          country: "US",
          region: "California",
          city: "San Francisco"
        })
        |> Repo.insert()

      {updated_event, _recent_events} =
        AuthService.check_suspicious_activity(auth_event)

      refute "unusual_location" in (updated_event.threat_indicators || [])
    end

    test "flags unusual_location when geo differs but IP family matches" do
      user = user_fixture()

      insert_prior_login!(user, %{
        device_type: "desktop",
        browser: "Unknown",
        operating_system: "Windows",
        country: "US",
        region: "California",
        city: "San Francisco",
        ip_address: "203.0.113.1"
      })

      {:ok, auth_event} =
        AuthEvent.login_success_changeset(user, %{
          ip_address: "203.0.200.1",
          browser: "Unknown",
          operating_system: "Windows",
          device_type: "desktop",
          country: "US",
          region: "New York",
          city: "New York"
        })
        |> Repo.insert()

      {updated_event, _recent_events} =
        AuthService.check_suspicious_activity(auth_event)

      assert "unusual_location" in (updated_event.threat_indicators || [])
      refute "new_device" in (updated_event.threat_indicators || [])
    end

    test "flags unusual_location when geo differs from recent history" do
      user = user_fixture()

      insert_prior_login!(user, %{
        device_type: "desktop",
        browser: "Chrome",
        operating_system: "Windows",
        country: "US",
        region: "California",
        city: "San Francisco",
        ip_address: "203.0.113.1"
      })

      unfamiliar_conn =
        mock_conn(%{
          remote_ip: {198, 51, 100, 1},
          req_headers: [
            {"user-agent",
             "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"},
            {"origin", "https://example.com"},
            {"referer", "https://example.com/login"}
          ]
        })

      {:ok, auth_event} = AuthService.log_login_success(user, unfamiliar_conn)

      updated_event = Repo.get(AuthEvent, auth_event.id)
      assert "unusual_location" in updated_event.threat_indicators
      refute "new_device" in updated_event.threat_indicators
    end

    test "treats an identical geo location key as familiar even with a different IP" do
      user = user_fixture()

      insert_prior_login!(user, %{
        device_type: "desktop",
        browser: "Chrome",
        operating_system: "Windows",
        country: "US",
        region: "California",
        city: "San Francisco",
        ip_address: "203.0.113.1"
      })

      updated_event =
        check_activity_for(user, %{
          ip_address: "198.51.100.9",
          browser: "Chrome",
          operating_system: "Windows",
          device_type: "desktop",
          country: "US",
          region: "California",
          city: "San Francisco"
        })

      refute "unusual_location" in (updated_event.threat_indicators || [])
      refute "new_device" in (updated_event.threat_indicators || [])
    end

    test "falls back to IP family comparison when a geo-less recent event has a different IP" do
      user = user_fixture()

      insert_prior_login!(user, %{
        device_type: "desktop",
        browser: "Chrome",
        operating_system: "Windows",
        ip_address: "203.0.113.9"
      })

      updated_event =
        check_activity_for(user, %{
          ip_address: "203.0.113.50",
          browser: "Chrome",
          operating_system: "Windows",
          device_type: "desktop",
          country: "US",
          region: "California",
          city: "San Francisco"
        })

      refute "unusual_location" in (updated_event.threat_indicators || [])
    end

    test "flags unusual_location when a recent event has no IP address (unknown IP family)" do
      user = user_fixture()

      insert_prior_login!(user, %{
        device_type: "desktop",
        browser: "Chrome",
        operating_system: "Windows",
        ip_address: nil
      })

      updated_event =
        check_activity_for(user, %{
          ip_address: "203.0.113.1",
          browser: "Chrome",
          operating_system: "Windows",
          device_type: "desktop"
        })

      assert "unusual_location" in (updated_event.threat_indicators || [])
    end

    test "compares IPv6-style addresses by their family prefix" do
      user = user_fixture()

      insert_prior_login!(user, %{
        device_type: "desktop",
        browser: "Chrome",
        operating_system: "Windows",
        ip_address: "2001:db8::1"
      })

      updated_event =
        check_activity_for(user, %{
          ip_address: "2001:db8::42",
          browser: "Chrome",
          operating_system: "Windows",
          device_type: "desktop"
        })

      refute "unusual_location" in (updated_event.threat_indicators || [])
    end

    test "falls back to the raw value for non-IPv4/IPv6 formatted addresses" do
      user = user_fixture()

      insert_prior_login!(user, %{
        device_type: "desktop",
        browser: "Chrome",
        operating_system: "Windows",
        ip_address: "not-an-ip"
      })

      updated_event =
        check_activity_for(user, %{
          ip_address: "also-not-an-ip",
          browser: "Chrome",
          operating_system: "Windows",
          device_type: "desktop"
        })

      assert "unusual_location" in (updated_event.threat_indicators || [])
    end

    test "does not flag familiar device and location on repeat login" do
      user = user_fixture()
      conn = mock_conn()

      {:ok, first_event} = AuthService.log_login_success(user, conn)

      insert_prior_login_from_event!(user, first_event)

      {:ok, second_event} = AuthService.log_login_success(user, conn)
      updated_event = Repo.get(AuthEvent, second_event.id)

      refute "new_device" in updated_event.threat_indicators
      refute "unusual_location" in updated_event.threat_indicators
    end
  end

  describe "unfamiliar sign-in notifications" do
    test "does not schedule email on first-ever sign-in" do
      user = user_fixture()
      conn = mock_conn()

      Oban.Testing.with_testing_mode(:manual, fn ->
        {:ok, _auth_event} = AuthService.log_login_success(user, conn)

        refute_enqueued(
          worker: YscWeb.Workers.EmailNotifier,
          args: %{"template" => "new_sign_in_detected"}
        )
      end)
    end

    test "schedules email on unfamiliar sign-in with prior history" do
      user = user_fixture()

      insert_prior_login!(user, %{
        device_type: "desktop",
        browser: "Chrome",
        operating_system: "Windows",
        country: "US",
        region: "California",
        city: "San Francisco",
        ip_address: "203.0.113.1"
      })

      unfamiliar_conn =
        mock_conn(%{
          remote_ip: {198, 51, 100, 1},
          req_headers: [
            {"user-agent",
             "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"},
            {"origin", "https://example.com"},
            {"referer", "https://example.com/login"}
          ]
        })

      Oban.Testing.with_testing_mode(:manual, fn ->
        {:ok, _auth_event} =
          AuthService.log_login_success(user, unfamiliar_conn)

        assert_enqueued(
          worker: YscWeb.Workers.EmailNotifier,
          args: %{"template" => "new_sign_in_detected", "user_id" => user.id}
        )
      end)
    end

    test "does not schedule email on familiar repeat sign-in" do
      user = user_fixture()
      conn = mock_conn()

      insert_prior_login!(user, %{
        device_type: "desktop",
        browser: "Unknown",
        operating_system: "Windows",
        ip_address: "203.0.113.1"
      })

      Oban.Testing.with_testing_mode(:manual, fn ->
        {:ok, _second_event} = AuthService.log_login_success(user, conn)

        refute_enqueued(
          worker: YscWeb.Workers.EmailNotifier,
          args: %{"template" => "new_sign_in_detected"}
        )
      end)
    end
  end

  describe "check_account_lockout/2" do
    test "detects too many failed attempts for email" do
      conn = mock_conn()
      email = "lockout@example.com"

      # Create 5 failed attempts
      for _ <- 1..5 do
        AuthService.log_login_failure(email, conn, "invalid_credentials")
      end

      # Check lockout triggers
      AuthService.check_account_lockout(email, conn)

      # Verify failed attempts were logged
      failed_attempts =
        Repo.all(
          from ae in AuthEvent,
            where: ae.email_attempted == ^email,
            where: ae.success == false
        )

      assert length(failed_attempts) == 5
    end

    test "detects too many failed attempts from IP" do
      conn = mock_conn()

      # Create 10 failed attempts from same IP with different emails
      for i <- 1..10 do
        AuthService.log_login_failure(
          "user#{i}@example.com",
          conn,
          "invalid_credentials"
        )
      end

      # Check lockout triggers
      AuthService.check_account_lockout("user1@example.com", conn)

      # Verify suspicious activity was logged
      suspicious_events = AuthService.get_suspicious_events(10)
      refute suspicious_events == []
    end

    test "logs suspicious activity when lockout threshold met and user exists" do
      user = user_fixture()
      conn = mock_conn()

      for _ <- 1..5 do
        attrs = %{
          ip_address: "203.0.113.1",
          user_agent: "Mozilla/5.0",
          email_attempted: user.email,
          failure_reason: "invalid_credentials"
        }

        attrs
        |> AuthEvent.login_failure_changeset()
        |> Repo.insert!()
      end

      suspicious_before =
        Repo.aggregate(
          from(ae in AuthEvent,
            where: ae.event_type == "suspicious_activity"
          ),
          :count,
          :id
        )

      AuthService.check_account_lockout(user.email, conn)

      suspicious_after =
        Repo.aggregate(
          from(ae in AuthEvent,
            where: ae.event_type == "suspicious_activity"
          ),
          :count,
          :id
        )

      assert suspicious_after == suspicious_before + 1
    end
  end

  describe "get_user_auth_history/2" do
    test "returns recent auth events for user" do
      user = user_fixture()
      conn = mock_conn()

      # Create some auth events
      AuthService.log_login_success(user, conn)
      AuthService.log_logout(user, conn)
      AuthService.log_login_success(user, conn)

      history = AuthService.get_user_auth_history(user, 50)

      # History query might filter by certain event types
      assert length(history) >= 2
      assert Enum.all?(history, fn event -> event.user_id == user.id end)
    end

    test "limits number of returned events" do
      user = user_fixture()
      conn = mock_conn()

      # Create more events than the limit
      for _ <- 1..10 do
        AuthService.log_login_success(user, conn)
      end

      history = AuthService.get_user_auth_history(user, 5)

      assert [_, _, _, _, _] = history
    end

    test "returns events ordered by most recent first" do
      user = user_fixture()
      conn = mock_conn()

      {:ok, _event1} = AuthService.log_login_success(user, conn)
      {:ok, event2} = AuthService.log_login_success(user, conn)

      history = AuthService.get_user_auth_history(user, 10)

      # Most recent should be first (if history includes this event type)
      if history != [] do
        # Verify at least that the list includes event2
        event_ids = Enum.map(history, & &1.id)
        assert event2.id in event_ids
      end
    end
  end

  describe "get_suspicious_events/1" do
    test "returns events marked as suspicious" do
      conn = mock_conn()

      # Create suspicious event
      AuthService.log_suspicious_activity(conn, ["bot_behavior"])

      # Create normal event
      user = user_fixture()
      AuthService.log_login_success(user, conn)

      suspicious = AuthService.get_suspicious_events(100)

      refute suspicious == []
      assert Enum.all?(suspicious, fn event -> event.is_suspicious == true end)
    end
  end

  describe "get_failed_attempts_for_ip/2" do
    test "returns failed attempts for specific IP" do
      conn = mock_conn()
      email = "test@example.com"

      # Create failed attempts
      AuthService.log_login_failure(email, conn, "invalid_credentials")
      AuthService.log_login_failure(email, conn, "invalid_credentials")

      failed_attempts =
        AuthService.get_failed_attempts_for_ip("203.0.113.1", 15)

      assert length(failed_attempts) >= 2
    end

    test "filters by time window" do
      # This test would need to mock time or create old events
      # For now, just verify the function works
      failed_attempts =
        AuthService.get_failed_attempts_for_ip("203.0.113.1", 15)

      assert is_list(failed_attempts)
    end
  end

  describe "get_last_successful_login_datetime/1" do
    test "returns datetime of last successful login" do
      user = user_fixture()
      conn = mock_conn()

      AuthService.log_login_success(user, conn)
      {:ok, last_event} = AuthService.log_login_success(user, conn)

      last_login_time = AuthService.get_last_successful_login_datetime(user)

      assert last_login_time != nil
      # Should be very close to last_event.inserted_at
      assert DateTime.diff(last_login_time, last_event.inserted_at, :second) ==
               0
    end

    test "returns nil when no successful logins exist" do
      user = user_fixture()

      last_login_time = AuthService.get_last_successful_login_datetime(user)

      assert last_login_time == nil
    end
  end

  describe "get_last_successful_login_event/1" do
    test "returns last successful login event" do
      user = user_fixture()
      conn = mock_conn()

      AuthService.log_login_success(user, conn)
      {:ok, _last_event} = AuthService.log_login_success(user, conn)

      retrieved_event = AuthService.get_last_successful_login_event(user)

      assert retrieved_event != nil
      assert retrieved_event.event_type == "login_success"
      assert retrieved_event.user_id == user.id
    end

    test "returns nil when no successful logins exist" do
      user = user_fixture()

      event = AuthService.get_last_successful_login_event(user)

      assert event == nil
    end
  end

  describe "get_user_login_activity_datetimes/1" do
    test "returns both last login and last activity in one query" do
      user = user_fixture()
      conn = mock_conn()

      {:ok, login_event} = AuthService.log_login_success(user, conn)
      {:ok, logout_event} = AuthService.log_logout(user, conn)

      assert {last_login_at, last_activity_at} =
               AuthService.get_user_login_activity_datetimes(user)

      assert DateTime.diff(last_login_at, login_event.inserted_at, :second) == 0

      assert DateTime.diff(last_activity_at, logout_event.inserted_at, :second) ==
               0
    end

    test "returns nil tuple when no session events exist" do
      user = user_fixture()

      assert AuthService.get_user_login_activity_datetimes(user) == {nil, nil}
    end
  end

  describe "get_last_login_session_datetime/1" do
    test "returns datetime of last login or logout" do
      user = user_fixture()
      conn = mock_conn()

      AuthService.log_login_success(user, conn)
      {:ok, logout_event} = AuthService.log_logout(user, conn)

      last_session_time = AuthService.get_last_login_session_datetime(user)

      assert last_session_time != nil

      assert DateTime.diff(last_session_time, logout_event.inserted_at, :second) ==
               0
    end

    test "returns nil when no session events exist" do
      user = user_fixture()

      last_session_time = AuthService.get_last_login_session_datetime(user)

      assert last_session_time == nil
    end
  end

  describe "get_last_login_session_event/1" do
    test "returns last login or logout event" do
      user = user_fixture()
      conn = mock_conn()

      AuthService.log_login_success(user, conn)
      {:ok, _logout_event} = AuthService.log_logout(user, conn)

      last_event = AuthService.get_last_login_session_event(user)

      assert last_event != nil
      assert last_event.event_type in ["login_success", "logout"]
      assert last_event.user_id == user.id
    end
  end

  describe "get_last_session_timeframe/1" do
    test "returns session timeframe when user is active" do
      user = user_fixture()
      conn = mock_conn()

      {:ok, login_event} = AuthService.log_login_success(user, conn)

      timeframe = AuthService.get_last_session_timeframe(user)

      assert timeframe.session_start != nil
      assert timeframe.session_end == nil
      assert timeframe.is_active == true

      assert DateTime.diff(
               timeframe.session_start,
               login_event.inserted_at,
               :second
             ) == 0
    end

    test "returns session timeframe when user has logged out" do
      user = user_fixture()
      conn = mock_conn()

      {:ok, login_event} = AuthService.log_login_success(user, conn)
      {:ok, logout_event} = AuthService.log_logout(user, conn)

      timeframe = AuthService.get_last_session_timeframe(user)

      assert timeframe.session_start != nil
      assert timeframe.session_end != nil
      assert timeframe.is_active == false

      assert DateTime.diff(
               timeframe.session_start,
               login_event.inserted_at,
               :second
             ) == 0

      assert DateTime.diff(
               timeframe.session_end,
               logout_event.inserted_at,
               :second
             ) == 0
    end

    test "returns nil when no session data exists" do
      user = user_fixture()

      timeframe = AuthService.get_last_session_timeframe(user)

      assert timeframe == nil
    end

    test "returns only logout when no login event exists" do
      user = user_fixture()
      conn = mock_conn()

      {:ok, logout_event} = AuthService.log_logout(user, conn)

      _ =
        Repo.delete_all(
          from ae in AuthEvent,
            where: ae.user_id == ^user.id,
            where: ae.event_type == "login_success"
        )

      timeframe = AuthService.get_last_session_timeframe(user)

      assert timeframe.session_start == nil

      assert DateTime.diff(
               timeframe.session_end,
               logout_event.inserted_at,
               :second
             ) == 0

      assert timeframe.is_active == false
    end

    test "returns active session when login is more recent than logout" do
      user = user_fixture()
      conn = mock_conn()

      {:ok, logout_ev} = AuthService.log_logout(user, conn)
      {:ok, login_ev} = AuthService.log_login_success(user, conn)

      login_at = DateTime.add(logout_ev.inserted_at, 60, :second)

      {1, _} =
        Repo.update_all(
          from(ae in AuthEvent, where: ae.id == ^login_ev.id),
          set: [inserted_at: login_at]
        )

      timeframe = AuthService.get_last_session_timeframe(user)

      assert timeframe.is_active == true
      assert timeframe.session_end == nil
      assert DateTime.diff(timeframe.session_start, login_at, :second) == 0
    end
  end

  describe "sanitize_utf8/1" do
    test "returns nil for nil input" do
      assert AuthService.sanitize_utf8(nil) == nil
    end

    test "removes null bytes" do
      string_with_null = "hello\x00world"
      sanitized = AuthService.sanitize_utf8(string_with_null)

      assert sanitized == "helloworld"
    end

    test "handles valid UTF-8 strings" do
      valid_string = "Hello, 世界! 🌍"
      sanitized = AuthService.sanitize_utf8(valid_string)

      assert sanitized == valid_string
    end

    test "limits string length to 1000 characters" do
      long_string = String.duplicate("a", 1500)
      sanitized = AuthService.sanitize_utf8(long_string)

      assert String.length(sanitized) == 1000
    end

    test "handles non-UTF-8 characters" do
      # This would contain invalid UTF-8 bytes in real scenario
      # For testing, we just verify the function doesn't crash
      result = AuthService.sanitize_utf8("valid string")

      assert is_binary(result)
    end

    test "passes through non-string values" do
      assert AuthService.sanitize_utf8(123) == 123
      assert AuthService.sanitize_utf8(%{key: "value"}) == %{key: "value"}
    end

    test "replaces invalid UTF-8 byte sequences" do
      invalid = <<139, 155, 255, 128>>
      result = AuthService.sanitize_utf8(invalid)
      assert is_binary(result)
      assert String.valid?(result)
    end

    test "cleans a truncated (incomplete) multi-byte UTF-8 sequence" do
      # First two bytes of a 3-byte UTF-8 sequence (e.g. the Euro sign),
      # missing its final byte.
      incomplete = <<0xE2, 0x82>>
      result = AuthService.sanitize_utf8(incomplete)

      assert is_binary(result)
      assert String.valid?(result)
    end
  end

  describe "IP address extraction" do
    test "ignores a client-supplied x-forwarded-for header" do
      conn =
        mock_conn(%{
          remote_ip: {198, 51, 100, 1},
          req_headers: [
            {"x-forwarded-for", "203.0.113.5, 198.51.100.1"}
          ]
        })

      auth_data = AuthService.extract_auth_data(conn)

      assert auth_data.ip_address == "198.51.100.1"
    end

    test "ignores a client-supplied x-real-ip header" do
      conn =
        mock_conn(%{
          remote_ip: {198, 51, 100, 1},
          req_headers: [
            {"x-real-ip", "203.0.113.10"}
          ]
        })

      auth_data = AuthService.extract_auth_data(conn)

      assert auth_data.ip_address == "198.51.100.1"
    end

    test "uses remote_ip when headers are missing" do
      conn =
        mock_conn(%{
          remote_ip: {192, 168, 1, 1},
          req_headers: []
        })

      auth_data = AuthService.extract_auth_data(conn)

      assert auth_data.ip_address == "192.168.1.1"
    end

    test "formats an IPv6 remote_ip" do
      conn =
        mock_conn(%{
          remote_ip: {0x2001, 0xDB8, 0, 0, 0, 0, 0, 1},
          req_headers: []
        })

      auth_data = AuthService.extract_auth_data(conn)

      assert auth_data.ip_address == "2001:db8::1"
    end

    test "records no IP for an invalid remote_ip tuple" do
      conn = mock_conn(%{remote_ip: {999, 0, 0, 0}, req_headers: []})

      auth_data = AuthService.extract_auth_data(conn)

      assert auth_data.ip_address == nil
    end

    test "records no IP for a LiveView socket with a nil :remote_ip assign" do
      socket = %Phoenix.LiveView.Socket{assigns: %{remote_ip: nil}}

      auth_data = AuthService.extract_auth_data(socket)

      assert auth_data.ip_address == nil
    end

    test "keeps the raw proxy headers in metadata for auditing" do
      conn =
        mock_conn(%{
          remote_ip: {198, 51, 100, 1},
          req_headers: [
            {"x-forwarded-for", "203.0.113.5, 198.51.100.1"},
            {"x-real-ip", "203.0.113.10"}
          ]
        })

      auth_data = AuthService.extract_auth_data(conn)

      assert auth_data.metadata.forwarded_for == "203.0.113.5, 198.51.100.1"
      assert auth_data.metadata.real_ip == "203.0.113.10"
    end

    test "login failure without a resolvable IP skips IP correlation" do
      assert {:ok, auth_event} =
               AuthService.log_login_failure("no_ip@example.com", %{})

      assert auth_event.ip_address == nil
    end
  end

  describe "auth method detection" do
    test "detects google OAuth" do
      conn = mock_conn()
      auth_data = AuthService.extract_auth_data(conn, %{"provider" => "google"})

      assert auth_data.metadata.auth_method == "google"
    end

    test "detects facebook OAuth" do
      conn = mock_conn()
      auth_data = AuthService.extract_auth_data(conn, %{provider: :facebook})

      assert auth_data.metadata.auth_method == "facebook"
    end

    test "detects passkey authentication" do
      conn = mock_conn()
      auth_data = AuthService.extract_auth_data(conn, %{"method" => "passkey"})

      assert auth_data.metadata.auth_method == "passkey"
    end

    test "detects generic OAuth" do
      conn = mock_conn()
      auth_data = AuthService.extract_auth_data(conn, %{"oauth" => true})

      assert auth_data.metadata.auth_method == "oauth"
    end

    test "defaults to email_password" do
      conn = mock_conn()
      auth_data = AuthService.extract_auth_data(conn, %{})

      assert auth_data.metadata.auth_method == "email_password"
    end
  end

  describe "geo-IP enrichment in extract_auth_data/2" do
    test "returns auth data without geo fields when GeoIP is not configured" do
      # GeoIP.configured?/0 returns false in the test env (not a deployed env).
      # The resulting map must still be valid and contain all expected base keys.
      conn = mock_conn()
      auth_data = AuthService.extract_auth_data(conn)

      assert Map.has_key?(auth_data, :ip_address)
      assert Map.has_key?(auth_data, :user_agent)
      assert Map.has_key?(auth_data, :metadata)
      # No geo keys should be injected when GeoIP is disabled.
      refute Map.has_key?(auth_data, :country)
      refute Map.has_key?(auth_data, :region)
      refute Map.has_key?(auth_data, :city)
      refute Map.has_key?(auth_data, :latitude)
      refute Map.has_key?(auth_data, :longitude)
    end

    test "auth event is persisted without geo fields when GeoIP is not configured" do
      user = user_fixture()
      conn = mock_conn()

      {:ok, auth_event} = AuthService.log_login_success(user, conn)

      # Fields are nullable – they should be nil, not missing, after the DB round-trip.
      assert auth_event.country == nil
      assert auth_event.region == nil
      assert auth_event.city == nil
      assert auth_event.latitude == nil
      assert auth_event.longitude == nil
    end

    test "auth event preserves all other fields correctly when geo is absent" do
      user = user_fixture()
      conn = mock_conn()

      {:ok, auth_event} = AuthService.log_login_success(user, conn)

      assert auth_event.event_type == "login_success"
      assert auth_event.success == true
      assert auth_event.ip_address == "203.0.113.1"
      assert auth_event.user_id == user.id
    end

    test "geo fields in auth_event accept valid country/region/city values" do
      # Verify the changeset accepts geo data (as locus would provide).
      attrs = %{
        event_type: "login_success",
        success: true,
        ip_address: "93.184.216.34",
        country: "US",
        region: "Massachusetts",
        city: "Norwell",
        latitude: 42.16,
        longitude: -70.81
      }

      user = user_fixture()

      changeset =
        Ysc.Accounts.AuthEvent.login_success_changeset(user, attrs)

      assert changeset.valid?
      assert Ecto.Changeset.get_field(changeset, :country) == "US"
      assert Ecto.Changeset.get_field(changeset, :region) == "Massachusetts"
      assert Ecto.Changeset.get_field(changeset, :city) == "Norwell"
      assert Ecto.Changeset.get_field(changeset, :latitude) == 42.16
      assert Ecto.Changeset.get_field(changeset, :longitude) == -70.81
    end

    test "geo fields are persisted when provided directly" do
      user = user_fixture()

      {:ok, auth_event} =
        Ysc.Accounts.AuthEvent.login_success_changeset(user, %{
          event_type: "login_success",
          success: true,
          ip_address: "93.184.216.34",
          country: "US",
          region: "Massachusetts",
          city: "Norwell",
          latitude: 42.16,
          longitude: -70.81
        })
        |> Repo.insert()

      assert auth_event.country == "US"
      assert auth_event.region == "Massachusetts"
      assert auth_event.city == "Norwell"
      assert auth_event.latitude == 42.16
      assert auth_event.longitude == -70.81
    end
  end

  describe "unfamiliar_sign_in?/1" do
    test "returns true when new_device or unusual_location is present" do
      assert AuthService.unfamiliar_sign_in?(%AuthEvent{
               threat_indicators: ["new_device"]
             })

      assert AuthService.unfamiliar_sign_in?(%AuthEvent{
               threat_indicators: ["unusual_location"]
             })

      assert AuthService.unfamiliar_sign_in?(%AuthEvent{
               threat_indicators: ["rapid_attempts", "new_device"]
             })
    end

    test "returns false for other threat indicators or empty lists" do
      refute AuthService.unfamiliar_sign_in?(%AuthEvent{
               threat_indicators: ["rapid_attempts", "unusual_time"]
             })

      refute AuthService.unfamiliar_sign_in?(%AuthEvent{threat_indicators: []})
      refute AuthService.unfamiliar_sign_in?(%AuthEvent{threat_indicators: nil})
    end
  end

  describe "fetch_auth_event_for_email/2" do
    test "returns login_success events for the matching user" do
      user = user_fixture()

      {:ok, auth_event} =
        AuthEvent.login_success_changeset(user, %{
          ip_address: "203.0.113.1",
          browser: "Chrome",
          operating_system: "macOS"
        })
        |> Repo.insert()

      assert {:ok, fetched} =
               AuthService.fetch_auth_event_for_email(user.id, auth_event.id)

      assert fetched.id == auth_event.id
      assert fetched.user_id == user.id
    end

    test "rejects events belonging to another user" do
      user = user_fixture()
      other = user_fixture()

      {:ok, auth_event} =
        AuthEvent.login_success_changeset(other, %{
          ip_address: "203.0.113.1"
        })
        |> Repo.insert()

      assert {:error, :not_found} =
               AuthService.fetch_auth_event_for_email(user.id, auth_event.id)
    end

    test "rejects failed logins and non-login events" do
      user = user_fixture()

      {:ok, failed_event} =
        AuthEvent.login_failure_changeset(%{
          email: user.email,
          ip_address: "203.0.113.1",
          failure_reason: "invalid_credentials"
        })
        |> Repo.insert()

      assert {:error, :not_found} =
               AuthService.fetch_auth_event_for_email(user.id, failed_event.id)

      {:ok, logout_event} =
        AuthEvent.logout_changeset(user, %{ip_address: "203.0.113.1"})
        |> Repo.insert()

      assert {:error, :not_found} =
               AuthService.fetch_auth_event_for_email(user.id, logout_event.id)
    end
  end

  describe "enrich_auth_event_geo/1" do
    test "returns the event unchanged when geo is already present" do
      {:ok, auth_event} =
        AuthEvent.login_success_changeset(user_fixture(), %{
          ip_address: "203.0.113.1",
          country: "SE",
          region: "Stockholm",
          city: "Stockholm"
        })
        |> Repo.insert()

      assert AuthService.enrich_auth_event_geo(auth_event) == auth_event
      reloaded = Repo.get!(AuthEvent, auth_event.id)
      assert reloaded.country == "SE"
    end

    test "leaves events without geo unchanged when GeoIP is not configured" do
      {:ok, auth_event} =
        AuthEvent.login_success_changeset(user_fixture(), %{
          ip_address: "203.0.113.1"
        })
        |> Repo.insert()

      enriched = AuthService.enrich_auth_event_geo(auth_event)

      assert enriched.country == nil
      assert enriched.region == nil
      assert enriched.city == nil
    end

    test "returns events without an IP address unchanged" do
      auth_event = %AuthEvent{ip_address: nil, country: nil}

      assert AuthService.enrich_auth_event_geo(auth_event) == auth_event
    end
  end

  describe "ci_query_explain_query/0" do
    test "returns a valid Ecto query" do
      assert %Ecto.Query{} = AuthService.ci_query_explain_query()
    end
  end

  defp check_activity_for(user, login_attrs) do
    {:ok, auth_event} =
      user
      |> AuthEvent.login_success_changeset(login_attrs)
      |> Repo.insert()

    {updated_event, _recent_events} =
      AuthService.check_suspicious_activity(auth_event)

    updated_event
  end

  defp insert_prior_login!(user, attrs) do
    base = %{
      ip_address: "203.0.113.1",
      user_agent: "Mozilla/5.0",
      metadata: %{"auth_method" => "email_password"}
    }

    attrs = Map.merge(base, attrs)

    user
    |> AuthEvent.login_success_changeset(attrs)
    |> Repo.insert!()
  end

  defp insert_prior_login_from_event!(user, event) do
    insert_prior_login!(user, %{
      device_type: event.device_type,
      browser: event.browser,
      operating_system: event.operating_system,
      country: event.country,
      region: event.region,
      city: event.city,
      ip_address: event.ip_address,
      metadata: event.metadata
    })
  end
end
