defmodule WandererApp.NearbyActivity.SkyhooksFetcher do
  @moduledoc """
  Orbital skyhooks whose theft window is open now or opens soon, from `/skyhooks/raidable`.

  Each success replaces the whole set: ESI drops an entry once its window has passed. The stored
  copy can be up to five minutes old, so readers drop windows that have already ended.
  """

  use GenServer

  require Logger

  alias WandererApp.NearbyActivity.EsiClient

  @cache_key :nearby_activity_skyhooks
  @refresh :timer.minutes(5)
  @retry :timer.seconds(60)
  @stale_seconds 10 * 60

  @type skyhook :: %{planet_id: integer(), start: DateTime.t(), end: DateTime.t()}

  def start_link(opts \\ []) do
    GenServer.start(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @spec for_system(integer()) :: [skyhook()]
  def for_system(solar_system_id),
    do: for_system(by_system(), solar_system_id, DateTime.utc_now())

  @spec meta() :: %{fetched_at: DateTime.t() | nil, stale: boolean()}
  def meta do
    fetched_at = state() |> Map.get(:fetched_at)
    %{fetched_at: fetched_at, stale: stale?(fetched_at, DateTime.utc_now())}
  end

  @spec stale?() :: boolean()
  def stale?, do: stale?(Map.get(state(), :fetched_at), DateTime.utc_now())

  @doc "Skyhooks by system id. One cache read for callers that look up many systems."
  @spec by_system() :: %{integer() => [skyhook()]}
  def by_system, do: Map.get(state(), :by_system, %{})

  @doc false
  def for_system(by_system, solar_system_id, now) do
    by_system
    |> Map.get(solar_system_id, [])
    |> Enum.filter(&(DateTime.compare(&1.end, now) == :gt))
  end

  @doc false
  def stale?(nil, _now), do: true
  def stale?(fetched_at, now), do: DateTime.diff(now, fetched_at) > @stale_seconds

  @doc false
  def parse_body(%{"skyhooks" => skyhooks}) when is_list(skyhooks) do
    skyhooks
    |> Enum.flat_map(fn
      %{
        "planet_id" => planet_id,
        "solar_system_id" => solar_system_id,
        "theft_vulnerability" => %{"start" => start, "end" => finish}
      }
      when is_integer(planet_id) and is_integer(solar_system_id) ->
        with {:ok, start, _} <- DateTime.from_iso8601(start),
             {:ok, finish, _} <- DateTime.from_iso8601(finish) do
          [{solar_system_id, %{planet_id: planet_id, start: start, end: finish}}]
        else
          _ -> []
        end

      _ ->
        []
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {solar_system_id, windows} ->
      {solar_system_id, Enum.sort_by(windows, & &1.start, DateTime)}
    end)
    |> then(&{:ok, &1})
  end

  def parse_body(body), do: {:error, {:unexpected_body, body}}

  defp state, do: WandererApp.Cache.get(@cache_key) || %{}

  @impl true
  def init(opts) do
    state = %{
      by_system: %{},
      fetched_at: nil,
      last_error: nil,
      fetch: Keyword.get(opts, :fetch, &EsiClient.raidable_skyhooks/0)
    }

    send(self(), :fetch)
    {:ok, state}
  end

  @impl true
  def handle_info(:fetch, state) do
    result =
      try do
        with {:ok, %{body: body}} <- state.fetch.() do
          parse_body(body)
        end
      rescue
        error -> {:error, error}
      end

    case result do
      {:ok, by_system} ->
        state = %{state | by_system: by_system, fetched_at: DateTime.utc_now(), last_error: nil}
        publish(state)
        Process.send_after(self(), :fetch, @refresh)
        {:noreply, state}

      {:error, reason} ->
        Logger.warning("[NearbyActivity] raidable skyhooks fetch failed: #{inspect(reason)}")
        state = %{state | last_error: reason}
        publish(state)
        Process.send_after(self(), :fetch, @retry)
        {:noreply, state}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp publish(state),
    do:
      WandererApp.Cache.insert(
        @cache_key,
        Map.take(state, [:by_system, :fetched_at, :last_error])
      )
end
