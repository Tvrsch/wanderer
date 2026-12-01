defmodule WandererApp.NearbyActivity.PricesFetcherTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias WandererApp.NearbyActivity.PricesFetcher

  @body [
    %{"type_id" => 34, "average_price" => 4.02, "adjusted_price" => 3.9},
    %{"type_id" => 81_143, "average_price" => 1747.11, "adjusted_price" => 185.3},
    %{"type_id" => 81_144, "average_price" => 3453.78, "adjusted_price" => 348.64}
  ]

  setup do
    on_exit(fn -> WandererApp.Cache.delete(:nearby_activity_prices) end)
    :ok
  end

  defp start_fetcher(responses) do
    {:ok, agent} = Agent.start_link(fn -> responses end)

    fetch = fn ->
      case Agent.get_and_update(agent, fn
             [last] -> {last, [last]}
             [next | rest] -> {next, rest}
           end) do
        :raise -> raise "boom"
        response -> response
      end
    end

    {:ok, pid} = PricesFetcher.start_link(name: :nearby_activity_prices_test, fetch: fetch)
    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)
    :sys.get_state(pid)
    pid
  end

  test "keeps the average price of the two reagents only" do
    start_fetcher([{:ok, %{body: @body}}])

    assert PricesFetcher.prices() == %{81_143 => 1747.11, 81_144 => 3453.78}
  end

  test "there are no prices before the first successful fetch" do
    assert PricesFetcher.prices() == %{}

    capture_log(fn -> start_fetcher([{:error, :timeout}]) end)

    assert PricesFetcher.prices() == %{}
  end

  test "a failed fetch, an unexpected body and a raise keep the earlier prices" do
    pid =
      start_fetcher([
        {:ok, %{body: @body}},
        {:error, :timeout},
        {:ok, %{body: %{"error" => "nope"}}},
        :raise
      ])

    log =
      capture_log(fn ->
        for _ <- 1..3 do
          send(pid, :fetch)
          :sys.get_state(pid)
          assert PricesFetcher.prices() == %{81_143 => 1747.11, 81_144 => 3453.78}
        end
      end)

    assert Process.alive?(pid)
    assert log =~ "market prices fetch failed"
  end

  test "a reagent row without a numeric average price leaves that reagent without a price" do
    for bad <- [%{"type_id" => 81_144}, %{"type_id" => 81_144, "average_price" => "3453.78"}] do
      assert PricesFetcher.parse_body([%{"type_id" => 81_143, "average_price" => 1747.11}, bad]) ==
               {:ok, %{81_143 => 1747.11}}
    end
  end
end
