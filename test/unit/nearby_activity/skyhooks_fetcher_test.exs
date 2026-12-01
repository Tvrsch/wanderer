defmodule WandererApp.NearbyActivity.SkyhooksFetcherTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias WandererApp.NearbyActivity.{SkyhookLedger, SkyhooksFetcher}

  @fixtures Path.expand("fixtures", __DIR__)
  @two_windows 30_000_889

  setup do
    on_exit(fn -> WandererApp.Cache.delete(:nearby_activity_skyhooks) end)
    :ok
  end

  defp fixture_body,
    do: @fixtures |> Path.join("skyhooks_raidable.json") |> File.read!() |> Jason.decode!()

  defp window(planet_id, solar_system_id, start, finish) do
    %{
      "planet_id" => planet_id,
      "solar_system_id" => solar_system_id,
      "theft_vulnerability" => %{
        "start" => DateTime.to_iso8601(start),
        "end" => DateTime.to_iso8601(finish)
      }
    }
  end

  defp start_fetcher(responses, opts \\ []) do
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

    {:ok, pid} =
      SkyhooksFetcher.start_link([name: :nearby_activity_skyhooks_test, fetch: fetch] ++ opts)

    on_exit(fn -> if Process.alive?(pid), do: GenServer.stop(pid) end)
    :sys.get_state(pid)
    pid
  end

  defp poll(pid) do
    send(pid, :fetch)
    :sys.get_state(pid)
  end

  defp listing(windows, last_modified),
    do: {:ok, %{body: %{"skyhooks" => windows}, last_modified: last_modified}}

  test "parse_body groups windows by system, sorted by start" do
    assert {:ok, by_system} = SkyhooksFetcher.parse_body(fixture_body())

    assert [first, second] = by_system[@two_windows]
    assert first.planet_id == 40_056_828
    assert first.start == ~U[2026-11-28 13:50:21Z]
    assert first.end == ~U[2026-11-28 15:50:21Z]
    assert second.planet_id == 40_056_757
    assert by_system |> Map.values() |> List.flatten() |> length() == 12
  end

  test "parse_body rejects an unexpected body" do
    assert {:error, {:unexpected_body, []}} = SkyhooksFetcher.parse_body([])
  end

  test "readers drop windows that have ended" do
    {:ok, by_system} = SkyhooksFetcher.parse_body(fixture_body())

    assert [%{planet_id: 40_056_757}] =
             SkyhooksFetcher.for_system(by_system, @two_windows, ~U[2026-11-28 16:00:00Z])

    assert length(SkyhooksFetcher.for_system(by_system, @two_windows, ~U[2026-11-28 15:00:00Z])) ==
             2

    assert SkyhooksFetcher.for_system(by_system, 1, ~U[2026-11-28 15:00:00Z]) == []
  end

  test "each success replaces the whole set" do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    later = DateTime.add(now, 3600)

    pid =
      start_fetcher([
        {:ok, %{body: %{"skyhooks" => [window(1, 10, now, later), window(2, 20, now, later)]}}},
        {:ok, %{body: %{"skyhooks" => [window(3, 30, now, later)]}}}
      ])

    assert [%{planet_id: 1}] = SkyhooksFetcher.for_system(10)

    send(pid, :fetch)
    :sys.get_state(pid)

    assert SkyhooksFetcher.for_system(10) == []
    assert SkyhooksFetcher.for_system(20) == []
    assert [%{planet_id: 3}] = SkyhooksFetcher.for_system(30)
  end

  test "keeps the previous data on error" do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    pid =
      start_fetcher([
        {:ok, %{body: %{"skyhooks" => [window(1, 10, now, DateTime.add(now, 3600))]}}},
        {:error, :timeout}
      ])

    %{fetched_at: fetched_at} = SkyhooksFetcher.meta()
    send(pid, :fetch)
    :sys.get_state(pid)

    assert Process.alive?(pid)
    assert [%{planet_id: 1}] = SkyhooksFetcher.for_system(10)
    assert %{fetched_at: ^fetched_at, stale: false} = SkyhooksFetcher.meta()
  end

  test "stale? is true without data or when the data is over 10 minutes old" do
    now = ~U[2026-11-28 15:00:00Z]
    assert SkyhooksFetcher.stale?(nil, now)
    assert SkyhooksFetcher.stale?(~U[2026-11-28 14:49:00Z], now)
    refute SkyhooksFetcher.stale?(~U[2026-11-28 14:55:00Z], now)
    assert SkyhooksFetcher.stale?()
  end

  describe "ledger" do
    @start ~U[2026-12-01 12:47:26Z]
    @finish ~U[2026-12-01 14:47:26Z]

    test "the first complete poll starts tracking at its Last-Modified" do
      start_fetcher([listing([window(1, 10, @start, @finish)], ~U[2026-12-01 14:11:05Z])])

      assert %{tracking_since: ~U[2026-12-01 14:11:05Z], emptied: emptied} =
               SkyhooksFetcher.ledger()

      assert emptied == %{}
    end

    test "failed polls leave the ledger alone and the next good poll still sees the raid" do
      both = [window(1, 10, @start, @finish), window(2, 20, @start, @finish)]

      pid =
        start_fetcher([
          listing(both, ~U[2026-12-01 14:11:05Z]),
          {:error, :timeout},
          {:ok, %{body: []}},
          :raise,
          listing(both, ~U[2026-12-01 14:21:09Z]),
          {:error, :timeout},
          listing([window(2, 20, @start, @finish)], ~U[2026-12-01 14:32:14Z]),
          listing([window(3, 30, @finish, DateTime.add(@finish, 7200))], @finish)
        ])

      ledger = SkyhooksFetcher.ledger()

      capture_log(fn ->
        for _ <- 1..3 do
          poll(pid)
          assert SkyhooksFetcher.ledger() == ledger
        end

        poll(pid)
        assert SkyhooksFetcher.ledger() == ledger
        poll(pid)
        assert SkyhooksFetcher.ledger() == ledger
      end)

      poll(pid)
      poll(pid)

      assert SkyhooksFetcher.ledger().emptied == %{1 => ~U[2026-12-01 14:32:14Z]}
    end

    test "an empty list and a list with an unreadable entry do not count as polls" do
      listed = [window(1, 10, @start, @finish), window(2, 20, @start, @finish)]
      broken = [window(2, 20, @start, @finish), %{"planet_id" => 1, "solar_system_id" => 10}]

      pid =
        start_fetcher([
          listing(listed, ~U[2026-12-01 14:11:05Z]),
          listing([], ~U[2026-12-01 14:16:07Z]),
          listing(broken, ~U[2026-12-01 14:21:09Z]),
          listing([window(3, 30, @finish, DateTime.add(@finish, 7200))], @finish)
        ])

      ledger = SkyhooksFetcher.ledger()

      poll(pid)
      assert SkyhooksFetcher.ledger() == ledger
      assert SkyhooksFetcher.by_system() == %{}

      poll(pid)
      assert SkyhooksFetcher.ledger() == ledger
      assert Map.keys(SkyhooksFetcher.by_system()) == [20]

      poll(pid)
      assert %{emptied: emptied, windows: windows} = SkyhooksFetcher.ledger()
      assert emptied == %{}
      assert Map.keys(windows) == [3]
    end

    test "Last-Modified is the poll time even when the server clock is past the window" do
      finish = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.add(-30)
      start = DateTime.add(finish, -7200)
      seen = DateTime.add(finish, -600)
      missed = DateTime.add(finish, -60)

      pid =
        start_fetcher([
          listing([window(1, 10, start, finish), window(2, 20, start, finish)], seen),
          listing([window(2, 20, start, finish)], missed),
          listing([window(3, 30, start, DateTime.add(finish, 7200))], finish)
        ])

      poll(pid)
      assert %{missed_at: ^missed} = SkyhooksFetcher.ledger().windows[1]

      poll(pid)
      assert SkyhooksFetcher.ledger().emptied == %{1 => missed}
    end

    test "without Last-Modified the server clock is the poll time" do
      before = DateTime.utc_now()
      start = DateTime.add(before, -600)
      finish = DateTime.add(before, 3600)

      pid =
        start_fetcher([
          {:ok,
           %{body: %{"skyhooks" => [window(1, 10, start, finish), window(2, 20, start, finish)]}}},
          {:ok, %{body: %{"skyhooks" => [window(2, 20, start, finish)]}}}
        ])

      %{tracking_since: tracking_since} = SkyhooksFetcher.ledger()
      assert DateTime.compare(tracking_since, before) != :lt

      poll(pid)

      %{missed_at: missed_at} = SkyhooksFetcher.ledger().windows[1]
      assert DateTime.compare(missed_at, tracking_since) != :lt
      assert DateTime.compare(missed_at, DateTime.utc_now()) != :gt
    end

    @tag :tmp_dir
    test "the ledger survives a restart through the data dir", %{tmp_dir: dir} do
      both = [window(1, 10, @start, @finish), window(2, 20, @start, @finish)]
      first = start_fetcher([listing(both, ~U[2026-12-01 14:11:05Z])], data_dir: dir)

      assert File.exists?(Path.join(dir, "nearby_activity_skyhooks.bin"))
      assert SkyhooksFetcher.load_ledger(dir) == SkyhooksFetcher.ledger()

      GenServer.stop(first)
      WandererApp.Cache.delete(:nearby_activity_skyhooks)

      second =
        start_fetcher(
          [
            listing([window(2, 20, @start, @finish)], ~U[2026-12-01 14:27:11Z]),
            listing([window(3, 30, @finish, DateTime.add(@finish, 7200))], @finish)
          ],
          data_dir: dir
        )

      assert %{tracking_since: ~U[2026-12-01 14:11:05Z], windows: windows} =
               SkyhooksFetcher.ledger()

      assert %{missed_at: ~U[2026-12-01 14:27:11Z]} = windows[1]

      poll(second)

      assert %{tracking_since: ~U[2026-12-01 14:11:05Z], emptied: emptied} =
               SkyhooksFetcher.ledger()

      assert emptied == %{1 => ~U[2026-12-01 14:27:11Z]}

      GenServer.stop(second)
      assert SkyhooksFetcher.load_ledger(dir).emptied == emptied
    end

    @tag :tmp_dir
    test "a ledger file that is not a ledger is ignored with one warning", %{tmp_dir: dir} do
      path = Path.join(dir, "nearby_activity_skyhooks.bin")

      for content <- ["not a term", :erlang.term_to_binary(%{hours: []})] do
        File.write!(path, content)

        log =
          capture_log(fn ->
            pid =
              start_fetcher([listing([window(1, 10, @start, @finish)], ~U[2026-12-01 14:11:05Z])],
                data_dir: dir
              )

            assert SkyhooksFetcher.ledger().tracking_since == ~U[2026-12-01 14:11:05Z]
            GenServer.stop(pid)
          end)

        assert length(String.split(log, "ignoring")) == 2
        assert SkyhookLedger.valid?(SkyhooksFetcher.load_ledger(dir))
      end
    end

    @tag :tmp_dir
    test "without a data dir nothing is read or written", %{tmp_dir: dir} do
      File.write!(Path.join(dir, "nearby_activity_skyhooks.bin"), "not a term")
      assert SkyhooksFetcher.load_ledger(nil) == SkyhookLedger.new()

      log =
        capture_log(fn ->
          start_fetcher([listing([window(1, 10, @start, @finish)], ~U[2026-12-01 14:11:05Z])])
        end)

      refute log =~ "skyhook ledger"
      assert SkyhooksFetcher.ledger().tracking_since == ~U[2026-12-01 14:11:05Z]
      assert File.read!(Path.join(dir, "nearby_activity_skyhooks.bin")) == "not a term"
    end

    @tag :tmp_dir
    test "a data dir that cannot be written logs a warning and keeps polling", %{tmp_dir: dir} do
      not_a_dir = Path.join(dir, "file")
      File.write!(not_a_dir, "")

      log =
        capture_log(fn ->
          pid =
            start_fetcher(
              [
                listing([window(1, 10, @start, @finish)], ~U[2026-12-01 14:11:05Z]),
                listing([window(2, 20, @start, @finish)], ~U[2026-12-01 14:16:07Z])
              ],
              data_dir: not_a_dir
            )

          poll(pid)
        end)

      assert log =~ "could not write skyhook ledger"
      assert [%{planet_id: 2}] = SkyhooksFetcher.by_system()[20]
      assert %{missed_at: ~U[2026-12-01 14:16:07Z]} = SkyhooksFetcher.ledger().windows[1]
    end
  end
end
