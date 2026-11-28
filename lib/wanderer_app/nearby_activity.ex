defmodule WandererApp.NearbyActivity do
  @moduledoc """
  K-space intel for systems on the map: who holds a system, its NPC kills in the last ESI hour,
  raidable skyhook windows, and how active the systems within a few gate jumps are.

  Pure reads over the in-memory data the fetchers keep. Every ESI response covers all of New
  Eden, so one set of fetchers serves every map of the instance.
  """

  alias WandererApp.NearbyActivity.{Graph, KillsFetcher, SkyhooksFetcher, SovereigntyFetcher}

  @max_summary_systems 100
  @k_space_classes [7, 8, 9]

  @spec enabled?() :: boolean()
  def enabled?, do: WandererApp.Env.nearby_activity_enabled?()

  @doc "Fetchers to supervise; none while the feature is off."
  @spec children() :: [module()]
  def children do
    if enabled?(), do: [KillsFetcher, SkyhooksFetcher, SovereigntyFetcher], else: []
  end

  @spec summary([integer()], integer(), integer()) :: map()
  def summary(solar_system_ids, radius, npc_threshold) do
    data = snapshot()

    systems =
      solar_system_ids
      |> Enum.take(@max_summary_systems)
      |> Enum.uniq()
      |> Enum.filter(&k_space?/1)
      |> Map.new(&{Integer.to_string(&1), system_summary(&1, radius, npc_threshold, data)})

    %{enabled: true, meta: meta(data), systems: systems}
  end

  defp snapshot do
    %{
      hours: KillsFetcher.hours(),
      skyhooks: SkyhooksFetcher.by_system(),
      skyhooks_meta: SkyhooksFetcher.meta(),
      holders: SovereigntyFetcher.holders(),
      now: DateTime.utc_now()
    }
  end

  defp meta(%{hours: hours, skyhooks_meta: skyhooks_meta}) do
    %{
      kills_published_at: hours |> List.first() |> then(&(&1 && &1.hour)),
      kills_hours: min(length(hours), 24),
      skyhooks_fetched_at: skyhooks_meta.fetched_at,
      skyhooks_stale: skyhooks_meta.stale
    }
  end

  defp system_summary(solar_system_id, radius, npc_threshold, data) do
    npc_kills =
      case KillsFetcher.npc(data.hours, solar_system_id) do
        nil -> nil
        npc -> Map.take(npc, [:last_hour, :prev_hour])
      end

    %{
      sovereignty: Map.get(data.holders, solar_system_id),
      npc_kills: npc_kills,
      skyhooks: skyhooks(data, solar_system_id),
      nearby: nearby(solar_system_id, radius, npc_threshold, data)
    }
  end

  defp nearby(solar_system_id, radius, npc_threshold, data) do
    radius = radius |> max(0) |> min(10)

    neighbours =
      solar_system_id
      |> Graph.within(radius)
      |> Enum.reject(fn {id, _jumps} -> id == solar_system_id end)
      |> Enum.map(fn {id, _jumps} -> id end)

    kills = Enum.map(neighbours, &last_hour(data.hours, &1))

    %{
      radius: radius,
      active_systems: Enum.count(kills, &(&1 >= npc_threshold)),
      max_npc_kills: Enum.max(kills, fn -> 0 end),
      skyhooks: neighbours |> Enum.map(&length(skyhooks(data, &1))) |> Enum.sum()
    }
  end

  defp last_hour([latest | _], solar_system_id), do: Map.get(latest.npc, solar_system_id, 0)
  defp last_hour([], _solar_system_id), do: 0

  defp skyhooks(data, solar_system_id),
    do: SkyhooksFetcher.for_system(data.skyhooks, solar_system_id, data.now)

  @doc false
  def k_space?(solar_system_id) when is_integer(solar_system_id) do
    case WandererApp.CachedInfo.get_system_static_info(solar_system_id) do
      {:ok, %{system_class: system_class}} -> system_class in @k_space_classes
      _ -> false
    end
  end

  def k_space?(_solar_system_id), do: false
end
