defmodule WandererApp.NearbyActivity.SkyhooksFetcherTest do
  use ExUnit.Case, async: false

  alias WandererApp.NearbyActivity.SkyhooksFetcher

  @fixtures Path.expand("fixtures", __DIR__)
  @two_windows 30_000_889

  setup do
    on_exit(fn -> WandererApp.Cache.delete(:nearby_activity_skyhooks) end)
    :ok
  end

  defp fixture_body,
    do: @fixtures |> Path.join("skyhooks_raidable.json") |> File.read!() |> Jason.decode!()

  defp window(planet_id, solar_system_id, start, finish) do
    %{
      "planet_id" => planet_id,
      "solar_system_id" => solar_system_id,
      "theft_vulnerability" => %{
        "start" => DateTime.to_iso8601(start),
        "end" => DateTime.to_iso8601(finish)
      }
    }
  end

  defp start_fetcher(responses) do
    {:ok, agent} = Agent.start_link(fn -> responses end)

    fetch = fn ->
      Agent.get_and_update(agent, fn
        [last] -> {last, [last]}
        [next | rest] -> {next, rest}
      end)
    end

    {:ok, pid} = SkyhooksFetcher.start_link(name: :nearby_activity_skyhooks_test, fetch: fetch)
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)
    :sys.get_state(pid)
    pid
  end

  test "parse_body groups windows by system, sorted by start" do
    assert {:ok, by_system} = SkyhooksFetcher.parse_body(fixture_body())

    assert [first, second] = by_system[@two_windows]
    assert first.planet_id == 40_056_828
    assert first.start == ~U[2026-11-28 13:50:21Z]
    assert first.end == ~U[2026-11-28 15:50:21Z]
    assert second.planet_id == 40_056_757
    assert by_system |> Map.values() |> List.flatten() |> length() == 12
  end

  test "parse_body rejects an unexpected body" do
    assert {:error, {:unexpected_body, []}} = SkyhooksFetcher.parse_body([])
  end

  test "readers drop windows that have ended" do
    {:ok, by_system} = SkyhooksFetcher.parse_body(fixture_body())

    assert [%{planet_id: 40_056_757}] =
             SkyhooksFetcher.for_system(by_system, @two_windows, ~U[2026-11-28 16:00:00Z])

    assert length(SkyhooksFetcher.for_system(by_system, @two_windows, ~U[2026-11-28 15:00:00Z])) ==
             2

    assert SkyhooksFetcher.for_system(by_system, 1, ~U[2026-11-28 15:00:00Z]) == []
  end

  test "each success replaces the whole set" do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    later = DateTime.add(now, 3600)

    pid =
      start_fetcher([
        {:ok, %{body: %{"skyhooks" => [window(1, 10, now, later), window(2, 20, now, later)]}}},
        {:ok, %{body: %{"skyhooks" => [window(3, 30, now, later)]}}}
      ])

    assert [%{planet_id: 1}] = SkyhooksFetcher.for_system(10)

    send(pid, :fetch)
    :sys.get_state(pid)

    assert SkyhooksFetcher.for_system(10) == []
    assert SkyhooksFetcher.for_system(20) == []
    assert [%{planet_id: 3}] = SkyhooksFetcher.for_system(30)
  end

  test "keeps the previous data on error" do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    pid =
      start_fetcher([
        {:ok, %{body: %{"skyhooks" => [window(1, 10, now, DateTime.add(now, 3600))]}}},
        {:error, :timeout}
      ])

    %{fetched_at: fetched_at} = SkyhooksFetcher.meta()
    send(pid, :fetch)
    :sys.get_state(pid)

    assert Process.alive?(pid)
    assert [%{planet_id: 1}] = SkyhooksFetcher.for_system(10)
    assert %{fetched_at: ^fetched_at, stale: false} = SkyhooksFetcher.meta()
  end

  test "stale? is true without data or when the data is over 10 minutes old" do
    now = ~U[2026-11-28 15:00:00Z]
    assert SkyhooksFetcher.stale?(nil, now)
    assert SkyhooksFetcher.stale?(~U[2026-11-28 14:49:00Z], now)
    refute SkyhooksFetcher.stale?(~U[2026-11-28 14:55:00Z], now)
    assert SkyhooksFetcher.stale?()
  end
end
