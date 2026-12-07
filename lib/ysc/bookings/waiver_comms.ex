defmodule Ysc.Bookings.WaiverComms do
  @moduledoc """
  Master switch for property-kiosk waiver communications: the emailed sign-in
  receipt (`YscWeb.Workers.CheckInReceiptWorker`) and the pre-arrival waiver
  invitations sent by email and SMS (`YscWeb.Workers.WaiverInvitationWorker`).

  Off by default. `config/runtime.exs` turns it on from
  `CHECK_IN_WAIVER_COMMS_ENABLED` (on in dev when unset, off in prod). Check-ins
  and signatures are recorded either way; only the outgoing messages (and the
  member-facing invite panel that sends them) are held back.
  """

  @doc "Whether waiver emails and SMS may be sent."
  def enabled? do
    Application.get_env(:ysc, :check_in_waiver_comms_enabled, false) == true
  end
end
