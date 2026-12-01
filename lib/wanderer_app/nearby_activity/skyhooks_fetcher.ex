defmodule WandererApp.NearbyActivity.SkyhooksFetcher do
  @moduledoc """
  Orbital skyhooks whose theft window is open now or opens soon, from `/skyhooks/raidable`.

  Each success replaces the whole set: ESI drops an entry once its window has passed. The stored
  copy can be up to five minutes old, so readers drop windows that have already ended.

  Every complete reading also goes into a `SkyhookLedger`, which is saved to the data directory
  when one is configured: raids are only known from what earlier readings listed.
  """

  use GenServer

  require Logger

  alias WandererApp.NearbyActivity.{EsiClient, SkyhookLedger}

  @cache_key :nearby_activity_skyhooks
  @ledger_file "nearby_activity_skyhooks.bin"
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

  @spec ledger() :: SkyhookLedger.t()
  def ledger, do: Map.get(state(), :ledger) || SkyhookLedger.new()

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
    data_dir = Keyword.get_lazy(opts, :data_dir, &WandererApp.Env.nearby_activity_data_dir/0)

    state = %{
      by_system: %{},
      fetched_at: nil,
      last_error: nil,
      ledger: load_ledger(data_dir),
      data_dir: data_dir,
      fetch: Keyword.get(opts, :fetch, &EsiClient.raidable_skyhooks/0)
    }

    send(self(), :fetch)
    {:ok, state}
  end

  @impl true
  def handle_info(:fetch, state) do
    now = DateTime.utc_now()

    case read(state.fetch) do
      {:ok, by_system, complete?, last_modified} ->
        state = %{state | by_system: by_system, fetched_at: now, last_error: nil}
        state = if complete?, do: record(state, last_modified || now), else: state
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

  defp read(fetch) do
    with {:ok, %{body: body} = response} <- fetch.(),
         {:ok, by_system} <- parse_body(body) do
      {:ok, by_system, complete?(body, by_system), Map.get(response, :last_modified)}
    end
  rescue
    error -> {:error, error}
  end

  # An empty or partly unreadable list would make every window it lacks look raided.
  defp complete?(%{"skyhooks" => entries}, by_system) do
    parsed = by_system |> Map.values() |> Enum.map(&length/1) |> Enum.sum()
    parsed > 0 and parsed == length(entries)
  end

  defp record(state, time) do
    listed =
      for {_system, windows} <- state.by_system,
          window <- windows,
          into: %{},
          do: {window.planet_id, window}

    ledger = SkyhookLedger.record(state.ledger, listed, time)
    save_ledger(state.data_dir, ledger)
    %{state | ledger: ledger}
  end

  defp publish(state),
    do:
      WandererApp.Cache.insert(
        @cache_key,
        Map.take(state, [:by_system, :fetched_at, :last_error, :ledger])
      )

  @doc false
  def load_ledger(nil), do: SkyhookLedger.new()

  def load_ledger(dir) do
    path = Path.join(dir, @ledger_file)

    # `:safe` refuses atoms the VM has not met yet, and the ledger's keys are first met when its
    # module is loaded, which a lazily loading VM has not done at this point.
    Code.ensure_loaded(SkyhookLedger)

    with {:ok, binary} <- File.read(path),
         ledger = :erlang.binary_to_term(binary, [:safe]),
         true <- SkyhookLedger.valid?(ledger) do
      ledger
    else
      {:error, :enoent} ->
        SkyhookLedger.new()

      other ->
        Logger.warning("[NearbyActivity] ignoring skyhook ledger #{path}: #{inspect(other)}")
        SkyhookLedger.new()
    end
  rescue
    error ->
      Logger.warning("[NearbyActivity] ignoring unreadable skyhook ledger: #{inspect(error)}")
      SkyhookLedger.new()
  end

  defp save_ledger(nil, _ledger), do: :ok

  defp save_ledger(dir, ledger) do
    path = Path.join(dir, @ledger_file)
    temp = path <> ".tmp"

    with :ok <- File.mkdir_p(dir),
         :ok <- File.write(temp, :erlang.term_to_binary(ledger)),
         :ok <- File.rename(temp, path) do
      :ok
    else
      {:error, reason} ->
        Logger.warning(
          "[NearbyActivity] could not write skyhook ledger #{path}: #{inspect(reason)}"
        )

        :ok
    end
  end
end
