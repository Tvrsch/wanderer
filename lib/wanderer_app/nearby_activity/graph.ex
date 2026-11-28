defmodule WandererApp.NearbyActivity.Graph do
  @moduledoc """
  Stargate adjacency and a bounded breadth-first search over it.

  Built once from the solar system jumps table and kept in `:persistent_term`; it only changes
  when CCP changes the gate network, which needs a new SDE import and a restart anyway.
  """

  require Logger

  @key {__MODULE__, :adjacency}
  @max_radius 10

  @spec within(integer(), integer()) :: [{integer(), non_neg_integer()}]
  def within(solar_system_id, radius) do
    radius = radius |> max(0) |> min(@max_radius)
    adjacency = adjacency()

    if Map.has_key?(adjacency, solar_system_id) do
      adjacency
      |> bfs([solar_system_id], %{solar_system_id => 0}, 0, radius)
      |> Enum.sort_by(fn {id, jumps} -> {jumps, id} end)
    else
      [{solar_system_id, 0}]
    end
  end

  defp bfs(_adjacency, [], seen, _depth, _radius), do: seen
  defp bfs(_adjacency, _frontier, seen, radius, radius), do: seen

  defp bfs(adjacency, frontier, seen, depth, radius) do
    {next, seen} =
      Enum.reduce(frontier, {[], seen}, fn id, acc ->
        adjacency
        |> Map.get(id, [])
        |> Enum.reduce(acc, fn neighbour, {next, seen} ->
          if Map.has_key?(seen, neighbour),
            do: {next, seen},
            else: {[neighbour | next], Map.put(seen, neighbour, depth + 1)}
        end)
      end)

    bfs(adjacency, next, seen, depth + 1, radius)
  end

  @spec adjacency() :: %{integer() => [integer()]}
  def adjacency do
    case :persistent_term.get(@key, nil) do
      nil -> build()
      adjacency -> adjacency
    end
  end

  @doc false
  def put_adjacency(adjacency), do: :persistent_term.put(@key, adjacency)

  @doc false
  def from_jumps(jumps) do
    jumps
    |> Enum.flat_map(fn %{from_solar_system_id: from, to_solar_system_id: to} ->
      [{from, to}, {to, from}]
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {id, neighbours} -> {id, neighbours |> Enum.uniq() |> Enum.sort()} end)
  end

  # Not stored when empty: a failed or premature read must not pin an empty graph until restart.
  defp build do
    case WandererApp.CachedInfo.get_solar_system_jumps() do
      {:ok, [_ | _] = jumps} ->
        adjacency = from_jumps(jumps)
        put_adjacency(adjacency)
        adjacency

      other ->
        Logger.warning(
          "[NearbyActivity] no stargate data for the graph: #{inspect(other, limit: 3)}"
        )

        %{}
    end
  rescue
    error ->
      Logger.warning("[NearbyActivity] could not build the stargate graph: #{inspect(error)}")
      %{}
  end
end
