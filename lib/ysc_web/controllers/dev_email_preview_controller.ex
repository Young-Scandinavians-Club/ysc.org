defmodule YscWeb.DevEmailPreviewController do
  @moduledoc false
  # Dev-only email HTML preview (`dev_routes: true`). Serves trusted MJML-rendered
  # sample emails; not reachable in production.
  use YscWeb, :controller

  alias YscWeb.Dev.NotificationSamples
  alias YscWeb.Emails.Notifier

  # sobelow_skip ["XSS.HTML"]
  def show(conn, %{"name" => name} = params) do
    name = normalize_name(name)

    case NotificationSamples.render_email(name) do
      {:ok, html} ->
        if params["mailbox"] == "1" do
          maybe_send_to_mailbox(name)
        end

        # Intentional: full email HTML document for iframe preview (dev-only route).
        html(conn, html)

      {:error, :unknown} ->
        # Do not echo the requested name into the body (Sobelow XSS.SendResp).
        send_resp(conn, 404, "Unknown email template")
    end
  end

  # Back-compat for the previous one-off path.
  def membership_ended(conn, params) do
    show(conn, Map.put(params, "name", "membership_ended"))
  end

  defp normalize_name(name) when is_binary(name) do
    name
    |> String.trim()
    |> String.replace("-", "_")
  end

  defp maybe_send_to_mailbox(name) do
    with {:ok, assigns} <- NotificationSamples.email_assigns(name),
         {:ok, module} <- NotificationSamples.email_module(name),
         {:ok, subject} <- NotificationSamples.email_subject(name) do
      _ =
        Notifier.send_email_idempotent(
          "admin@ysc.org",
          "#{name}_dev_preview_#{System.system_time(:millisecond)}",
          subject,
          module,
          prepare_mailbox_assigns(name, assigns),
          "",
          nil
        )

      :ok
    else
      _ -> :ok
    end
  end

  # Newsletter intro is stored as HTML in the sample config; mark it safe for MJML.
  # 0.16 XSS.Raw also flags this Phoenix.HTML.raw/1 (same skip as NotificationSamples).
  # sobelow_skip ["XSS.Raw"]
  defp prepare_mailbox_assigns("newsletter_edition", assigns) do
    Enum.reduce([:intro_text, :notices_text], assigns, fn key, acc ->
      case Map.get(acc, key) do
        html when is_binary(html) -> Map.put(acc, key, Phoenix.HTML.raw(html))
        _ -> acc
      end
    end)
  end

  defp prepare_mailbox_assigns(_name, assigns), do: assigns
end
