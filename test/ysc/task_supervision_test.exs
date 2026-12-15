defmodule Ysc.TaskSupervisionTest do
  use ExUnit.Case, async: true

  # Fire-and-forget work must run under Ysc.TaskSupervisor so crashes are
  # isolated and in-flight tasks are drained on shutdown. A bare Task.start/1
  # is unsupervised and silently drops work on deploy.
  test "lib code never uses unsupervised Task.start" do
    offenders =
      "lib/**/*.ex"
      |> Path.wildcard()
      |> Enum.filter(fn path -> File.read!(path) =~ ~r/\bTask\.start\(/ end)

    assert offenders == [],
           "use Task.Supervisor.start_child(Ysc.TaskSupervisor, fun) instead of Task.start in: " <>
             Enum.join(offenders, ", ")
  end

  test "Ysc.TaskSupervisor is running" do
    assert is_pid(Process.whereis(Ysc.TaskSupervisor))
  end
end
