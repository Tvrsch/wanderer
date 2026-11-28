defmodule WandererApp.NearbyActivity.SovereigntyFetcherTest do
  use ExUnit.Case, async: false

  alias WandererApp.NearbyActivity.SovereigntyFetcher

  @fixtures Path.expand("fixtures", __DIR__)

  setup do
    on_exit(fn -> WandererApp.Cache.delete(:nearby_activity_sovereignty) end)
    :ok
  end

  defp fixture_body,
    do: @fixtures |> Path.join("sovereignty_systems.json") |> File.read!() |> Jason.decode!()

  defp start_fetcher(lookup) do
    body = fixture_body()

    {:ok, pid} =
      SovereigntyFetcher.start_link(
        name: :nearby_activity_sovereignty_test,
        fetch: fn -> {:ok, %{body: body}} end,
        lookup_alliance: lookup
      )

    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)
    :sys.get_state(pid)
    pid
  end

  test "keeps only alliance claims" do
    assert {:ok, claims} = SovereigntyFetcher.alliance_claims(fixture_body())

    assert map_size(claims) == 9
    assert claims[30_000_433] == 1_354_830_081
    assert claims[30_000_208] == 99_003_581
    refute Map.has_key?(claims, 30_000_001)
    refute Map.has_key?(claims, 30_000_326)
  end

  test "resolves each alliance once across refreshes" do
    test_pid = self()

    pid =
      start_fetcher(fn alliance_id ->
        send(test_pid, {:lookup, alliance_id})
        {:ok, %{"name" => "Alliance #{alliance_id}", "ticker" => "T#{rem(alliance_id, 1000)}"}}
      end)

    send(pid, :fetch)
    :sys.get_state(pid)

    for alliance_id <- [1_354_830_081, 99_003_581, 1_900_696_668] do
      assert_received {:lookup, ^alliance_id}
      refute_received {:lookup, ^alliance_id}
    end

    assert SovereigntyFetcher.holder(30_000_433) == %{
             alliance_id: 1_354_830_081,
             name: "Alliance 1354830081",
             ticker: "T81"
           }

    assert SovereigntyFetcher.holder(30_000_001) == nil
    assert SovereigntyFetcher.holder(30_000_326) == nil
  end

  test "an alliance that fails to resolve keeps its id and is asked for again" do
    test_pid = self()

    pid =
      start_fetcher(fn alliance_id ->
        send(test_pid, {:lookup, alliance_id})
        {:error, :timeout}
      end)

    assert %{alliance_id: 99_003_581, name: nil, ticker: nil} =
             SovereigntyFetcher.holder(30_000_208)

    send(pid, :fetch)
    :sys.get_state(pid)

    assert_received {:lookup, 99_003_581}
    assert_received {:lookup, 99_003_581}
  end
end
