defmodule WandererApp.NearbyActivityTest do
  use ExUnit.Case, async: false

  alias WandererApp.NearbyActivity
  alias WandererApp.NearbyActivity.{Graph, PricesFetcher, SkyhookLedger}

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
        [
          :nearby_activity_kills,
          :nearby_activity_skyhooks,
          :nearby_activity_sovereignty,
          :nearby_activity_prices
        ],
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

  describe "pocket/2" do
    setup do
      NearbyActivity.Planets.put_table(%{1 => %{celestial_index: 6, reagent_type_id: 81_143}})
      on_exit(fn -> :persistent_term.erase({NearbyActivity.Planets, :table}) end)
    end

    test "lists every k-space system within the radius, sorted by jumps then name", %{
      latest: latest
    } do
      assert %{enabled: true, origin: @origin, meta: meta, rows: rows} =
               NearbyActivity.pocket(@origin, 2)

      assert meta.kills_published_at == latest

      assert Enum.map(rows, &{&1.solar_system_id, &1.jumps}) ==
               [{@origin, 0}, {@busy, 1}, {@lowsec, 1}, {@quiet, 2}]

      [origin | _] = rows

      assert %{
               solar_system_name: "S30002805",
               region_name: "Region",
               security: "-0.4",
               sovereignty: %{ticker: "CONDI"},
               npc_kills: %{last_hour: 12, prev_hour: 40, history: [40, 12], hours: 2},
               ship_kills: 0,
               pod_kills: 0
             } = origin
    end

    test "lists only future skyhook windows, with planet names", %{now: now} do
      %{rows: rows} = NearbyActivity.pocket(@origin, 2)
      by_id = Map.new(rows, &{&1.solar_system_id, &1})

      assert [skyhook] = by_id[@origin].skyhooks

      assert skyhook == %{
               planet_id: 1,
               planet_name: "S30002805 VI",
               reagent_type_id: 81_143,
               start: DateTime.add(now, -3600),
               end: DateTime.add(now, 3600),
               value_estimate: nil,
               value_lower_bound: false
             }

      assert by_id[@lowsec].skyhooks == []

      assert [
               %{
                 planet_id: 3,
                 planet_name: nil,
                 reagent_type_id: nil,
                 value_estimate: nil,
                 value_lower_bound: false
               }
             ] = by_id[@quiet].skyhooks
    end

    test "a skyhook window carries the value estimate from the ledger and the price", %{now: now} do
      NearbyActivity.Planets.put_table(%{
        1 => %{
          solar_system_id: @origin,
          celestial_index: 6,
          reagent_type_id: 81_143,
          amount_per_cycle: 1059,
          unsecured_capacity: 1_546_140
        }
      })

      WandererApp.Cache.insert(:nearby_activity_prices, %{81_143 => 1747.11})
      state = WandererApp.Cache.get(:nearby_activity_skyhooks)

      put_ledger = fn emptied ->
        WandererApp.Cache.insert(
          :nearby_activity_skyhooks,
          Map.put(state, :ledger, %{
            tracking_since: DateTime.add(now, -616 * 3600),
            emptied: emptied,
            windows: %{}
          })
        )
      end

      put_ledger.(%{1 => DateTime.add(now, -506 * 3600)})
      assert [origin] = NearbyActivity.pocket(@origin, 0).rows
      assert [%{value_estimate: exact, value_lower_bound: false}] = origin.skyhooks
      assert_in_delta exact, 468_097_941, 5_000

      put_ledger.(%{})
      assert [origin] = NearbyActivity.pocket(@origin, 0).rows
      assert [%{value_estimate: at_least, value_lower_bound: true}] = origin.skyhooks
      assert_in_delta at_least, 569_858_363, 5_000
    end

    test "without a price or before the first skyhook poll there is no value", %{now: now} do
      NearbyActivity.Planets.put_table(%{
        1 => %{
          solar_system_id: @origin,
          celestial_index: 6,
          reagent_type_id: 81_143,
          amount_per_cycle: 1059,
          unsecured_capacity: 1_546_140
        }
      })

      no_value = fn ->
        assert [%{skyhooks: [skyhook]}] = NearbyActivity.pocket(@origin, 0).rows

        assert %{
                 planet_name: "S30002805 VI",
                 reagent_type_id: 81_143,
                 value_estimate: nil,
                 value_lower_bound: false
               } = skyhook
      end

      WandererApp.Cache.insert(:nearby_activity_prices, %{81_143 => 1747.11})
      no_value.()

      state = WandererApp.Cache.get(:nearby_activity_skyhooks)
      ledger = %{tracking_since: DateTime.add(now, -3600), emptied: %{}, windows: %{}}
      WandererApp.Cache.insert(:nearby_activity_skyhooks, Map.put(state, :ledger, ledger))
      WandererApp.Cache.insert(:nearby_activity_prices, %{81_144 => 3453.78})
      no_value.()
    end

    test "radius is clamped to 0..10" do
      assert @far in Enum.map(NearbyActivity.pocket(@origin, 99).rows, & &1.solar_system_id)
      assert [%{solar_system_id: @origin}] = NearbyActivity.pocket(@origin, -3).rows
    end

    test "w-space, unknown and missing origins have no rows" do
      assert %{enabled: true, origin: @wormhole, rows: []} = NearbyActivity.pocket(@wormhole, 5)

      ExUnit.CaptureLog.capture_log(fn ->
        assert %{rows: []} = NearbyActivity.pocket(39_999_999, 5)
      end)

      assert %{enabled: true, origin: nil, rows: []} = NearbyActivity.pocket(nil, 5)
    end

    test "a system absent from the latest hour counts zero" do
      %{rows: rows} = NearbyActivity.pocket(@origin, 1)
      lowsec = Enum.find(rows, &(&1.solar_system_id == @lowsec))

      assert %{last_hour: 0, prev_hour: 0} = lowsec.npc_kills
      assert lowsec.ship_kills == 0
      assert lowsec.pod_kills == 0
    end

    test "before the first kills fetch npc_kills is null and pvp is zero" do
      WandererApp.Cache.delete(:nearby_activity_kills)

      assert [%{npc_kills: nil, ship_kills: 0, pod_kills: 0}] =
               NearbyActivity.pocket(@origin, 0).rows
    end

    test "three consecutive hours give a three point history", %{now: now} do
      hours =
        for {ago, npc, ship} <- [{600, 30, 2}, {4200, 20, 0}, {7800, 10, 0}] do
          %{
            hour: DateTime.add(now, -ago),
            npc: %{@origin => npc},
            ship: %{@origin => ship},
            pod: %{@origin => 1}
          }
        end

      WandererApp.Cache.insert(:nearby_activity_kills, %{hours: hours, fetched_at: now})

      assert [row] = NearbyActivity.pocket(@origin, 0).rows
      assert row.npc_kills == %{last_hour: 30, prev_hour: 20, history: [10, 20, 30], hours: 3}
      assert row.ship_kills == 2
      assert row.pod_kills == 1
    end
  end

  describe "skyhook_value/5" do
    @now ~U[2026-12-01 15:00:00Z]
    @prices %{81_143 => 1747.11, 81_144 => 3453.78}
    @gas %{reagent_type_id: 81_143, amount_per_cycle: 1059, unsecured_capacity: 1_546_140}
    @ice %{reagent_type_id: 81_144, amount_per_cycle: 41, unsecured_capacity: 59_860}

    defp ledger(tracking_hours_ago, emptied_hours_ago \\ nil) do
      %{
        SkyhookLedger.new()
        | tracking_since: DateTime.add(@now, -tracking_hours_ago * 3600),
          emptied:
            if(emptied_hours_ago,
              do: %{7 => DateTime.add(@now, -emptied_hours_ago * 3600)},
              else: %{}
            )
      }
    end

    test "counts half the output since the last raid seen, as an exact value" do
      assert NearbyActivity.skyhook_value(@gas, 7, ledger(900, 506), @prices, @now) ==
               {468_097_941, false}
    end

    test "counts from the start of tracking as a lower bound when no raid was seen" do
      planet = %{@gas | amount_per_cycle: 804, unsecured_capacity: 1_173_840}

      assert NearbyActivity.skyhook_value(planet, 7, ledger(616), @prices, @now) ==
               {432_640_344, true}
    end

    test "a full bay is the capacity and no longer a lower bound" do
      assert NearbyActivity.skyhook_value(@ice, 7, ledger(3000), @prices, @now) ==
               {206_743_271, false}

      assert NearbyActivity.skyhook_value(@ice, 7, ledger(4000, 3000), @prices, @now) ==
               {206_743_271, false}

      assert NearbyActivity.skyhook_value(@ice, 7, ledger(4000, 2000), @prices, @now) ==
               {141_604_980, false}
    end

    test "there is no value without a known planet, a price or a ledger" do
      assert NearbyActivity.skyhook_value(nil, 7, ledger(10), @prices, @now) == {nil, false}

      assert NearbyActivity.skyhook_value(
               %{celestial_index: 6, reagent_type_id: 81_143},
               7,
               ledger(10),
               @prices,
               @now
             ) == {nil, false}

      assert NearbyActivity.skyhook_value(@gas, 7, ledger(10), %{81_144 => 3453.78}, @now) ==
               {nil, false}

      assert NearbyActivity.skyhook_value(@gas, 7, SkyhookLedger.new(), @prices, @now) ==
               {nil, false}
    end

    test "a reference later than now gives zero" do
      assert NearbyActivity.skyhook_value(@gas, 7, ledger(-1), @prices, @now) == {0, true}
      assert NearbyActivity.skyhook_value(@gas, 7, ledger(10, -1), @prices, @now) == {0, false}
    end
  end

  test "summary replies carry no value fields" do
    WandererApp.Cache.insert(:nearby_activity_prices, %{81_143 => 1747.11})
    %{systems: %{"30002805" => system}} = NearbyActivity.summary([@origin], 2, 100)

    assert [skyhook] = system.skyhooks
    assert Map.keys(skyhook) |> Enum.sort() == [:end, :planet_id, :start]
  end

  test "children are empty while the feature is off" do
    refute NearbyActivity.enabled?()
    assert NearbyActivity.children() == []
  end

  test "children include the prices fetcher while the feature is on" do
    Application.put_env(:wanderer_app, :nearby_activity_enabled, true)
    on_exit(fn -> Application.put_env(:wanderer_app, :nearby_activity_enabled, false) end)

    assert PricesFetcher in NearbyActivity.children()
  end
end
