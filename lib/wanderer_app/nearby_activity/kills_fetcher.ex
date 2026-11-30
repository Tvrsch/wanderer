defmodule WandererApp.NearbyActivity.KillsFetcher do
  @moduledoc """
  NPC, ship and pod kills per k-space system, one entry per hour CCP published.

  `/universe/system_kills` only covers the last published hour, so the last day is built up an hour
  at a time in memory. Each hour is named by the response's `Last-Modified`, not by when it was
  read, so reading the same hour twice replaces it instead of counting it twice. A system missing
  from an hour had no kills in it.

  Adapted from `lib/wanderer_app/server/system_kills_fetcher.ex` of z4nr34l/wanderer (MIT), with
  its database table replaced by memory and an optional file snapshot.
  """

  use GenServer

  require Logger

  alias WandererApp.NearbyActivity.EsiClient

  @cache_key :nearby_activity_kills
  @snapshot_file "nearby_activity_kills.bin"
  @max_hours 25
  @history_hours 24
  @keep_seconds 25 * 3600
  # the previous stored hour counts for a trend only if it is the hour right before the latest
  @max_trend_gap_seconds 90 * 60
  @retry :timer.minutes(5)
  @default_refresh :timer.minutes(10)
  @min_refresh :timer.minutes(1)
  @max_refresh :timer.minutes(65)
  @expires_margin_seconds 15

  @type hour :: %{
          hour: DateTime.t(),
          npc: %{integer() => pos_integer()},
          ship: %{integer() => pos_integer()},
          pod: %{integer() => pos_integer()}
        }

  def start_link(opts \\ []) do
    GenServer.start(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @spec npc(integer()) ::
          %{
            last_hour: non_neg_integer(),
            prev_hour: non_neg_integer() | nil,
            history: [non_neg_integer()],
            hours: non_neg_integer()
          }
          | nil
  def npc(solar_system_id), do: npc(hours(), solar_system_id)

  @spec pvp(integer()) :: %{ship: non_neg_integer(), pod: non_neg_integer()} | nil
  def pvp(solar_system_id), do: pvp(hours(), solar_system_id)

  @spec meta() :: %{
          published_at: DateTime.t() | nil,
          hours: non_neg_integer(),
          fetched_at: DateTime.t() | nil
        }
  def meta do
    case WandererApp.Cache.get(@cache_key) do
      %{hours: hours, fetched_at: fetched_at} ->
        %{
          published_at: hours |> List.first() |> then(&(&1 && &1.hour)),
          hours: length(hours),
          fetched_at: fetched_at
        }

      _ ->
        %{published_at: nil, hours: 0, fetched_at: nil}
    end
  end

  @doc "The stored hours, newest first. One cache read for callers that look up many systems."
  @spec hours() :: [hour()]
  def hours do
    case WandererApp.Cache.get(@cache_key) do
      %{hours: hours} when is_list(hours) -> hours
      _ -> []
    end
  end

  @doc false
  def npc([], _solar_system_id), do: nil

  def npc([latest | older] = hours, solar_system_id) do
    history = hours |> Enum.take(@history_hours) |> Enum.reverse()

    prev_hour =
      case older do
        [previous | _] ->
          if DateTime.diff(latest.hour, previous.hour) <= @max_trend_gap_seconds,
            do: Map.get(previous.npc, solar_system_id, 0)

        [] ->
          nil
      end

    %{
      last_hour: Map.get(latest.npc, solar_system_id, 0),
      prev_hour: prev_hour,
      history: Enum.map(history, &Map.get(&1.npc, solar_system_id, 0)),
      hours: length(history)
    }
  end

  @doc false
  def pvp([], _solar_system_id), do: nil

  def pvp([latest | _], solar_system_id),
    do: %{
      ship: Map.get(latest.ship, solar_system_id, 0),
      pod: Map.get(latest.pod, solar_system_id, 0)
    }

  @doc false
  def parse_body(body) when is_list(body) do
    %{
      npc: by_system(body, "npc_kills"),
      ship: by_system(body, "ship_kills"),
      pod: by_system(body, "pod_kills")
    }
  end

  defp by_system(body, field) do
    Enum.reduce(body, %{}, fn
      %{"system_id" => system_id} = row, acc when is_integer(system_id) ->
        case Map.get(row, field) do
          count when is_integer(count) and count > 0 -> Map.put(acc, system_id, count)
          _ -> acc
        end

      _row, acc ->
        acc
    end)
  end

  @doc """
  Adds an hour to the stored list: replaces the newest entry when it is the same hour, otherwise
  prepends. Drops entries older than 25 hours and keeps at most 25. Returns `{hours, new_hour?}`.
  """
  def store_hour(hours, %{hour: hour} = entry, now) do
    {hours, new?} =
      case hours do
        [%{hour: ^hour} | rest] -> {[entry | rest], false}
        _ -> {[entry | hours], true}
      end

    {hours |> Enum.sort_by(& &1.hour, {:desc, DateTime}) |> trim(now), new?}
  end

  defp trim(hours, now) do
    cutoff = DateTime.add(now, -@keep_seconds, :second)

    hours
    |> Enum.filter(&(DateTime.compare(&1.hour, cutoff) != :lt))
    |> Enum.take(@max_hours)
  end

  @doc false
  def next_refresh(nil, _now), do: @default_refresh

  def next_refresh(expires, now) do
    (DateTime.diff(expires, now, :millisecond) + @expires_margin_seconds * 1000)
    |> max(@min_refresh)
    |> min(@max_refresh)
  end

  @impl true
  def init(opts) do
    state = %{
      hours: [],
      fetched_at: nil,
      fetch: Keyword.get(opts, :fetch, &EsiClient.system_kills/0),
      data_dir: Keyword.get_lazy(opts, :data_dir, &WandererApp.Env.nearby_activity_data_dir/0)
    }

    {:ok, state, {:continue, :start}}
  end

  @impl true
  def handle_continue(:start, state) do
    state = %{state | hours: load_snapshot(state.data_dir, DateTime.utc_now())}
    publish(state)
    send(self(), :fetch)
    {:noreply, state}
  end

  @impl true
  def handle_info(:fetch, state) do
    now = DateTime.utc_now()

    case fetch_hour(state.fetch) do
      {:ok, entry, expires} ->
        {hours, new?} = store_hour(state.hours, entry, now)
        state = %{state | hours: hours, fetched_at: now}
        publish(state)
        if new?, do: save_snapshot(state.data_dir, hours)
        Process.send_after(self(), :fetch, next_refresh(expires, now))
        {:noreply, state}

      {:error, reason} ->
        Logger.warning("[NearbyActivity] system kills fetch failed: #{inspect(reason)}")
        Process.send_after(self(), :fetch, @retry)
        {:noreply, state}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp fetch_hour(fetch) do
    case fetch.() do
      {:ok, %{body: body, last_modified: %DateTime{} = hour, expires: expires}}
      when is_list(body) ->
        {:ok, body |> parse_body() |> Map.put(:hour, hour), expires}

      {:ok, %{last_modified: nil}} ->
        {:error, :no_last_modified}

      {:ok, %{body: body}} ->
        {:error, {:unexpected_body, body}}

      {:error, reason} ->
        {:error, reason}
    end
  rescue
    error -> {:error, error}
  end

  defp publish(state),
    do: WandererApp.Cache.insert(@cache_key, %{hours: state.hours, fetched_at: state.fetched_at})

  @doc false
  def load_snapshot(nil, _now), do: []

  def load_snapshot(dir, now) do
    path = Path.join(dir, @snapshot_file)

    with {:ok, binary} <- File.read(path),
         hours when is_list(hours) <- :erlang.binary_to_term(binary, [:safe]),
         true <- Enum.all?(hours, &valid_hour?/1) do
      hours |> Enum.sort_by(& &1.hour, {:desc, DateTime}) |> trim(now)
    else
      {:error, :enoent} ->
        []

      other ->
        Logger.warning("[NearbyActivity] ignoring kills snapshot #{path}: #{inspect(other)}")
        []
    end
  rescue
    error ->
      Logger.warning("[NearbyActivity] ignoring unreadable kills snapshot: #{inspect(error)}")
      []
  end

  defp valid_hour?(%{hour: %DateTime{}, npc: npc, ship: ship, pod: pod})
       when is_map(npc) and is_map(ship) and is_map(pod),
       do: true

  defp valid_hour?(_entry), do: false

  @doc false
  def save_snapshot(nil, _hours), do: :ok

  def save_snapshot(dir, hours) do
    path = Path.join(dir, @snapshot_file)
    temp = path <> ".tmp"

    with :ok <- File.mkdir_p(dir),
         :ok <- File.write(temp, :erlang.term_to_binary(hours)),
         :ok <- File.rename(temp, path) do
      :ok
    else
      {:error, reason} ->
        Logger.warning(
          "[NearbyActivity] could not write kills snapshot #{path}: #{inspect(reason)}"
        )

        :ok
    end
  end
end
