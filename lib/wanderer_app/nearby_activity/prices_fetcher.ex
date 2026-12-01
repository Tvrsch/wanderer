defmodule WandererApp.NearbyActivity.PricesFetcher do
  @moduledoc """
  Average prices of the two skyhook reagents, from `/markets/prices`, refreshed hourly.
  """

  use GenServer

  require Logger

  alias WandererApp.NearbyActivity.EsiClient

  @cache_key :nearby_activity_prices
  @magmatic_gas 81_143
  @superionic_ice 81_144
  @refresh :timer.hours(1)
  @retry :timer.minutes(5)

  def start_link(opts \\ []) do
    GenServer.start(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc "Price by reagent type id; a type without a known price has no entry."
  @spec prices() :: %{integer() => number()}
  def prices, do: WandererApp.Cache.get(@cache_key) || %{}

  @doc false
  def parse_body(body) when is_list(body) do
    body
    |> Enum.flat_map(fn
      %{"type_id" => type_id, "average_price" => price}
      when type_id in [@magmatic_gas, @superionic_ice] and is_number(price) ->
        [{type_id, price}]

      _ ->
        []
    end)
    |> Map.new()
    |> then(&{:ok, &1})
  end

  def parse_body(_body), do: {:error, :unexpected_body}

  @impl true
  def init(opts) do
    send(self(), :fetch)
    {:ok, %{fetch: Keyword.get(opts, :fetch, &EsiClient.market_prices/0)}}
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
      {:ok, prices} ->
        WandererApp.Cache.insert(@cache_key, prices)
        Process.send_after(self(), :fetch, @refresh)

      {:error, reason} ->
        Logger.warning("[NearbyActivity] market prices fetch failed: #{inspect(reason)}")
        Process.send_after(self(), :fetch, @retry)
    end

    {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}
end
