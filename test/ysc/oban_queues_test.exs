defmodule Ysc.ObanQueuesTest do
  use ExUnit.Case, async: true

  # A job inserted into a queue Oban doesn't run stays `available` forever,
  # without any error. Tests run Oban inline, so only this check catches it.
  test "every worker's queue is configured" do
    {:ok, modules} = :application.get_key(:ysc, :modules)

    configured =
      :ysc
      |> Application.fetch_env!(Oban)
      |> Keyword.fetch!(:queues)
      |> Keyword.keys()
      |> MapSet.new()

    unconfigured =
      for module <- modules,
          oban_worker?(module),
          queue = Keyword.get(module.__opts__(), :queue, :default),
          not MapSet.member?(configured, queue),
          do: {module, queue}

    assert unconfigured == []
  end

  defp oban_worker?(module) do
    Code.ensure_loaded?(module) and
      Oban.Worker in Enum.flat_map(
        Keyword.get_values(module.module_info(:attributes), :behaviour),
        & &1
      )
  end
end
