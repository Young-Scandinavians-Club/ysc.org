defmodule Ysc.Test.GlobalLock do
  @moduledoc """
  Holds a `:global` lock across a test's `setup`/`on_exit` gap.

  `:global.set_lock/3` ties lock ownership to the calling process: if that
  process exits, `:global` auto-releases the lock. ExUnit's `on_exit`
  callbacks run in a *different* process than the test itself, so a lock
  acquired directly by the test process (e.g. from `setup`) would already be
  released — silently, with no warning — by the time `on_exit` runs, leaving
  a window where another test can sneak in.

  `acquire!/1` spawns a dedicated process to hold the lock instead, so it
  survives the test process exiting. `release!/2` tells that process to run
  the restore and let go, then waits for it to confirm.

  Callers pass a `{resource_id, _}` tuple (the same shape `:global.trans/4`
  takes). The lock requester **must** be the holder pid: a shared atom such
  as `:lock` is treated by `:global` as the same requester, so a second
  `acquire!` would return immediately instead of waiting. That used to let
  one test restore `Ysc.AuthRateLimit` defaults while another was still
  posting log-in requests, so the identifier cap never tripped (HTTP 302
  instead of 429).
  """

  @doc "Spawns a process that acquires `lock_id` and blocks until told to release it."
  def acquire!(lock_id) do
    parent = self()

    owner =
      spawn(fn ->
        id = lock_id(lock_id, self())
        true = :global.set_lock(id, [Node.self()], :infinity)
        send(parent, {:ysc_test_global_lock, self(), :locked})

        receive do
          {:release, restore_fun, from} ->
            restore_fun.()
            :global.del_lock(id, [Node.self()])
            send(from, {:ysc_test_global_lock, self(), :released})
        end
      end)

    receive do
      {:ysc_test_global_lock, ^owner, :locked} -> owner
    end
  end

  @doc "Tells `owner` (from `acquire!/1`) to run `restore_fun`, release the lock, and exit."
  def release!(owner, restore_fun) do
    send(owner, {:release, restore_fun, self()})

    receive do
      {:ysc_test_global_lock, ^owner, :released} -> :ok
    end
  end

  # Callers pass `{resource, :lock}` so they can also use `:global.trans/4`
  # with the same tuple. ResourceId is the first element; LockRequesterId
  # must be this holder pid or two holders share a requester and do not wait.
  defp lock_id({resource_id, _shared_requester}, owner),
    do: {resource_id, owner}

  defp lock_id(resource_id, owner), do: {resource_id, owner}
end
