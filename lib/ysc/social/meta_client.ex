defmodule Ysc.Social.MetaClient do
  @moduledoc """
  Client for the parts of Meta's Graph API that publish to the club's own
  Facebook page and the Instagram account linked to it.

  ## Configuration

  Set at runtime in `config/runtime.exs` from the environment:

    * `META_ACCESS_TOKEN` - a system user token (see `docs/SOCIAL_SHARING.md`)
    * `META_PAGE_ID` - the Facebook page's id

  Requests are never retried here: a repeated publish request can post twice.
  `YscWeb.Workers.SocialShareWorker` decides what is safe to repeat.
  """

  alias Ysc.Social.Error

  # Meta supports each version for about two years after its release.
  @api_base_url "https://graph.facebook.com/v26.0"

  # https://developers.facebook.com/docs/graph-api/guides/error-handling
  @auth_codes [10, 102, 190]
  @rate_limit_codes [4, 9, 17, 32, 613]
  # Temporary problems at Meta. Instagram sends its own (negative) codes with
  # HTTP status 400:
  # https://developers.facebook.com/docs/instagram-platform/instagram-graph-api/reference/error-codes
  @server_error_codes [-2, -1, 1, 2]

  @type account :: %{
          page_id: String.t(),
          page_token: String.t(),
          instagram_id: String.t() | nil
        }

  @doc "True when both the access token and the page id are set."
  def configured?, do: present?(config(:access_token)) and present?(page_id())

  @doc """
  Looks up the page's own token and its linked Instagram account. Publishing
  needs the page's token; the one we store only grants access to it.
  """
  @spec fetch_account() :: {:ok, account()} | {:error, Error.t()}
  def fetch_account do
    if configured?() do
      params = [fields: "access_token,instagram_business_account"]

      case request(:get, "/#{page_id()}", config(:access_token), params: params) do
        {:ok, %{"access_token" => page_token} = body} ->
          {:ok,
           %{
             page_id: page_id(),
             page_token: page_token,
             instagram_id: get_in(body, ["instagram_business_account", "id"])
           }}

        {:ok, _body} ->
          {:error,
           %Error{
             type: :auth,
             message: "The access token has no permission to post to the page."
           }}

        {:error, _} = error ->
          error
      end
    else
      {:error,
       %Error{
         type: :not_configured,
         message: "Facebook and Instagram are not connected."
       }}
    end
  end

  @doc "Publishes a link post on the page. Returns the post's id."
  def publish_page_link(account, message, link) do
    request(:post, "/#{account.page_id}/feed", account.page_token,
      form: [message: message, link: link]
    )
    |> id()
  end

  @doc """
  Creates the unpublished draft ("container") of an Instagram image post.
  Instagram downloads the image from `image_url`, which must be a public JPEG.
  """
  def create_instagram_container(account, image_url, caption, alt_text) do
    form =
      [image_url: image_url, caption: caption] ++
        if(present?(alt_text), do: [alt_text: alt_text], else: [])

    request(:post, "/#{account.instagram_id}/media", account.page_token,
      form: form
    )
    |> id()
  end

  @doc "Returns `{:ok, status_code}`, e.g. `\"FINISHED\"` or `\"IN_PROGRESS\"`."
  def instagram_container_status(account, container_id) do
    case request(:get, "/#{container_id}", account.page_token,
           params: [fields: "status_code"]
         ) do
      {:ok, %{"status_code" => status}} -> {:ok, status}
      {:ok, _} -> {:error, unexpected()}
      {:error, _} = error -> error
    end
  end

  @doc "Makes a finished container public. Returns the post's id."
  def publish_instagram_container(account, container_id) do
    request(
      :post,
      "/#{account.instagram_id}/media_publish",
      account.page_token,
      form: [creation_id: container_id]
    )
    |> id()
  end

  @doc "Address of a published Instagram post."
  def instagram_permalink(account, media_id) do
    case request(:get, "/#{media_id}", account.page_token,
           params: [fields: "permalink"]
         ) do
      {:ok, %{"permalink" => permalink}} -> {:ok, permalink}
      {:ok, _} -> {:error, unexpected()}
      {:error, _} = error -> error
    end
  end

  defp request(method, path, token, opts) do
    [
      method: method,
      url: @api_base_url <> path,
      auth: {:bearer, token},
      # Without this Meta labels its JSON as JavaScript, which Req won't decode.
      headers: [accept: "application/json"],
      retry: false,
      receive_timeout: 60_000
    ]
    |> Keyword.merge(opts)
    |> Keyword.merge(Application.get_env(:ysc, :meta_req_options, []))
    |> Req.request()
    |> handle_response()
  end

  defp handle_response({:ok, %Req.Response{status: status, body: body}})
       when status in 200..299 and is_map(body),
       do: {:ok, body}

  defp handle_response({:ok, %Req.Response{status: status, body: body}}) do
    error =
      if is_map(body) and is_map(body["error"]), do: body["error"], else: %{}

    code = error["code"]

    {:error,
     %Error{
       type: error_type(status, code),
       status: status,
       code: code,
       message:
         error["error_user_msg"] || error["message"] ||
           "Meta answered with HTTP status #{status}."
     }}
  end

  defp handle_response({:error, exception}) do
    {:error, %Error{type: :network, message: Exception.message(exception)}}
  end

  defp error_type(_status, code) when code in @auth_codes, do: :auth
  defp error_type(_status, code) when code in 200..299, do: :auth

  defp error_type(_status, code) when code in @rate_limit_codes,
    do: :rate_limited

  defp error_type(_status, code) when code in @server_error_codes, do: :server
  defp error_type(429, _code), do: :rate_limited
  # A 2xx here means the body could not be read, so the request may have worked.
  defp error_type(status, _code) when status in 200..299, do: :server
  defp error_type(status, _code) when status >= 500, do: :server
  defp error_type(status, _code) when status in [401, 403], do: :auth
  defp error_type(_status, _code), do: :invalid

  defp id({:ok, %{"id" => id}}) when is_binary(id), do: {:ok, id}
  defp id({:ok, _}), do: {:error, unexpected()}
  defp id({:error, _} = error), do: error

  # The request was accepted, so treat it like a lost answer.
  defp unexpected,
    do: %Error{
      type: :server,
      message: "Meta sent an answer we don't recognize."
    }

  defp page_id, do: config(:page_id)
  defp config(key), do: Application.get_env(:ysc, :meta, [])[key]

  defp present?(value), do: is_binary(value) and String.trim(value) != ""
end
