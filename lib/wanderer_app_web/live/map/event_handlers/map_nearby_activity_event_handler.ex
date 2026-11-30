defmodule WandererAppWeb.MapNearbyActivityEventHandler do
  @moduledoc """
  Answers the map client's nearby activity requests from memory. The client polls; the server
  never pushes.
  """

  alias WandererApp.NearbyActivity

  @default_radius 5
  @default_npc_threshold 100

  def handle_ui_event("get_nearby_activity_summary", body, socket) do
    if NearbyActivity.enabled?() do
      ids =
        body
        |> Map.get("solar_system_ids", [])
        |> List.wrap()
        |> Enum.flat_map(&List.wrap(to_integer(&1)))

      radius = to_integer(Map.get(body, "radius")) || @default_radius
      npc_threshold = to_integer(Map.get(body, "npc_threshold")) || @default_npc_threshold

      {:reply, NearbyActivity.summary(ids, radius, npc_threshold), socket}
    else
      {:reply, %{enabled: false}, socket}
    end
  end

  def handle_ui_event("get_nearby_activity_pocket", body, socket) do
    if NearbyActivity.enabled?() do
      solar_system_id = to_integer(Map.get(body, "solar_system_id"))
      radius = to_integer(Map.get(body, "radius")) || @default_radius

      {:reply, NearbyActivity.pocket(solar_system_id, radius), socket}
    else
      {:reply, %{enabled: false}, socket}
    end
  end

  def handle_ui_event(_event, _body, socket), do: {:noreply, socket}

  defp to_integer(value) when is_integer(value), do: value

  defp to_integer(value) when is_binary(value) do
    case Integer.parse(value) do
      {integer, ""} -> integer
      _ -> nil
    end
  end

  defp to_integer(_value), do: nil
end
