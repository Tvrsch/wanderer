defmodule WandererApp.NearbyActivityTest do
  use ExUnit.Case, async: false

  alias WandererApp.NearbyActivity
  alias WandererApp.NearbyActivity.Graph

  @origin 30_002_805
  @busy 30_002_806
  @quiet 30_002_807
  @far 30_002_808
  @lowsec 30_002_809
  @wormhole 31_000_005
  @nullsec 9
  @lowsec_class 8
  @c5 5

  setup do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    previous = DateTime.add(now, -4200)
    latest = DateTime.add(now, -600)

    # origin - busy - quiet - far, and origin - lowsec
    Graph.put_adjacency(%{
      @origin => [@busy, @lowsec],
      @busy => [@origin, @quiet],
      @quiet => [@busy, @far],
      @far => [@quiet],
      @lowsec => [@origin]
    })

    static = [
      {@origin, @nullsec},
      {@busy, @nullsec},
      {@quiet, @nullsec},
      {@far, @nullsec},
      {@lowsec, @lowsec_class},
      {@wormhole, @c5}
    ]

    Enum.each(static, fn {id, class} -> put_static(id, class) end)

    WandererApp.Cache.insert(:nearby_activity_kills, %{
      hours: [
        %{
          hour: latest,
          npc: %{@origin => 12, @busy => 412, @quiet => 30, @far => 900, @wormhole => 5},
          ship: %{},
          pod: %{}
        },
        %{hour: previous, npc: %{@origin => 40}, ship: %{}, pod: %{}}
      ],
      fetched_at: now
    })

    WandererApp.Cache.insert(:nearby_activity_skyhooks, %{
      by_system: %{
        @origin => [
          %{planet_id: 1, start: DateTime.add(now, -3600), end: DateTime.add(now, 3600)},
          %{planet_id: 2, start: DateTime.add(now, -9000), end: DateTime.add(now, -60)}
        ],
        @quiet => [%{planet_id: 3, start: DateTime.add(now, 600), end: DateTime.add(now, 7800)}],
        @lowsec => [%{planet_id: 4, start: DateTime.add(now, -7200), end: DateTime.add(now, -10)}]
      },
      fetched_at: now,
      last_error: nil
    })

    WandererApp.Cache.insert(:nearby_activity_sovereignty, %{
      @origin => %{alliance_id: 1_354_830_081, name: "Goonswarm Federation", ticker: "CONDI"}
    })

    on_exit(fn ->
      :persistent_term.erase({Graph, :adjacency})
      Enum.each(static, fn {id, _} -> Cachex.del(:system_static_info_cache, id) end)

      Enum.each(
        [:nearby_activity_kills, :nearby_activity_skyhooks, :nearby_activity_sovereignty],
        &WandererApp.Cache.delete/1
      )
    end)

    %{latest: latest, now: now}
  end

  defp put_static(id, system_class) do
    Cachex.put(:system_static_info_cache, id, %{
      solar_system_id: id,
      solar_system_name: "S#{id}",
      region_name: "Region",
      system_class: system_class,
      security: "-0.4"
    })
  end

  test "summary of a nullsec system", %{latest: latest, now: now} do
    reply = NearbyActivity.summary([@origin], 2, 100)

    assert %{enabled: true, meta: meta, systems: %{"30002805" => system}} = reply

    assert meta.kills_published_at == latest
    assert meta.kills_hours == 2
    assert meta.skyhooks_fetched_at == now
    assert meta.skyhooks_stale == false

    assert system.sovereignty.ticker == "CONDI"
    assert system.npc_kills == %{last_hour: 12, prev_hour: 40}
    assert [%{planet_id: 1}] = system.skyhooks

    # within 2 jumps: busy (412) and quiet (30) and lowsec (0); far is 3 jumps out
    assert system.nearby == %{radius: 2, active_systems: 1, max_npc_kills: 412, skyhooks: 1}
  end

  test "the origin is not counted as nearby, even when it is active" do
    %{systems: %{"30002805" => system}} = NearbyActivity.summary([@origin], 3, 10)

    assert system.npc_kills.last_hour == 12
    assert system.nearby.active_systems == 3
    assert system.nearby.max_npc_kills == 900
  end

  test "a system nobody holds has null sovereignty, and only future windows are listed" do
    %{systems: %{"30002809" => system}} = NearbyActivity.summary([@lowsec], 1, 100)

    assert system.sovereignty == nil
    assert system.skyhooks == []
    assert system.npc_kills == %{last_hour: 0, prev_hour: 0}
    assert system.nearby.skyhooks == 1
  end

  test "w-space and unknown-class ids are skipped" do
    %{systems: systems} = NearbyActivity.summary([@wormhole, @origin], 1, 100)
    assert Map.keys(systems) == ["30002805"]
  end

  test "npc_kills is null before the first fetch" do
    WandererApp.Cache.delete(:nearby_activity_kills)

    %{meta: meta, systems: %{"30002805" => system}} = NearbyActivity.summary([@origin], 1, 100)
    assert system.npc_kills == nil
    assert meta.kills_published_at == nil
    assert meta.kills_hours == 0
  end

  test "accepts at most 100 system ids" do
    ids = Enum.map(1..150, &(30_100_000 + &1))
    Enum.each(ids, &put_static(&1, @nullsec))
    on_exit(fn -> Enum.each(ids, &Cachex.del(:system_static_info_cache, &1)) end)

    %{systems: systems} = NearbyActivity.summary(ids, 1, 100)

    assert map_size(systems) == 100
    assert Map.has_key?(systems, "30100100")
    refute Map.has_key?(systems, "30100101")
  end

  test "children are empty while the feature is off" do
    refute NearbyActivity.enabled?()
    assert NearbyActivity.children() == []
  end
end
