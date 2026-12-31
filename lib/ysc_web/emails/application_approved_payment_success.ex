defmodule YscWeb.Emails.ApplicationApprovedPaymentSuccess do
  @moduledoc """
  Email template for membership payment confirmation after application approval.

  Sent when membership activates with a successful charge — either immediately
  on admin approval (saved payment method) or later when the member completes
  payment from account setup / settings after approve-without-PM.

  For bank/ACH payments, membership is active immediately while the debit is
  still processing; a separate payment receipt is sent when it settles.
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
    mjml_template: "templates/application_approved_payment_success.mjml.eex",
    layout: YscWeb.Emails.BaseLayout

  import YscWeb.Emails.Helpers, only: []

  alias Ysc.Bookings.MembershipFreeNight

  def get_template_name() do
    "application_approved_payment_success"
  end

  def get_subject() do
    "Velkommen! (Welcome!) Your YSC Membership is Active! 🎉"
  end

  def dashboard_url(), do: YscWeb.Emails.Helpers.home_url()

  def upcoming_events_url(), do: YscWeb.Emails.Helpers.upcoming_events_url()

  @doc """
  Schedules the payment-success email. Idempotent per user via
  `approved_payment_success_<user_id>`.

  Looks up the user's default payment method to tailor bank/ACH copy.
  """
  def schedule(%Ysc.Accounts.User{} = user) do
    bank_payment? = bank_payment_method?(user)
    free_night? = MembershipFreeNight.signup_eligible?(user)

    free_night_text =
      if free_night?,
        do:
          YscWeb.Emails.FreeNightCopy.free_night_plain_text(
            bank_payment: bank_payment?
          ),
        else: ""

    text_body =
      if bank_payment? do
        """
        ==============================

        Hi #{user.email},

        Your application has been approved and your membership is now active! 🎉

        Your bank payment is processing and can take a few business days to settle.
        We'll email you a payment receipt once it clears.

        #{free_night_text}

        Your membership renews automatically each year unless you turn off automatic renewal from your Membership page.

        Visit: #{YscWeb.Endpoint.url()}

        If you have any questions, please don't hesitate to contact us at memberships@ysc.org.

        Velkommen! (Welcome!)

        Young Scandinavians Club

        ==============================
        """
      else
        """
        ==============================

        Hi #{user.email},

        Your application has been approved and your membership is now active! 🎉

        Your membership is now active. Welcome to the Young Scandinavians Club!

        #{free_night_text}

        Your membership renews automatically each year unless you turn off automatic renewal from your Membership page.

        Visit: #{YscWeb.Endpoint.url()}

        If you have any questions, please don't hesitate to contact us at memberships@ysc.org.

        Velkommen! (Welcome!)

        Young Scandinavians Club

        ==============================
        """
      end

    YscWeb.Emails.Notifier.schedule_email(
      user.email,
      "approved_payment_success_#{user.id}",
      get_subject(),
      get_template_name(),
      %{
        first_name: user.first_name,
        bank_payment: bank_payment?,
        free_night: free_night?
      },
      text_body,
      user.id
    )
  end

  @doc """
  Schedules only when activation newly succeeded (`:activated`).
  Skips `:already_active` and other statuses to avoid duplicate sends.

  Pass `returning_member: true` for a lapsed member rejoining: their
  application was approved long ago, so "your application has been approved"
  would be wrong. They still get the membership payment receipt.
  """
  def maybe_schedule(user, status, opts \\ [])

  def maybe_schedule(%Ysc.Accounts.User{} = user, :activated, opts) do
    if Keyword.get(opts, :returning_member, false) do
      :ok
    else
      schedule(user)
    end
  end

  def maybe_schedule(_user, _status, _opts), do: :ok

  defp bank_payment_method?(user) do
    case Ysc.Payments.get_default_payment_method(user) do
      %{type: :bank_account} -> true
      _ -> false
    end
  end
end
