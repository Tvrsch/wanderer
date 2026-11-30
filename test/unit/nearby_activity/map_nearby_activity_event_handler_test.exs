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
end
