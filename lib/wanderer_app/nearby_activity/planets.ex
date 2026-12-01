defmodule WandererApp.NearbyActivity.Planets do
  @moduledoc """
  Skyhook planets from the bundled `priv/repo/data/skyhook_planets.json` (generated from the SDE by
  `scripts/generate_skyhook_planets.py`), loaded once into `:persistent_term`.
  """

  require Logger

  @key {__MODULE__, :table}

  @type planet :: %{
          solar_system_id: integer(),
          celestial_index: pos_integer(),
          reagent_type_id: integer(),
          amount_per_cycle: non_neg_integer(),
          unsecured_capacity: non_neg_integer()
        }

  @spec get(integer()) :: planet() | nil
  def get(planet_id), do: Map.get(table(), planet_id)

  @spec name(integer(), String.t()) :: String.t() | nil
  def name(planet_id, system_name) do
    case get(planet_id) do
      %{celestial_index: index} -> "#{system_name} #{roman(index)}"
      nil -> nil
    end
  end

  @doc false
  def roman(number) when is_integer(number) and number > 0 do
    [{10, "X"}, {9, "IX"}, {5, "V"}, {4, "IV"}, {1, "I"}]
    |> Enum.reduce({number, ""}, fn {value, numeral}, {rest, acc} ->
      {rem(rest, value), acc <> String.duplicate(numeral, div(rest, value))}
    end)
    |> elem(1)
  end

  @doc false
  def put_table(table), do: :persistent_term.put(@key, table)

  defp table do
    case :persistent_term.get(@key, nil) do
      nil -> :global.trans({@key, self()}, &load_once/0, [node()])
      table -> table
    end
  end

  # An empty table is stored too: the file ships with the release, so a retry would only repeat the error.
  defp load_once do
    case :persistent_term.get(@key, nil) do
      nil ->
        table = load(path())
        :persistent_term.put(@key, table)
        table

      table ->
        table
    end
  end

  defp path do
    Application.get_env(
      :wanderer_app,
      :nearby_activity_planets_path,
      Path.join(:code.priv_dir(:wanderer_app), "repo/data/skyhook_planets.json")
    )
  end

  @doc false
  def load(path) do
    with {:ok, body} <- File.read(path),
         {:ok, %{} = entries} <- Jason.decode(body) do
      Map.new(entries, fn {planet_id, [system_id, index, type_id, amount, capacity]} ->
        {String.to_integer(planet_id),
         %{
           solar_system_id: system_id,
           celestial_index: index,
           reagent_type_id: type_id,
           amount_per_cycle: amount,
           unsecured_capacity: capacity
         }}
      end)
    else
      error ->
        Logger.error(
          "[NearbyActivity] cannot load skyhook planets from #{path}: #{inspect(error)}"
        )

        %{}
    end
  rescue
    error ->
      Logger.error("[NearbyActivity] cannot load skyhook planets from #{path}: #{inspect(error)}")
      %{}
  end
end
