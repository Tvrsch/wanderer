defmodule WandererApp.NearbyActivity.PlanetsTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias WandererApp.NearbyActivity
  alias WandererApp.NearbyActivity.Planets

  @key {Planets, :table}

  setup do
    :persistent_term.erase(@key)

    on_exit(fn ->
      :persistent_term.erase(@key)
      Application.delete_env(:wanderer_app, :nearby_activity_planets_path)
    end)
  end

  test "reads a planet from the bundled file" do
    assert Planets.get(40_013_231) == %{
             solar_system_id: 30_000_208,
             celestial_index: 10,
             reagent_type_id: 81_144,
             amount_per_cycle: 41,
             unsecured_capacity: 59_860
           }

    assert Planets.get(1) == nil
  end

  test "names a planet after its system and celestial index" do
    Planets.put_table(%{
      7 => %{celestial_index: 3},
      8 => %{celestial_index: 14}
    })

    assert Planets.name(7, "3-JCJT") == "3-JCJT III"
    assert Planets.name(8, "X-7OMU") == "X-7OMU XIV"
    assert Planets.name(9, "X-7OMU") == nil
  end

  test "roman numerals for celestial indices 1 to 20" do
    expected =
      ~w(I II III IV V VI VII VIII IX X XI XII XIII XIV XV XVI XVII XVIII XIX XX)

    assert Enum.map(1..20, &Planets.roman/1) == expected
  end

  test "a missing or invalid file is an empty table" do
    path = Path.join(System.tmp_dir!(), "skyhook_planets_invalid_#{System.unique_integer()}.json")
    File.write!(path, "not json")
    on_exit(fn -> File.rm(path) end)

    log =
      capture_log(fn ->
        assert Planets.load("/nonexistent/skyhook_planets.json") == %{}
        assert Planets.load(path) == %{}
      end)

    assert log =~ "cannot load skyhook planets"
  end

  test "a missing file is logged once across repeated pocket requests" do
    Application.put_env(:wanderer_app, :nearby_activity_planets_path, "/nonexistent/planets.json")

    origin = 30_002_805
    now = DateTime.utc_now()

    Cachex.put(:system_static_info_cache, origin, %{
      solar_system_id: origin,
      solar_system_name: "S1",
      region_name: "Region",
      system_class: 9,
      security: "-0.4"
    })

    NearbyActivity.Graph.put_adjacency(%{origin => []})

    WandererApp.Cache.insert(:nearby_activity_skyhooks, %{
      by_system: %{
        origin => [%{planet_id: 5, start: DateTime.add(now, -60), end: DateTime.add(now, 3600)}]
      },
      fetched_at: now,
      last_error: nil
    })

    on_exit(fn ->
      Cachex.del(:system_static_info_cache, origin)
      :persistent_term.erase({NearbyActivity.Graph, :adjacency})
      WandererApp.Cache.delete(:nearby_activity_skyhooks)
    end)

    log =
      capture_log(fn ->
        for _ <- 1..3 do
          assert %{rows: [%{skyhooks: [skyhook]}]} = NearbyActivity.pocket(origin, 1)
          assert %{planet_id: 5, planet_name: nil, reagent_type_id: nil} = skyhook
        end
      end)

    assert length(String.split(log, "cannot load skyhook planets")) == 2
  end
end
