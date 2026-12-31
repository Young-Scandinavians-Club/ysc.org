defmodule YscWeb.Plugs.TrailingSlashRedirect do
  @moduledoc """
  Redirects request paths that end with a trailing slash to the equivalent
  path without the slash.

  Search engines can treat `/example/123` and `/example/123/` as distinct URLs.
  This plug issues a permanent redirect so only the non-slash form is canonical.

  * `GET` and `HEAD` requests receive `301 Moved Permanently` (SEO-friendly).
  * Other methods receive `308 Permanent Redirect` so the method and body are
    preserved.
  * The root path `/` is left unchanged.
  * Query strings are preserved on the redirect Location.

  The Location header is set directly (not via `Phoenix.Controller.redirect/2`),
  so the stripped path must still pass `YscWeb.UserAuth.valid_internal_redirect?/1`.
  Without that gate, `GET //evil.com/` becomes `Location: //evil.com`, which
  browsers treat as a protocol-relative open redirect (Finding 113). Finding 77
  closed the same class for `redirect/2` and `return_to`; this plug was not
  covered.
  """
  @behaviour Plug

  import Plug.Conn

  alias YscWeb.UserAuth

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    path = conn.request_path

    if trailing_slash?(path) do
      maybe_redirect_without_slash(conn, path)
    else
      conn
    end
  end

  defp maybe_redirect_without_slash(conn, path) do
    stripped = strip_trailing_slash(path)

    if UserAuth.valid_internal_redirect?(stripped) and
         safe_query_string?(conn.query_string) do
      location = with_query_string(stripped, conn.query_string)
      status = redirect_status(conn.method)

      conn
      |> put_resp_header("location", location)
      |> send_resp(status, "")
      |> halt()
    else
      conn
    end
  end

  defp trailing_slash?(path), do: path != "/" and String.ends_with?(path, "/")

  defp strip_trailing_slash(path) do
    case String.trim_trailing(path, "/") do
      "" -> "/"
      stripped -> stripped
    end
  end

  defp with_query_string(path, ""), do: path
  defp with_query_string(path, query_string), do: path <> "?" <> query_string

  # Bandit/Cowboy reject raw CR/LF on the request line; keep this closed if a
  # test adapter or future parser ever surfaces them in query_string.
  defp safe_query_string?(query_string) do
    not String.contains?(query_string, ["\r", "\n", "\0"])
  end

  defp redirect_status(method) when method in ["GET", "HEAD"], do: 301
  defp redirect_status(_method), do: 308
end
