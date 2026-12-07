defmodule YscWeb.Sms.WaiverInvitation do
  @moduledoc """
  SMS asking one person to sign the property waiver on their phone before
  arrival. Contains that person's own single-use link.

  Sent directly by `YscWeb.Workers.WaiverInvitationWorker` (not through the
  generic SMS notifier, which persists rendered messages and would store the
  link). It is a one-off transactional message the member asked for; the
  recipient is not otherwise a YSC contact.
  """

  alias YscWeb.Sms.Template

  def get_template_name, do: "waiver_invitation"

  @doc "Variables: `:first_name`, `:property_name`, `:sign_url`, `:inviter_name`."
  def render(variables) do
    who =
      case Map.get(variables, :inviter_name) do
        nil -> "Your YSC host"
        name -> name
      end

    Template.format(
      "Hej #{Template.first_name(variables, "there")}! #{who} added you to a stay at #{Map.get(variables, :property_name, "the cabin")}. Please read and sign the waiver for yourself before you arrive: #{variables.sign_url} (one-time link, just for you). Reply STOP to opt out."
    )
  end
end
