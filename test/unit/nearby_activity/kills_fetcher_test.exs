defmodule WandererApp.NearbyActivity.KillsFetcherTest do
  use ExUnit.Case, async: false

  alias WandererApp.NearbyActivity.KillsFetcher

  @fixtures Path.expand("fixtures", __DIR__)
  @ratting 30_002_805
  @pvp_only 30_001_133
  @absent 30_000_142

  setup do
    on_exit(fn -> WandererApp.Cache.delete(:nearby_activity_kills) end)
    :ok
  end

  defp fixture_body,
    do: @fixtures |> Path.join("system_kills.json") |> File.read!() |> Jason.decode!()

  defp hour(at, npc), do: %{hour: at, npc: npc, ship: %{}, pod: %{}}

  defp start_fetcher(fetch, data_dir \\ nil) do
    {:ok, pid} =
      KillsFetcher.start_link(name: :nearby_activity_kills_test, fetch: fetch, data_dir: data_dir)

    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)
    # the first call returns after handle_continue, the second after the :fetch it queued
    :sys.get_state(pid)
    :sys.get_state(pid)
    pid
  end

  describe "parse_body/1" do
    test "keeps per-system npc, ship and pod kills above zero" do
      parsed = KillsFetcher.parse_body(fixture_body())

      assert parsed.npc[@ratting] == 480
      assert map_size(parsed.npc) == 8
      refute Map.has_key?(parsed.npc, @pvp_only)
      assert parsed.ship[@pvp_only] == 1
      assert parsed.pod[@pvp_only] == 1
      refute Map.has_key?(parsed.ship, @ratting)
    end
  end

  describe "store_hour/3" do
    test "the same Last-Modified twice keeps one hour, the newer read winning" do
      now = ~U[2026-11-28 15:00:00Z]
      {hours, true} = KillsFetcher.store_hour([], hour(~U[2026-11-28 14:41:26Z], %{1 => 5}), now)

      {hours, false} =
        KillsFetcher.store_hour(hours, hour(~U[2026-11-28 14:41:26Z], %{1 => 7}), now)

      assert [%{npc: %{1 => 7}}] = hours
    end

    test "a new hour is prepended" do
      now = ~U[2026-11-28 15:00:00Z]
      {hours, true} = KillsFetcher.store_hour([], hour(~U[2026-11-28 13:41:26Z], %{}), now)
      {hours, true} = KillsFetcher.store_hour(hours, hour(~U[2026-11-28 14:41:26Z], %{}), now)

      assert Enum.map(hours, & &1.hour) == [~U[2026-11-28 14:41:26Z], ~U[2026-11-28 13:41:26Z]]
    end

    test "keeps at most 25 hours and nothing older than 25 hours" do
      now = ~U[2026-11-28 15:00:00Z]

      hours =
        Enum.reduce(30..0//-1, [], fn ago, hours ->
          at = DateTime.add(~U[2026-11-28 14:41:26Z], -ago * 3600, :second)
          {hours, _} = KillsFetcher.store_hour(hours, hour(at, %{}), now)
          hours
        end)

      assert length(hours) == 25
      oldest = List.last(hours).hour
      assert DateTime.diff(now, oldest) <= 25 * 3600
    end
  end

  describe "npc/2 and pvp/2" do
    test "last hour, previous hour and oldest-first history" do
      hours = [
        hour(~U[2026-11-28 14:41:26Z], %{@ratting => 12}),
        hour(~U[2026-11-28 13:41:26Z], %{@ratting => 40}),
        hour(~U[2026-11-28 12:41:26Z], %{})
      ]

      assert KillsFetcher.npc(hours, @ratting) == %{
               last_hour: 12,
               prev_hour: 40,
               history: [0, 40, 12],
               hours: 3
             }
    end

    test "a system absent from an hour counts as zero" do
      hours = [hour(~U[2026-11-28 14:41:26Z], %{@ratting => 12})]

      assert %{last_hour: 0, prev_hour: nil, history: [0], hours: 1} =
               KillsFetcher.npc(hours, @absent)
    end

    test "prev_hour is nil with one hour or when the previous stored hour is not the one before" do
      assert %{prev_hour: nil} = KillsFetcher.npc([hour(~U[2026-11-28 14:41:26Z], %{})], 1)

      gap = [hour(~U[2026-11-28 14:41:26Z], %{1 => 3}), hour(~U[2026-11-28 10:41:26Z], %{1 => 9})]
      assert %{last_hour: 3, prev_hour: nil, history: [9, 3]} = KillsFetcher.npc(gap, 1)
    end

    test "history holds at most 24 values" do
      hours =
        for ago <- 0..24,
            do: hour(DateTime.add(~U[2026-11-28 14:41:26Z], -ago * 3600, :second), %{1 => ago})

      assert %{history: history, hours: 24} = KillsFetcher.npc(hours, 1)
      assert length(history) == 24
      assert List.last(history) == 0
    end

    test "nil before any hour was fetched" do
      assert KillsFetcher.npc([], @ratting) == nil
      assert KillsFetcher.pvp([], @ratting) == nil
      assert KillsFetcher.npc(@ratting) == nil
    end

    test "pvp is the latest hour's ship and pod kills" do
      parsed =
        fixture_body() |> KillsFetcher.parse_body() |> Map.put(:hour, ~U[2026-11-28 14:41:26Z])

      assert KillsFetcher.pvp([parsed], @pvp_only) == %{ship: 1, pod: 1}
      assert KillsFetcher.pvp([parsed], @ratting) == %{ship: 0, pod: 0}
    end
  end

  describe "the process" do
    test "fetches on start and publishes the hour to the cache" do
      published = DateTime.utc_now() |> DateTime.add(-600, :second) |> DateTime.truncate(:second)
      body = fixture_body()

      start_fetcher(fn ->
        {:ok, %{body: body, last_modified: published, expires: DateTime.add(published, 3600)}}
      end)

      assert %{published_at: ^published, hours: 1, fetched_at: %DateTime{}} = KillsFetcher.meta()
      assert %{last_hour: 480, prev_hour: nil, hours: 1} = KillsFetcher.npc(@ratting)
      assert %{ship: 1, pod: 1} = KillsFetcher.pvp(@pvp_only)
    end

    test "keeps the stored hours when a fetch fails" do
      published = DateTime.utc_now() |> DateTime.add(-600, :second) |> DateTime.truncate(:second)
      body = fixture_body()
      {:ok, agent} = Agent.start_link(fn -> :ok end)

      pid =
        start_fetcher(fn ->
          case Agent.get_and_update(agent, &{&1, :fail}) do
            :ok -> {:ok, %{body: body, last_modified: published, expires: nil}}
            :fail -> {:error, :econnrefused}
          end
        end)

      send(pid, :fetch)
      :sys.get_state(pid)

      assert Process.alive?(pid)
      assert %{published_at: ^published, hours: 1} = KillsFetcher.meta()
      assert %{last_hour: 480} = KillsFetcher.npc(@ratting)
    end
  end

  describe "snapshot" do
    @tag :tmp_dir
    test "round trip through the data dir", %{tmp_dir: dir} do
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      hours = [
        hour(DateTime.add(now, -600), %{1 => 3}),
        hour(DateTime.add(now, -4200), %{1 => 9})
      ]

      assert :ok = KillsFetcher.save_snapshot(dir, hours)
      assert KillsFetcher.load_snapshot(dir, now) == hours
    end

    @tag :tmp_dir
    test "drops snapshot entries older than 25 hours", %{tmp_dir: dir} do
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      fresh = hour(DateTime.add(now, -600), %{1 => 3})
      old = hour(DateTime.add(now, -26 * 3600), %{1 => 9})

      KillsFetcher.save_snapshot(dir, [fresh, old])
      assert KillsFetcher.load_snapshot(dir, now) == [fresh]
    end

    @tag :tmp_dir
    test "a corrupt snapshot is ignored", %{tmp_dir: dir} do
      File.write!(Path.join(dir, "nearby_activity_kills.bin"), "not a term")
      assert KillsFetcher.load_snapshot(dir, DateTime.utc_now()) == []

      File.write!(Path.join(dir, "nearby_activity_kills.bin"), :erlang.term_to_binary(%{a: 1}))
      assert KillsFetcher.load_snapshot(dir, DateTime.utc_now()) == []
    end

    @tag :tmp_dir
    test "the process starts from the snapshot and writes a new hour to it", %{tmp_dir: dir} do
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      earlier = hour(DateTime.add(now, -4200), %{@ratting => 40})
      KillsFetcher.save_snapshot(dir, [earlier])
      published = DateTime.add(now, -600)
      body = fixture_body()

      start_fetcher(fn -> {:ok, %{body: body, last_modified: published, expires: nil}} end, dir)

      assert %{last_hour: 480, prev_hour: 40, hours: 2} = KillsFetcher.npc(@ratting)
      assert [%{hour: ^published}, ^earlier] = KillsFetcher.load_snapshot(dir, now)
    end

    test "no data dir means no snapshot" do
      assert KillsFetcher.load_snapshot(nil, DateTime.utc_now()) == []
      assert KillsFetcher.save_snapshot(nil, []) == :ok
    end
  end

  test "next_refresh follows Expires plus 15 s within 1..65 minutes, 10 minutes without it" do
    now = ~U[2026-11-28 15:00:00Z]
    assert KillsFetcher.next_refresh(nil, now) == :timer.minutes(10)

    assert KillsFetcher.next_refresh(~U[2026-11-28 15:41:26Z], now) ==
             :timer.seconds(41 * 60 + 41)

    assert KillsFetcher.next_refresh(~U[2026-11-28 14:00:00Z], now) == :timer.minutes(1)
    assert KillsFetcher.next_refresh(~U[2026-11-28 18:00:00Z], now) == :timer.minutes(65)
  end
end
