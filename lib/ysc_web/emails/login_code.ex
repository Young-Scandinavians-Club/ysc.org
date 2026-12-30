defmodule YscWeb.Emails.LoginCode do
  @moduledoc """
  Email with the one-time code for signing in without a password.
  """
  use MjmlEEx,
    mjml_template: "templates/login_code.mjml.eex",
    layout: YscWeb.Emails.BaseLayout

  def get_template_name() do
    "login_code"
  end
end
