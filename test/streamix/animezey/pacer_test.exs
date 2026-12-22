defmodule Streamix.Animezey.PacerTest do
  use ExUnit.Case, async: false

  alias Streamix.Animezey.Pacer

  test "a waiting playback request takes the next slot ahead of the sync" do
    exhaust_window()

    background = for _ <- 1..5, do: start_acquire(:background, &Pacer.acquire/1)
    playback = start_acquire(:playback, &Pacer.acquire_playback/1)

    # The first slot of the next window is the viewer's, whoever wakes first.
    assert_receive {:acquired, workload, :ok}, 3_000
    assert workload == :playback

    # And the sync resumes as soon as nobody is waiting to play.
    assert_receive {:acquired, :background, :ok}, 3_000

    Enum.each([playback | background], &Task.shutdown(&1, :brutal_kill))
  end

  test "a viewer that dies while waiting does not hold the sync back" do
    exhaust_window()

    playback = start_acquire(:playback, &Pacer.acquire_playback/1)
    background = start_acquire(:background, &Pacer.acquire/1)
    Task.shutdown(playback, :brutal_kill)

    assert_receive {:acquired, :background, :ok}, 3_000
    Task.shutdown(background, :brutal_kill)
  end

  test "playback still gives up when no slot opens in time" do
    exhaust_window()

    assert Pacer.acquire_playback(0) == {:error, :timeout}
  end

  defp start_acquire(workload, acquire) do
    test_pid = self()
    Task.async(fn -> send(test_pid, {:acquired, workload, acquire.(10_000)}) end)
  end

  # Uses up the current one-second window with enough of it left for every
  # caller of the test to be waiting before the next one opens.
  defp exhaust_window do
    case Streamix.RateLimit.hit("animezey:api", 1_000, Pacer.limit()) do
      {:deny, remaining_ms} when remaining_ms >= 400 ->
        :ok

      {:deny, remaining_ms} ->
        Process.send_after(self(), :next_window, remaining_ms)
        assert_receive :next_window, 1_000
        exhaust_window()

      {:allow, _count} ->
        exhaust_window()
    end
  end
end
