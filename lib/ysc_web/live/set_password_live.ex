defmodule YscWeb.SetPasswordLive do
  @moduledoc """
  Asks a member who has no password to add one, right after their first sign-in
  with an emailed code. They can skip it.

  Setting a password elsewhere needs step-up re-authentication, which a member
  with no password or passkey may have no way to pass. Here a recent emailed-code
  sign-in is enough, but only while the account has no password (see
  `YscWeb.UserAuth.recent_email_code_sign_in?/1`).
  """
  use YscWeb, :live_view

  alias Ysc.Accounts
  alias Ysc.Accounts.UserNotifier
  alias YscWeb.UserAuth

  @impl true
  def render(assigns) do
    ~H"""
    <.auth_panel logo_id="set-password-home-logo">
      <.header class="text-center">
        Add a password?
        <:subtitle>
          Your account doesn't have a password yet. With one, you can sign in without waiting for an email.
        </:subtitle>
      </.header>

      <.simple_form
        for={@form}
        id="set_password_form"
        phx-change="validate"
        phx-submit="save"
        class="pt-8"
      >
        <%!-- Lets password managers save the new password under this email. --%>
        <input
          type="text"
          id="set-password-username"
          name="username"
          value={@current_user.email}
          autocomplete="username"
          class="hidden"
          readonly
        />
        <.input
          field={@form[:password]}
          type="password-toggle"
          label="New password"
          phx-debounce="blur"
          required
        />
        <.input
          field={@form[:password_confirmation]}
          type="password-toggle"
          label="Confirm new password"
          phx-debounce="blur"
          required
        />
        <:actions>
          <.button
            id="set-password-button"
            phx-disable-with="Saving..."
            class="w-full max-sm:min-h-12!"
          >
            Add password
          </.button>
        </:actions>
      </.simple_form>

      <div class="mt-4 text-center">
        <.link
          id="set-password-skip-link"
          href={@return_to}
          class="rounded-sm text-sm font-semibold leading-6 text-blue-600 hover:underline"
        >
          Not now
        </.link>
      </div>
    </.auth_panel>
    """
  end

  @impl true
  def mount(_params, session, socket) do
    socket = assign(socket, :return_to, return_to(session))

    if allowed?(socket) do
      {:ok,
       socket
       |> assign(:page_title, "Add a password")
       |> assign(
         :form,
         to_form(Accounts.change_user_password(socket.assigns.current_user))
       )}
    else
      {:ok, redirect(socket, to: socket.assigns.return_to)}
    end
  end

  @impl true
  def handle_event("validate", %{"user" => params}, socket) do
    form =
      socket.assigns.current_user
      |> Accounts.change_user_password(params)
      |> Map.put(:action, :validate)
      |> to_form()

    {:noreply, assign(socket, :form, form)}
  end

  def handle_event("save", %{"user" => params}, socket) do
    # Re-checked here: the page may have been open past the five-minute window.
    if UserAuth.recent_email_code_sign_in?(socket) do
      save_password(socket, params)
    else
      not_added(
        socket,
        "That took too long, so we couldn't add your password. You can add one under Security in your settings."
      )
    end
  end

  defp not_added(socket, message) do
    {:noreply,
     socket
     |> YscWeb.Flash.put_toast(:error, message, title: "Password not added")
     |> redirect(to: socket.assigns.return_to)}
  end

  defp save_password(socket, params) do
    case Accounts.set_user_initial_password(
           socket.assigns.current_user,
           params,
           keep_session_token: current_session_token(socket),
           only_if_unset: true
         ) do
      {:ok, user} ->
        UserNotifier.deliver_password_changed_notification(user)

        {:noreply,
         socket
         |> YscWeb.Flash.put_toast(
           :info,
           "You can use it the next time you sign in.",
           title: "Password added"
         )
         |> redirect(to: socket.assigns.return_to)}

      {:error, :password_already_set} ->
        not_added(
          socket,
          "Your account already has a password. You can change it under Security in your settings."
        )

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  defp allowed?(socket) do
    UserAuth.recent_email_code_sign_in?(socket) and
      not Accounts.user_has_password_in_db?(socket.assigns.current_user)
  end

  defp return_to(%{"set_password_return_to" => path}) when is_binary(path) do
    if UserAuth.valid_internal_redirect?(path), do: path, else: ~p"/"
  end

  defp return_to(_session), do: ~p"/"

  # Setting a password signs out every other session; this keeps the current one.
  defp current_session_token(socket) do
    with id when is_binary(id) <- socket.assigns[:current_session_id],
         {:ok, token} <- Base.decode64(id) do
      token
    else
      _ -> nil
    end
  end
end
