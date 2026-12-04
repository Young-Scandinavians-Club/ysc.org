defmodule Ysc.SmsOptOutTest do
  use Ysc.DataCase, async: true

  alias Ysc.Sms
  alias Ysc.Sms.SmsReceived

  defp inbound!(from, body, at) do
    Repo.insert!(%SmsReceived{
      provider: :flowroute,
      provider_message_id: Ecto.UUID.generate(),
      from: from,
      to: "18005550100",
      body: body,
      inserted_at: at,
      updated_at: at
    })
  end

  describe "opted_out?/1" do
    test "false for a number we have never heard from" do
      refute Sms.opted_out?("+14155550201")
    end

    test "true after STOP, whatever the number's formatting" do
      inbound!("14155550202", " Stop ", ~U[2026-12-01 10:00:00Z])

      assert Sms.opted_out?("+14155550202")
      assert Sms.opted_out?("(415) 555-0202")
      refute Sms.opted_out?("+14155550203")
    end

    test "the latest command wins" do
      inbound!("14155550204", "STOP", ~U[2026-12-01 10:00:00Z])
      assert Sms.opted_out?("14155550204")

      inbound!("14155550204", "START", ~U[2026-12-02 10:00:00Z])
      refute Sms.opted_out?("14155550204")

      inbound!("14155550204", "STOPALL", ~U[2026-12-03 10:00:00Z])
      assert Sms.opted_out?("14155550204")
    end

    test "ordinary replies are not commands" do
      inbound!(
        "14155550205",
        "Thanks, see you Friday",
        ~U[2026-12-01 10:00:00Z]
      )

      refute Sms.opted_out?("14155550205")
    end

    test "unusable input is not opted out" do
      refute Sms.opted_out?(nil)
      refute Sms.opted_out?("123")
    end
  end
end
