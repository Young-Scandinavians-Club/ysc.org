defmodule Ysc.Social.Error do
  @moduledoc """
  Error returned by `Ysc.Social.MetaClient`.

    * `:not_configured` - no access token or page id is set
    * `:auth` - the token expired, was revoked or lacks a permission
    * `:rate_limited` - too many requests; nothing was done
    * `:invalid` - Meta refused the request
    * `:server` / `:network` - no clear answer, so the request may have worked
  """
  defexception [:type, :status, :code, :message]

  @type type ::
          :not_configured
          | :auth
          | :rate_limited
          | :invalid
          | :server
          | :network

  @type t :: %__MODULE__{
          type: type(),
          status: non_neg_integer() | nil,
          code: integer() | nil,
          message: String.t()
        }

  @doc "True when the same request may succeed if it is tried again later."
  def transient?(%__MODULE__{type: type}),
    do: type in [:rate_limited, :server, :network]

  @doc """
  True when Meta may have carried out the request despite the error. Trying a
  publish request again after one of these could post twice.
  """
  def ambiguous?(%__MODULE__{type: type}), do: type in [:server, :network]
end
