defmodule Ysc.LoginCodeRateLimit do
  @moduledoc """
  Caps how many sign-in code emails one account can be sent per hour.

  Together with the wrong-guess limit on each code
  (`Ysc.Accounts.LoginCodes.max_failed_attempts/0`) this bounds how many guesses
  anyone gets at an account, however many browsers or IPs they use. It also stops
  the login page from being used to flood a member's inbox.
  """
  use Hammer, backend: :ets

  alias Ysc.RateLimit

  @default_limit 10
  @scale_ms :timer.hours(1)

  defp limit do
    Application.get_env(:ysc, __MODULE__, [])[:codes_per_hour] || @default_limit
  end

  @doc "Counts one code email for `user_id`. Returns `:ok` or `:rate_limited`."
  def check(user_id) when is_binary(user_id) do
    RateLimit.check_ok(
      &hit/3,
      "login_code:user:#{user_id}",
      @scale_ms,
      limit()
    )
  end
end
