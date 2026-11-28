defmodule WandererApp.NearbyActivity.GraphTest do
  use ExUnit.Case, async: false

  alias WandererApp.NearbyActivity.Graph

  #   1 - 2 - 3 - 4 - 5 - 6 - 7 - 8 - 9 - 10 - 11 - 12
  #   |
  #  20 - 21
  @jumps Enum.map(1..11, &%{from_solar_system_id: &1, to_solar_system_id: &1 + 1}) ++
           [
             %{from_solar_system_id: 1, to_solar_system_id: 20},
             %{from_solar_system_id: 21, to_solar_system_id: 20},
             %{from_solar_system_id: 2, to_solar_system_id: 1}
           ]

  setup do
    Graph.put_adjacency(Graph.from_jumps(@jumps))
    on_exit(fn -> :persistent_term.erase({Graph, :adjacency}) end)
    :ok
  end

  test "from_jumps treats rows as undirected and drops duplicates" do
    adjacency = Graph.from_jumps(@jumps)
    assert adjacency[1] == [2, 20]
    assert adjacency[20] == [1, 21]
    assert adjacency[12] == [11]
  end

  test "lists the origin and every system within the radius, by jumps then id" do
    assert Graph.within(1, 2) == [{1, 0}, {2, 1}, {20, 1}, {3, 2}, {21, 2}]
    assert Graph.within(3, 1) == [{3, 0}, {2, 1}, {4, 1}]
  end

  test "clamps the radius to 0..10" do
    assert Graph.within(1, -3) == [{1, 0}]
    assert Graph.within(1, 0) == [{1, 0}]

    far = Graph.within(1, 50)
    assert {11, 10} in far
    refute Enum.any?(far, fn {id, _} -> id == 12 end)
  end

  test "an unknown id or a system without gates is only itself" do
    assert Graph.within(31_000_005, 5) == [{31_000_005, 0}]
  end
end
