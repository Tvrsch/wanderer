defmodule WandererAppWeb.MapNearbyActivityEventHandlerTest do
  use ExUnit.Case, async: false

  alias WandererAppWeb.MapNearbyActivityEventHandler

  @origin 30_002_805

  setup do
    socket = %Phoenix.LiveView.Socket{}
    %{socket: socket}
  end

  test "replies enabled: false while the feature is off", %{socket: socket} do
    refute WandererApp.Env.nearby_activity_enabled?()

    assert {:reply, %{enabled: false}, ^socket} =
             MapNearbyActivityEventHandler.handle_ui_event(
               "get_nearby_activity_summary",
               %{"solar_system_ids" => [@origin], "radius" => 5, "npc_threshold" => 100},
               socket
             )
  end

  test "replies with the summary while the feature is on", %{socket: socket} do
    Application.put_env(:wanderer_app, :nearby_activity_enabled, true)

    Cachex.put(:system_static_info_cache, @origin, %{solar_system_id: @origin, system_class: 9})
    WandererApp.NearbyActivity.Graph.put_adjacency(%{@origin => []})

    on_exit(fn ->
      Application.put_env(:wanderer_app, :nearby_activity_enabled, false)
      Cachex.del(:system_static_info_cache, @origin)
      :persistent_term.erase({WandererApp.NearbyActivity.Graph, :adjacency})
    end)

    assert {:reply, %{enabled: true, systems: %{"30002805" => system}}, ^socket} =
             MapNearbyActivityEventHandler.handle_ui_event(
               "get_nearby_activity_summary",
               %{"solar_system_ids" => ["30002805", "junk", nil], "radius" => "3"},
               socket
             )

    assert system.nearby.radius == 3
    assert system.npc_kills == nil
  end

  test "pocket replies enabled: false while the feature is off", %{socket: socket} do
    assert {:reply, %{enabled: false}, ^socket} =
             MapNearbyActivityEventHandler.handle_ui_event(
               "get_nearby_activity_pocket",
               %{"solar_system_id" => @origin, "radius" => 5},
               socket
             )
  end

  test "pocket parses its input while the feature is on", %{socket: socket} do
    Application.put_env(:wanderer_app, :nearby_activity_enabled, true)

    Cachex.put(:system_static_info_cache, @origin, %{
      solar_system_id: @origin,
      solar_system_name: "X-7OMU",
      region_name: "Deklein",
      system_class: 9,
      security: "-0.4"
    })

    WandererApp.NearbyActivity.Graph.put_adjacency(%{@origin => []})

    on_exit(fn ->
      Application.put_env(:wanderer_app, :nearby_activity_enabled, false)
      Cachex.del(:system_static_info_cache, @origin)
      :persistent_term.erase({WandererApp.NearbyActivity.Graph, :adjacency})
    end)

    assert {:reply, %{enabled: true, origin: @origin, rows: [%{jumps: 0}]}, ^socket} =
             MapNearbyActivityEventHandler.handle_ui_event(
               "get_nearby_activity_pocket",
               %{"solar_system_id" => "30002805", "radius" => "junk"},
               socket
             )

    assert {:reply, %{enabled: true, origin: nil, rows: []}, ^socket} =
             MapNearbyActivityEventHandler.handle_ui_event(
               "get_nearby_activity_pocket",
               %{"solar_system_id" => "x"},
               socket
             )
  end
end
