defmodule WandererApp.NearbyActivity.SovereigntyFetcher do
  @moduledoc """
  Which alliance holds each system, from `/sovereignty/systems`.

  Only alliance claims are kept; faction and unclaimed systems have no entry. Alliance names and
  tickers are looked up once per alliance and reused across refreshes.

  Adapted from the per-system part of `lib/wanderer_app/server/sovereignty_data_fetcher.ex` of
  z4nr34l/wanderer (MIT), with the source switched from `/sovereignty/map` and the region
  majority logic left out.
  """

  use GenServer

  require Logger

  alias WandererApp.NearbyActivity.EsiClient

  @cache_key :nearby_activity_sovereignty
  @refresh :timer.minutes(30)
  @retry :timer.minutes(5)
  @lookup_concurrency 8
  @lookup_timeout :timer.seconds(30)

  @type holder :: %{alliance_id: integer(), name: String.t() | nil, ticker: String.t() | nil}

  def start_link(opts \\ []) do
    GenServer.start(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @spec holder(integer()) :: holder() | nil
  def holder(solar_system_id), do: Map.get(holders(), solar_system_id)

  @doc "Holders by system id. One cache read for callers that look up many systems."
  @spec holders() :: %{integer() => holder()}
  def holders, do: WandererApp.Cache.get(@cache_key) || %{}

  @doc false
  def alliance_claims(%{"solar_systems" => systems}) when is_list(systems) do
    systems
    |> Enum.flat_map(fn
      %{
        "solar_system_id" => solar_system_id,
        "claim" => %{"alliance" => %{"alliance_id" => alliance_id}}
      }
      when is_integer(solar_system_id) and is_integer(alliance_id) ->
        [{solar_system_id, alliance_id}]

      _ ->
        []
    end)
    |> Map.new()
    |> then(&{:ok, &1})
  end

  def alliance_claims(body), do: {:error, {:unexpected_body, body}}

  @doc false
  def build_holders(claims, alliances) do
    Map.new(claims, fn {solar_system_id, alliance_id} ->
      info = Map.get(alliances, alliance_id, %{})

      {solar_system_id,
       %{alliance_id: alliance_id, name: Map.get(info, :name), ticker: Map.get(info, :ticker)}}
    end)
  end

  @impl true
  def init(opts) do
    state = %{
      alliances: %{},
      fetch: Keyword.get(opts, :fetch, &EsiClient.sovereignty_systems/0),
      lookup_alliance: Keyword.get(opts, :lookup_alliance, &WandererApp.Esi.get_alliance_info/1)
    }

    send(self(), :fetch)
    {:ok, state}
  end

  @impl true
  def handle_info(:fetch, state) do
    result =
      try do
        with {:ok, %{body: body}} <- state.fetch.() do
          alliance_claims(body)
        end
      rescue
        error -> {:error, error}
      end

    case result do
      {:ok, claims} ->
        alliances = resolve_new_alliances(claims, state)
        WandererApp.Cache.insert(@cache_key, build_holders(claims, alliances))
        Process.send_after(self(), :fetch, @refresh)
        {:noreply, %{state | alliances: alliances}}

      {:error, reason} ->
        Logger.warning("[NearbyActivity] sovereignty fetch failed: #{inspect(reason)}")
        Process.send_after(self(), :fetch, @retry)
        {:noreply, state}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  # An alliance that fails to resolve stays unknown and is asked for again on the next refresh.
  defp resolve_new_alliances(claims, %{alliances: known, lookup_alliance: lookup}) do
    claims
    |> Map.values()
    |> Enum.uniq()
    |> Enum.reject(&Map.has_key?(known, &1))
    |> Task.async_stream(&{&1, lookup_alliance(lookup, &1)},
      max_concurrency: @lookup_concurrency,
      timeout: @lookup_timeout,
      on_timeout: :kill_task
    )
    |> Enum.reduce(known, fn
      {:ok, {alliance_id, %{} = info}}, acc -> Map.put(acc, alliance_id, info)
      _, acc -> acc
    end)
  end

  defp lookup_alliance(lookup, alliance_id) do
    case lookup.(alliance_id) do
      {:ok, %{"name" => name, "ticker" => ticker}} -> %{name: name, ticker: ticker}
      _ -> nil
    end
  rescue
    _ -> nil
  end
end
