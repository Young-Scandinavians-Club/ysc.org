defmodule Ysc.MemberPerks do
  @moduledoc """
  What is currently waiting for a member: free nights and discounts
  (`BookingEntitlement`) and tickets held for them (`TicketReservation`).

  Backs the perks indicator in the navbar.
  """

  alias Ysc.Accounts.User
  alias Ysc.Bookings.{BookingEntitlement, Entitlements}
  alias Ysc.Events
  alias Ysc.Events.TicketReservation

  @type t :: %{
          entitlements: [BookingEntitlement.t()],
          ticket_holds: [TicketReservation.t()]
        }

  @spec for_user(User.t() | nil) :: t()
  def for_user(nil), do: %{entitlements: [], ticket_holds: []}

  def for_user(%User{id: user_id}) do
    %{
      entitlements: Entitlements.list_usable_for_user(user_id),
      ticket_holds:
        user_id
        |> Events.list_active_ticket_holds_for_user()
        |> Enum.filter(&upcoming_event?/1)
    }
  end

  @doc "Number of things waiting for the member."
  def count(%{entitlements: entitlements, ticket_holds: holds}),
    do: length(entitlements) + length(holds)

  # A hold with no expiry outlives its event; don't keep advertising it.
  defp upcoming_event?(%{ticket_tier: %{event: %{} = event}}) do
    last_day = event.end_date || event.start_date

    # Members can't open an unpublished event, so don't link to one.
    event.state == :published and
      (is_nil(last_day) or
         Date.compare(DateTime.to_date(last_day), Ysc.ReportingPeriods.today()) !=
           :lt)
  end

  defp upcoming_event?(_hold), do: false
end
