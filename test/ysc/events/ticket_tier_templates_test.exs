defmodule Ysc.Events.TicketTierTemplatesTest do
  use Ysc.DataCase, async: true

  import Ysc.EventsFixtures

  alias Ysc.Events
  alias Ysc.Events.TicketTierTemplates
  alias Ysc.MoneyHelper

  @pacific "America/Los_Angeles"

  describe "templates" do
    test "lists the four setups admins reuse" do
      keys = Enum.map(TicketTierTemplates.list(), & &1.key)

      assert keys == [
               "member_and_guest",
               "member_and_guest_registration",
               "member_and_guest_meal",
               "early_bird_member_and_guest"
             ]

      assert TicketTierTemplates.tier_names("early_bird_member_and_guest") == [
               "Early Bird Member",
               "Early Bird Guest",
               "Member",
               "Guest of Member"
             ]
    end
  end

  describe "create_ticket_tiers_from_template/3" do
    test "creates a member tier and a guest tier" do
      event = future_event()

      assert {:ok, tiers} =
               Events.create_ticket_tiers_from_template(
                 event.id,
                 "member_and_guest",
                 paid_attrs(%{"max_per_buyer" => 1})
               )

      assert Enum.map(tiers, & &1.name) == ["Member", "Guest of Member"]

      member = Enum.find(tiers, &(&1.name == "Member"))
      guest = Enum.find(tiers, &(&1.name == "Guest of Member"))

      assert member.sale_audience == :members_only
      assert member.member_only
      refute member.requires_registration
      assert member.max_per_buyer == nil
      assert member.attendee_questions == []
      assert Money.equal?(member.price, money("30.00"))

      assert guest.sale_audience == :member_guests
      refute guest.member_only
      refute guest.requires_registration
      assert guest.max_per_buyer == 1
      assert Money.equal?(guest.price, money("45.00"))

      assert Events.list_ticket_tiers_for_event(event.id) |> Enum.map(& &1.name) ==
               ["Member", "Guest of Member"]
    end

    test "collects a name and email on both tiers" do
      event = future_event()

      assert {:ok, tiers} =
               Events.create_ticket_tiers_from_template(
                 event.id,
                 "member_and_guest_registration",
                 paid_attrs(%{"requires_registration" => true})
               )

      assert Enum.all?(tiers, & &1.requires_registration)
      assert Enum.all?(tiers, &(&1.attendee_questions == []))
    end

    test "adds a meal choice, and dietary notes when asked" do
      event = future_event()

      assert {:ok, tiers} =
               Events.create_ticket_tiers_from_template(
                 event.id,
                 "member_and_guest_meal",
                 paid_attrs(%{
                   "requires_registration" => true,
                   "include_meal" => true,
                   "include_dietary" => true,
                   "meal_options_text" => "Beef\nVegan"
                 })
               )

      [member, guest] = tiers

      assert member.requires_registration
      assert question_labels(member) == ["Meal choice", "Dietary restrictions"]
      assert hd(member.attendee_questions).options == ["Beef", "Vegan"]
      assert hd(member.attendee_questions).required
      assert hd(member.attendee_questions).type == :select

      assert question_labels(guest) == ["Meal choice", "Dietary restrictions"]
      assert hd(member.attendee_questions).id != hd(guest.attendee_questions).id
    end

    test "forces name and email when a meal choice is included" do
      event = future_event()

      assert {:ok, tiers} =
               Events.create_ticket_tiers_from_template(
                 event.id,
                 "member_and_guest",
                 paid_attrs(%{
                   "requires_registration" => false,
                   "include_meal" => true
                 })
               )

      assert Enum.all?(tiers, & &1.requires_registration)
      assert Enum.all?(tiers, &(question_labels(&1) == ["Meal choice"]))

      assert hd(hd(tiers).attendee_questions).options == [
               "Meat",
               "Fish",
               "Vegetarian"
             ]
    end

    test "creates early bird tiers that end the day before regular tiers start" do
      end_on = Date.add(TicketTierTemplates.pacific_today(), 4)
      event = event_on(Date.add(end_on, 10))

      assert {:ok, tiers} =
               Events.create_ticket_tiers_from_template(
                 event.id,
                 "early_bird_member_and_guest",
                 paid_attrs(%{
                   "early_bird_member_price" => "20.00",
                   "early_bird_guest_price" => "25.00",
                   "early_bird_end_date" => end_on,
                   "standard_after_early_bird" => true,
                   "max_per_buyer" => 2
                 })
               )

      assert Enum.map(tiers, & &1.name) == [
               "Early Bird Member",
               "Early Bird Guest",
               "Member",
               "Guest of Member"
             ]

      early_member = Enum.find(tiers, &(&1.name == "Early Bird Member"))
      early_guest = Enum.find(tiers, &(&1.name == "Early Bird Guest"))
      member = Enum.find(tiers, &(&1.name == "Member"))
      guest = Enum.find(tiers, &(&1.name == "Guest of Member"))

      assert DateTime.compare(early_member.end_date, pacific_end(end_on)) == :eq
      assert early_member.start_date == nil
      assert Money.equal?(early_member.price, money("20.00"))
      assert early_member.sale_audience == :members_only
      assert early_member.max_per_buyer == nil

      assert DateTime.compare(early_guest.end_date, pacific_end(end_on)) == :eq
      assert early_guest.max_per_buyer == 2
      assert early_guest.sale_audience == :member_guests

      next_day = Date.add(end_on, 1)
      assert DateTime.compare(member.start_date, pacific_start(next_day)) == :eq
      assert member.end_date == nil
      assert Money.equal?(member.price, money("30.00"))
      assert DateTime.compare(guest.start_date, pacific_start(next_day)) == :eq
      assert guest.max_per_buyer == 2
    end

    test "leaves regular tiers open during early bird when asked" do
      end_on = Date.add(TicketTierTemplates.pacific_today(), 4)
      event = event_on(Date.add(end_on, 10))

      assert {:ok, tiers} =
               Events.create_ticket_tiers_from_template(
                 event.id,
                 "early_bird_member_and_guest",
                 paid_attrs(%{
                   "early_bird_member_price" => "20.00",
                   "early_bird_guest_price" => "25.00",
                   "early_bird_end_date" => end_on,
                   "standard_after_early_bird" => false
                 })
               )

      member = Enum.find(tiers, &(&1.name == "Member"))
      early = Enum.find(tiers, &(&1.name == "Early Bird Member"))

      assert member.start_date == nil
      assert member.end_date == nil
      assert DateTime.compare(early.end_date, pacific_end(end_on)) == :eq
    end

    test "creates free tiers when pricing is free" do
      event = future_event()

      assert {:ok, tiers} =
               Events.create_ticket_tiers_from_template(
                 event.id,
                 "member_and_guest",
                 %{"pricing" => "free"}
               )

      assert Enum.all?(tiers, &(&1.type == :free))
      assert Enum.all?(tiers, &Money.equal?(&1.price, Money.new(0, :USD)))
    end

    test "clears tickets coming soon once the tiers exist" do
      event = future_event()
      assert {:ok, event} = Events.set_tickets_tbd(event, true)
      assert event.tickets_tbd

      assert {:ok, _tiers} =
               Events.create_ticket_tiers_from_template(
                 event.id,
                 "member_and_guest",
                 paid_attrs()
               )

      refute Events.get_event(event.id).tickets_tbd
    end

    test "inserts nothing when the options are invalid" do
      event = future_event()

      assert {:error, changeset} =
               Events.create_ticket_tiers_from_template(
                 event.id,
                 "member_and_guest",
                 %{
                   "pricing" => "paid"
                 }
               )

      assert "is required" in errors_on(changeset).member_price
      assert "is required" in errors_on(changeset).guest_price
      assert Events.list_ticket_tiers_for_event(event.id) == []
    end

    test "rejects an unknown template" do
      event = future_event()

      assert {:error, changeset} =
               Events.create_ticket_tiers_from_template(
                 event.id,
                 "nope",
                 paid_attrs()
               )

      assert "is invalid" in errors_on(changeset).template_key
      assert Events.list_ticket_tiers_for_event(event.id) == []
    end

    test "rejects a meal choice with fewer than two options" do
      event = future_event()

      assert {:error, changeset} =
               Events.create_ticket_tiers_from_template(
                 event.id,
                 "member_and_guest_meal",
                 paid_attrs(%{
                   "include_meal" => true,
                   "meal_options_text" => "Meat"
                 })
               )

      assert "add at least two choices" in errors_on(changeset).meal_options_text
      assert Events.list_ticket_tiers_for_event(event.id) == []
    end

    test "rejects an early bird end date on or after the event" do
      event_day = Date.add(TicketTierTemplates.pacific_today(), 10)
      event = event_on(event_day)

      assert {:error, changeset} =
               Events.create_ticket_tiers_from_template(
                 event.id,
                 "early_bird_member_and_guest",
                 paid_attrs(%{
                   "early_bird_member_price" => "20.00",
                   "early_bird_guest_price" => "25.00",
                   "early_bird_end_date" => event_day
                 })
               )

      assert "must be before the event starts" in errors_on(changeset).early_bird_end_date
      assert Events.list_ticket_tiers_for_event(event.id) == []
    end

    test "rejects an early bird end date in the past" do
      event = future_event()
      yesterday = Date.add(TicketTierTemplates.pacific_today(), -1)

      assert {:error, changeset} =
               Events.create_ticket_tiers_from_template(
                 event.id,
                 "early_bird_member_and_guest",
                 paid_attrs(%{
                   "early_bird_member_price" => "20.00",
                   "early_bird_guest_price" => "25.00",
                   "early_bird_end_date" => yesterday
                 })
               )

      assert "must be today or later" in errors_on(changeset).early_bird_end_date
    end

    test "returns not found when the event does not exist" do
      assert {:error, :event_not_found} =
               Events.create_ticket_tiers_from_template(
                 Ecto.ULID.generate(),
                 "member_and_guest",
                 paid_attrs()
               )
    end
  end

  defp paid_attrs(extra \\ %{}) do
    Map.merge(
      %{
        "pricing" => "paid",
        "member_price" => "30.00",
        "guest_price" => "45.00"
      },
      extra
    )
  end

  defp future_event,
    do: event_on(Date.add(TicketTierTemplates.pacific_today(), 21))

  defp event_on(%Date{} = day) do
    start_date = DateTime.new!(day, ~T[00:00:00], "Etc/UTC")

    event_fixture(%{
      start_date: start_date,
      end_date: DateTime.add(start_date, 1, :day)
    })
  end

  defp money(amount), do: MoneyHelper.parse_money(amount)

  defp question_labels(tier), do: Enum.map(tier.attendee_questions, & &1.label)

  defp pacific_end(%Date{} = day) do
    day
    |> DateTime.new!(~T[23:59:59], @pacific)
    |> DateTime.shift_zone!("Etc/UTC")
    |> DateTime.truncate(:second)
  end

  defp pacific_start(%Date{} = day) do
    day
    |> DateTime.new!(~T[00:00:00], @pacific)
    |> DateTime.shift_zone!("Etc/UTC")
    |> DateTime.truncate(:second)
  end
end
