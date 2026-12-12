defmodule YscWeb.Emails.FreeNightCopy do
  @moduledoc """
  Shared wording for the free Clear Lake night in membership emails, so the
  terms read the same everywhere. See `Ysc.Bookings.MembershipFreeNight`.
  """

  def clear_lake_url,
    do: YscWeb.Emails.Helpers.absolute_url("/bookings/clear-lake")

  def free_night_rules_url,
    do:
      YscWeb.Emails.Helpers.absolute_url(
        "/terms-of-service#free-clear-lake-night"
      )

  # Already shown publicly on the home page.
  def clear_lake_photo_url,
    do: YscWeb.Emails.Helpers.absolute_url("/images/clear_lake_midsummer.jpg")

  def invitation_headline, do: "Your first night at Clear Lake is on us"

  def invitation_pitch do
    "Our members run their own cabin right on the water, with a 100-foot private dock. " <>
      "Swim and sunbathe in summer, settle in by the fireplace in winter, " <>
      "and get to know the people you share the club with."
  end

  def free_night_terms do
    "One free night per membership, for one guest (the primary account holder's booking) " <>
      "on a shared Clear Lake stay, not a full-cabin buyout. Book within 12 months. " <>
      "You get another every time your membership renews automatically. " <>
      "If your membership lapses, rejoining later does not include a free night."
  end

  @doc """
  The invitation for a plain-text email. Pass `bank_payment: true` while dues
  are still clearing, as the night is only added once they do.
  """
  def free_night_plain_text(opts \\ []) do
    how_to_use =
      if opts[:bank_payment],
        do:
          "Your night is added to your account as soon as your bank payment clears: ",
        else: "Book here and it comes off your total at checkout: "

    """
    #{String.upcase(invitation_headline())}
    #{invitation_pitch()}
    #{how_to_use}#{clear_lake_url()}
    #{free_night_terms()}
    Full rules: #{free_night_rules_url()}
    """
  end
end
