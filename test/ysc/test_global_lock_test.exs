defmodule Ysc.Test.GlobalLockTest do
  use ExUnit.Case, async: false

  alias Ysc.Test.GlobalLock

  test "a second acquire waits until the first owner releases" do
    lock = unique_lock()
    parent = self()
    first = GlobalLock.acquire!(lock)

    waiter =
      Task.async(fn ->
        send(parent, :waiting)
        second = GlobalLock.acquire!(lock)
        send(parent, :acquired_second)
        GlobalLock.release!(second, fn -> :ok end)
      end)

    assert_receive :waiting, 2_000
    refute_receive :acquired_second, 200

    GlobalLock.release!(first, fn -> :ok end)
    assert_receive :acquired_second, 2_000
    Task.await(waiter, 2_000)
  end

  test "acquire! serializes with :global.trans/4 on the same resource" do
    lock = unique_lock()
    parent = self()
    owner = GlobalLock.acquire!(lock)

    waiter =
      Task.async(fn ->
        send(parent, :waiting)

        :global.trans(
          lock,
          fn ->
            send(parent, :trans_entered)
            :ok
          end,
          [Node.self()],
          :infinity
        )
      end)

    assert_receive :waiting, 2_000
    refute_receive :trans_entered, 200

    GlobalLock.release!(owner, fn -> :ok end)
    assert_receive :trans_entered, 2_000
    Task.await(waiter, 2_000)
  end

  test "with_kiosk_api_key nests inside capture without waiting on trans" do
    token = Ysc.Test.KioskAPIKeyHelper.capture_kiosk_api_key!("outer-key")

    try do
      Ysc.Test.KioskAPIKeyHelper.with_kiosk_api_key(nil, fn ->
        assert Application.get_env(:ysc, :kiosk_api_key) == nil
      end)

      assert Application.get_env(:ysc, :kiosk_api_key) == "outer-key"
    after
      Ysc.Test.KioskAPIKeyHelper.restore_kiosk_api_key!(token)
    end
  end

  defp unique_lock do
    {:"ysc_test_global_lock_#{System.unique_integer([:positive])}", :lock}
  end
end
