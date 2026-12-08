defmodule Ysc.Bookings.WaiverRosterTest do
  use ExUnit.Case, async: true

  alias Ysc.Bookings.WaiverRoster
  alias Ysc.Repo

  @at ~U[2026-12-04 18:30:00.000000Z]

  defp guest(id, first, last, opts \\ []) do
    %{
      id: id,
      first_name: first,
      last_name: last,
      is_booking_user: Keyword.get(opts, :primary, false),
      is_child: Keyword.get(opts, :child, false)
    }
  end

  defp arrival(full_name, role, kind \\ "signed") do
    %{full_name: full_name, role: role, kind: kind, arrived_at: @at}
  end

  defp booking(guests, arrivals \\ [], signatures \\ []) do
    %{
      booking_guests: guests,
      check_ins: [%{arrivals: arrivals, signatures: signatures}]
    }
  end

  test "returns nil when check-ins were not preloaded" do
    assert WaiverRoster.build(%{
             booking_guests: [],
             check_ins: %Ecto.Association.NotLoaded{}
           }) ==
             nil
  end

  test "everyone is pending before anyone has signed" do
    %{guests: guests, extra_signers: extra} =
      WaiverRoster.build(
        booking([
          guest("1", "Anna", "Berg", primary: true),
          guest("2", "Lars", "Berg"),
          guest("3", "Mia", "Berg", child: true)
        ])
      )

    assert Enum.all?(
             Map.values(guests),
             &(&1.status == "pending" and is_nil(&1.at))
           )

    assert extra == []
  end

  test "matches the member by role even when the typed name differs" do
    %{guests: guests} =
      WaiverRoster.build(
        booking(
          [guest("1", "Anna", "Berg", primary: true)],
          [arrival("A. Berg-Lund", "member")]
        )
      )

    assert %{status: "signed", at: "2026-12-04T18:30:00.000000Z"} = guests["1"]
  end

  test "matches other adults by normalised name, ignoring case and middle names" do
    %{guests: guests, extra_signers: extra} =
      WaiverRoster.build(
        booking(
          [
            guest("1", "Anna", "Berg", primary: true),
            guest("2", "Lars", "Berg")
          ],
          [
            arrival("Anna Berg", "member"),
            arrival("  lars  erik BERG ", "adult_guest")
          ]
        )
      )

    assert guests["1"].status == "signed"
    assert guests["2"].status == "signed"
    assert extra == []
  end

  test "reports a returning arrival as on_file" do
    %{guests: guests} =
      WaiverRoster.build(
        booking(
          [
            guest("1", "Anna", "Berg", primary: true),
            guest("2", "Lars", "Berg")
          ],
          [
            arrival("Anna Berg", "member"),
            arrival("Lars Berg", "adult_guest", "returning")
          ]
        )
      )

    assert guests["2"].status == "on_file"
  end

  test "marks children named on a guardian signature as covered" do
    signature = %{
      minors: [%{"first_name" => "Mia", "last_name" => "Berg"}],
      signed_at: @at
    }

    %{guests: guests} =
      WaiverRoster.build(
        booking(
          [
            guest("1", "Anna", "Berg", primary: true),
            guest("3", "Mia", "Berg", child: true),
            guest("4", "Otto", "Berg", child: true)
          ],
          [arrival("Anna Berg", "member")],
          [signature]
        )
      )

    assert guests["3"].status == "covered"
    assert guests["4"].status == "pending"
  end

  test "an arrival matching nobody listed comes back as an extra signer" do
    %{guests: guests, extra_signers: [extra]} =
      WaiverRoster.build(
        booking(
          [
            guest("1", "Anna", "Berg", primary: true),
            guest("2", "Lars", "Berg")
          ],
          [arrival("Anna Berg", "member"), arrival("Sven Holm", "adult_guest")]
        )
      )

    assert guests["2"].status == "pending"

    assert %{full_name: "Sven Holm", role: "adult_guest", status: "signed"} =
             extra
  end

  test "one arrival is never claimed by two guests" do
    %{guests: guests} =
      WaiverRoster.build(
        booking(
          [
            guest("1", "Anna", "Berg", primary: true),
            guest("2", "Anna", "Berg")
          ],
          [arrival("Anna Berg", "member")]
        )
      )

    assert guests["1"].status == "signed"
    assert guests["2"].status == "pending"
  end

  describe "explicit guest links" do
    defp linked(full_name, role, guest_id, kind \\ "signed") do
      Map.put(arrival(full_name, role, kind), :booking_guest_id, guest_id)
    end

    test "an arrival linked to a guest belongs to them whatever name was typed" do
      %{guests: guests, extra_signers: extra} =
        WaiverRoster.build(
          booking(
            [
              guest("1", "Anna", "Berg", primary: true),
              guest("2", "Lars", "Berg")
            ],
            [linked("Somebody Else Entirely", "adult_guest", "2")]
          )
        )

      assert guests["2"].status == "signed"
      assert guests["1"].status == "pending"
      assert extra == []
    end

    test "a link wins over a name match for someone else" do
      %{guests: guests} =
        WaiverRoster.build(
          booking(
            [guest("1", "Lars", "Berg"), guest("2", "Lars", "Berg")],
            [linked("Lars Berg", "adult_guest", "2")]
          )
        )

      assert guests["2"].status == "signed"
      assert guests["1"].status == "pending"
    end

    test "a link to a guest that is not on this booking falls back to name matching" do
      %{guests: guests, extra_signers: extra} =
        WaiverRoster.build(
          booking(
            [guest("1", "Lars", "Berg")],
            [linked("Lars Berg", "adult_guest", "not-on-this-booking")]
          )
        )

      assert guests["1"].status == "signed"
      assert extra == []
    end

    test "a second arrival linked to the same guest is not silently dropped" do
      %{extra_signers: extra} =
        WaiverRoster.build(
          booking(
            [guest("1", "Lars", "Berg")],
            [
              linked("Lars Berg", "adult_guest", "1"),
              linked("Other Person", "adult_guest", "1")
            ]
          )
        )

      assert [%{full_name: "Other Person"}] = extra
    end
  end

  describe "assign_guests/2" do
    test "maps each arrival position to the guest it is" do
      guests = [
        guest("1", "Anna", "Berg", primary: true),
        guest("2", "Lars", "Berg")
      ]

      arrivals = [
        arrival("A. Berg-Lund", "member"),
        arrival("Lars Berg", "adult_guest"),
        arrival("Walk In", "adult_guest")
      ]

      assert WaiverRoster.assign_guests(guests, arrivals) == %{
               0 => "1",
               1 => "2"
             }
    end

    test "arrivals already stored keep the guest they claimed" do
      guests = [guest("2", "Lars", "Berg")]

      stored =
        Map.put(arrival("Lars Berg", "adult_guest"), :booking_guest_id, "2")

      late = arrival("Lars Berg", "adult_guest")

      assert WaiverRoster.assign_guests(guests, [stored, late]) == %{0 => "2"}
    end

    test "children are never assigned an arrival" do
      guests = [guest("3", "Mia", "Berg", child: true)]

      assert WaiverRoster.assign_guests(guests, [
               arrival("Mia Berg", "adult_guest")
             ]) ==
               %{}
    end
  end

  describe "display / response preloads" do
    test "signature display SELECT omits stroke paths" do
      {sql, _params} =
        Ecto.Adapters.SQL.to_sql(
          :all,
          Repo,
          WaiverRoster.signature_display_query()
        )

      refute sql =~ "signature_strokes"
      refute sql =~ "receipt_email"
      refute sql =~ "record_hash"
      assert sql =~ "client_signature_id"
      assert sql =~ "full_name"
      assert sql =~ "minors"
    end

    test "waiver display SELECT omits the waiver body" do
      {sql, _params} =
        Ecto.Adapters.SQL.to_sql(
          :all,
          Repo,
          WaiverRoster.waiver_display_query()
        )

      refute sql =~ "body"
      assert sql =~ "version"
      assert sql =~ "sha256"
    end
  end
end
