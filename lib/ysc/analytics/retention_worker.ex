defmodule Ysc.Analytics.RetentionWorker do
  @moduledoc """
  Nightly: turns analytics days past their retention into counts and deletes
  old visitor-hash salts. See `Ysc.Analytics.purge/1`.
  """
  use Oban.Worker, queue: :maintenance, max_attempts: 3

  @impl Oban.Worker
  def perform(_job), do: Ysc.Analytics.purge()
end
