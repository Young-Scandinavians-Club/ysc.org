defmodule YscWeb.Emails.MembershipPaymentConfirmation do
  @moduledoc """
  Email template for first-time membership payment receipt.

  Sent when the first membership payment succeeds (`invoice.payment_succeeded`),
  including after ACH Direct Debit settles (which can take several days).
  Membership access and the “you're active” email are handled at activation time;
  this message confirms the payment amount and date.
  """
  # Imported before `use`: the template compiled there calls these.
  import YscWeb.Emails.FreeNightCopy,
    only: [
      clear_lake_url: 0,
      clear_lake_photo_url: 0,
      invitation_headline: 0,
      invitation_pitch: 0,
      free_night_terms: 0
    ]

  use MjmlEEx,
    mjml_template: "templates/membership_payment_confirmation.mjml.eex",
    layout: YscWeb.Emails.BaseLayout

  import YscWeb.Emails.Helpers,
    only: [
      format_date: 1,
      format_membership_money: 1,
      membership_member_assigns: 2
    ]

  def get_template_name() do
    "membership_payment_confirmation"
  end

  def get_subject(email_data \\ %{})

  def get_subject(%{free_night: true}) do
    "Your YSC Membership Receipt, plus a free night at Clear Lake 🏕️"
  end

  def get_subject(_email_data), do: "Your YSC Membership Payment Receipt"

  def prepare_email_data(
        user,
        membership_type,
        amount,
        payment_date,
        opts \\ []
      ) do
    paid_elsewhere = Keyword.get(opts, :paid_elsewhere, false)

    user
    |> membership_member_assigns(membership_type)
    |> Map.merge(%{
      amount: format_membership_money(amount),
      payment_date: format_date(payment_date),
      paid_elsewhere: paid_elsewhere,
      free_night: Keyword.get(opts, :free_night, false)
    })
  end
end
