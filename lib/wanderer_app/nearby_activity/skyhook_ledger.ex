defmodule WandererApp.NearbyActivity.SkyhookLedger do
  @moduledoc """
  What consecutive readings of `/skyhooks/raidable` tell about raids.

  ESI does not publish the stock of someone else's skyhook. A raid drops the whole surplus bay, and
  it shows in the list as a window that leaves before its end. The ledger keeps, per planet, when
  that was last seen, and since when the list has been watched, so the surplus can be estimated
  from the planet's output over that time.
  """

  @type window :: %{start: DateTime.t(), end: DateTime.t(), missed_at: DateTime.t() | nil}

  @type t :: %{
          tracking_since: DateTime.t() | nil,
          emptied: %{integer() => DateTime.t()},
          windows: %{integer() => window()}
        }

  @spec new() :: t()
  def new, do: %{tracking_since: nil, emptied: %{}, windows: %{}}

  @doc """
  Applies one reading taken at `time`. `listed` maps a planet id to the window ESI lists for it.

  A window that is missing before its end is remembered as missed, not yet as raided: only when it
  has ended without coming back does the miss become the planet's raid time.
  """
  @spec record(t(), %{integer() => %{start: DateTime.t(), end: DateTime.t()}}, DateTime.t()) ::
          t()
  def record(ledger, listed, time) do
    {missing, emptied} =
      Enum.reduce(ledger.windows, {%{}, ledger.emptied}, fn {planet_id, window}, acc ->
        relisted = Map.get(listed, planet_id)

        if relisted && same_start?(relisted, window) do
          acc
        else
          close_or_keep(acc, planet_id, window, relisted, time)
        end
      end)

    tracked =
      Map.new(listed, fn {planet_id, %{start: start, end: finish}} ->
        {planet_id, %{start: start, end: finish, missed_at: nil}}
      end)

    %{
      tracking_since: ledger.tracking_since || time,
      emptied: emptied,
      windows: Map.merge(missing, tracked)
    }
  end

  defp close_or_keep({missing, emptied}, planet_id, window, relisted, time) do
    open? = DateTime.compare(time, window.end) == :lt
    missed_at = window.missed_at || if(open?, do: time)

    cond do
      open? and is_nil(relisted) ->
        {Map.put(missing, planet_id, %{window | missed_at: missed_at}), emptied}

      missed_at ->
        {missing, Map.put(emptied, planet_id, missed_at)}

      true ->
        {missing, emptied}
    end
  end

  defp same_start?(%{start: left}, %{start: right}), do: DateTime.compare(left, right) == :eq

  @doc """
  The moment the planet's surplus has been building up from: its last raid seen, which makes the
  estimate exact, or the start of tracking, which makes it a lower bound.
  """
  @spec reference(t(), integer()) :: {DateTime.t(), :exact | :lower_bound} | nil
  def reference(%{emptied: emptied, tracking_since: tracking_since}, planet_id) do
    case Map.get(emptied, planet_id) do
      %DateTime{} = emptied_at -> {emptied_at, :exact}
      nil -> tracking_since && {tracking_since, :lower_bound}
    end
  end

  @spec valid?(term()) :: boolean()
  def valid?(%{tracking_since: tracking_since, emptied: emptied, windows: windows})
      when is_map(emptied) and is_map(windows) do
    (is_nil(tracking_since) or is_struct(tracking_since, DateTime)) and
      Enum.all?(emptied, fn {planet_id, at} ->
        is_integer(planet_id) and is_struct(at, DateTime)
      end) and
      Enum.all?(windows, fn {planet_id, window} -> is_integer(planet_id) and window?(window) end)
  end

  def valid?(_term), do: false

  defp window?(%{start: %DateTime{}, end: %DateTime{}, missed_at: missed_at}),
    do: is_nil(missed_at) or is_struct(missed_at, DateTime)

  defp window?(_window), do: false
end
