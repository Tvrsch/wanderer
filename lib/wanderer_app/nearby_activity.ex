defmodule WandererApp.NearbyActivity do
  @moduledoc """
  K-space intel for systems on the map: who holds a system, its NPC kills in the last ESI hour,
  raidable skyhook windows, and how active the systems within a few gate jumps are.

  Pure reads over the in-memory data the fetchers keep. Every ESI response covers all of New
  Eden, so one set of fetchers serves every map of the instance.
  """

  alias WandererApp.NearbyActivity.{
    Graph,
    KillsFetcher,
    Planets,
    PricesFetcher,
    SkyhookLedger,
    SkyhooksFetcher,
    SovereigntyFetcher
  }

  @max_summary_systems 100
  @surplus_share 0.5
  @k_space_classes [7, 8, 9]

  @spec enabled?() :: boolean()
  def enabled?, do: WandererApp.Env.nearby_activity_enabled?()

  @doc "Fetchers to supervise; none while the feature is off."
  @spec children() :: [module()]
  def children do
    if enabled?(),
      do: [KillsFetcher, SkyhooksFetcher, SovereigntyFetcher, PricesFetcher],
      else: []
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

  @spec pocket(integer() | nil, integer()) :: map()
  def pocket(solar_system_id, radius) do
    data =
      Map.merge(snapshot(), %{ledger: SkyhooksFetcher.ledger(), prices: PricesFetcher.prices()})

    rows =
      if k_space?(solar_system_id) do
        solar_system_id
        |> Graph.within(radius)
        |> Enum.flat_map(fn {id, jumps} -> List.wrap(pocket_row(id, jumps, data)) end)
        |> Enum.sort_by(&{&1.jumps, &1.solar_system_name})
      else
        []
      end

    %{enabled: true, meta: meta(data), origin: solar_system_id, rows: rows}
  end

  defp pocket_row(solar_system_id, jumps, data) do
    with {:ok, %{system_class: system_class} = info} when system_class in @k_space_classes <-
           WandererApp.CachedInfo.get_system_static_info(solar_system_id) do
      pvp = KillsFetcher.pvp(data.hours, solar_system_id) || %{ship: 0, pod: 0}

      %{
        solar_system_id: solar_system_id,
        solar_system_name: info.solar_system_name,
        region_name: info.region_name,
        security: info.security,
        jumps: jumps,
        sovereignty: Map.get(data.holders, solar_system_id),
        npc_kills: KillsFetcher.npc(data.hours, solar_system_id),
        ship_kills: pvp.ship,
        pod_kills: pvp.pod,
        skyhooks:
          data
          |> skyhooks(solar_system_id)
          |> Enum.map(&pocket_skyhook(&1, info.solar_system_name, data))
      }
    else
      _ -> nil
    end
  end

  defp pocket_skyhook(skyhook, system_name, data) do
    planet = Planets.get(skyhook.planet_id)

    {value_estimate, value_lower_bound} =
      skyhook_value(planet, skyhook.planet_id, data.ledger, data.prices, data.now)

    %{
      planet_id: skyhook.planet_id,
      planet_name: Planets.name(skyhook.planet_id, system_name),
      reagent_type_id: planet && planet.reagent_type_id,
      start: skyhook.start,
      end: skyhook.end,
      value_estimate: value_estimate,
      value_lower_bound: value_lower_bound
    }
  end

  @doc """
  ISK in the surplus bay and whether that is only a lower bound.

  Half of a planet's hourly output goes to the surplus bay, which fills until it is raided or
  full. Without a raid seen on the planet the time counts from the start of tracking, so the real
  content can only be higher, unless the bay is already full.
  """
  @spec skyhook_value(
          Planets.planet() | nil,
          integer(),
          SkyhookLedger.t(),
          %{integer() => number()},
          DateTime.t()
        ) :: {non_neg_integer() | nil, boolean()}
  def skyhook_value(
        %{amount_per_cycle: amount, unsecured_capacity: capacity, reagent_type_id: type_id},
        planet_id,
        ledger,
        prices,
        now
      ) do
    with price when is_number(price) <- Map.get(prices, type_id),
         {reference, kind} <- SkyhookLedger.reference(ledger, planet_id) do
      hours = max(DateTime.diff(now, reference, :second), 0) / 3600
      units = min(@surplus_share * amount * hours, capacity)
      {round(units * price), kind == :lower_bound and units < capacity}
    else
      _ -> {nil, false}
    end
  end

  def skyhook_value(_planet, _planet_id, _ledger, _prices, _now), do: {nil, false}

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
