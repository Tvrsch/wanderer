defmodule WandererApp.NearbyActivity.SkyhookLedgerTest do
  use ExUnit.Case, async: true

  alias WandererApp.NearbyActivity.SkyhookLedger

  @planet 40_145_973
  @start ~U[2026-12-01 12:47:26Z]
  @finish ~U[2026-12-01 14:47:26Z]
  @window %{start: @start, end: @finish}

  defp polls(readings) do
    Enum.reduce(readings, SkyhookLedger.new(), fn {listed, time}, ledger ->
      SkyhookLedger.record(ledger, listed, time)
    end)
  end

  test "the first reading starts tracking and records no raid" do
    ledger = polls([{%{@planet => @window}, ~U[2026-12-01 14:11:05Z]}])

    assert ledger.tracking_since == ~U[2026-12-01 14:11:05Z]
    assert ledger.emptied == %{}
    assert SkyhookLedger.reference(ledger, @planet) == {~U[2026-12-01 14:11:05Z], :lower_bound}
  end

  test "later readings do not move the start of tracking" do
    ledger =
      polls([
        {%{@planet => @window}, ~U[2026-12-01 14:11:05Z]},
        {%{@planet => @window}, ~U[2026-12-01 14:16:07Z]}
      ])

    assert ledger.tracking_since == ~U[2026-12-01 14:11:05Z]
  end

  test "a window that leaves the list before its end and stays away was raided" do
    ledger =
      polls([
        {%{@planet => @window}, ~U[2026-12-01 14:21:09Z]},
        {%{}, ~U[2026-12-01 14:27:11Z]},
        {%{}, ~U[2026-12-01 14:32:14Z]}
      ])

    assert ledger.emptied == %{}
    assert %{missed_at: ~U[2026-12-01 14:27:11Z]} = ledger.windows[@planet]

    ledger = SkyhookLedger.record(ledger, %{}, ~U[2026-12-01 14:47:26Z])

    assert ledger.emptied == %{@planet => ~U[2026-12-01 14:27:11Z]}
    assert SkyhookLedger.reference(ledger, @planet) == {~U[2026-12-01 14:27:11Z], :exact}
  end

  test "a window that is gone at or after its end was not raided" do
    ledger =
      polls([
        {%{@planet => @window}, ~U[2026-12-01 14:46:00Z]},
        {%{}, @finish}
      ])

    assert ledger.emptied == %{}
    assert ledger.windows == %{}
  end

  test "a window that comes back with the same start was not raided" do
    ledger =
      polls([
        {%{@planet => @window}, ~U[2026-12-01 14:11:05Z]},
        {%{}, ~U[2026-12-01 14:16:07Z]},
        {%{@planet => @window}, ~U[2026-12-01 14:21:09Z]},
        {%{}, ~U[2026-12-01 14:50:00Z]}
      ])

    assert ledger.emptied == %{}
  end

  test "the latest raid seen replaces the earlier one" do
    next = %{start: ~U[2026-12-04 13:10:00Z], end: ~U[2026-12-04 15:10:00Z]}

    ledger =
      polls([
        {%{@planet => @window}, ~U[2026-12-01 14:21:09Z]},
        {%{}, ~U[2026-12-01 14:27:11Z]},
        {%{}, ~U[2026-12-01 14:50:00Z]},
        {%{@planet => next}, ~U[2026-12-04 13:00:00Z]},
        {%{}, ~U[2026-12-04 13:30:00Z]},
        {%{}, ~U[2026-12-04 15:15:00Z]}
      ])

    assert ledger.emptied == %{@planet => ~U[2026-12-04 13:30:00Z]}
  end

  test "another window of the planet closes a missed one as raided and is tracked itself" do
    other = %{start: ~U[2026-12-01 14:40:00Z], end: ~U[2026-12-01 16:40:00Z]}

    ledger =
      polls([
        {%{@planet => @window}, ~U[2026-12-01 14:21:09Z]},
        {%{}, ~U[2026-12-01 14:27:11Z]},
        {%{@planet => other}, ~U[2026-12-01 14:32:14Z]}
      ])

    assert ledger.emptied == %{@planet => ~U[2026-12-01 14:27:11Z]}
    assert ledger.windows == %{@planet => Map.put(other, :missed_at, nil)}
  end

  test "a long gap between readings keeps the records" do
    raided = 40_037_595

    ledger =
      polls([
        {%{@planet => @window, raided => @window}, ~U[2026-12-01 14:21:09Z]},
        {%{@planet => @window}, ~U[2026-12-01 14:27:11Z]},
        {%{}, ~U[2026-12-01 14:47:30Z]}
      ])

    before_gap = ledger
    ledger = SkyhookLedger.record(ledger, %{}, ~U[2026-12-02 20:47:30Z])

    assert ledger.tracking_since == before_gap.tracking_since
    assert ledger.emptied == %{raided => ~U[2026-12-01 14:27:11Z]}
  end

  test "a window tracked before a gap that ended during it is closed without a raid" do
    ledger =
      polls([
        {%{@planet => @window}, ~U[2026-12-01 14:21:09Z]},
        {%{}, ~U[2026-12-02 20:21:09Z]}
      ])

    assert ledger.emptied == %{}
    assert ledger.windows == %{}
  end

  test "ended windows are not kept" do
    ledger =
      polls([
        {%{@planet => @window}, ~U[2026-12-01 14:21:09Z]},
        {%{}, ~U[2026-12-01 14:27:11Z]},
        {%{}, ~U[2026-12-01 14:50:00Z]}
      ])

    assert ledger.windows == %{}
  end

  test "reference is nil before the first reading" do
    assert SkyhookLedger.reference(SkyhookLedger.new(), @planet) == nil
  end

  test "valid? accepts a ledger and rejects other terms" do
    ledger =
      polls([
        {%{@planet => @window}, ~U[2026-12-01 14:21:09Z]},
        {%{}, ~U[2026-12-01 14:27:11Z]}
      ])

    assert SkyhookLedger.valid?(SkyhookLedger.new())
    assert SkyhookLedger.valid?(ledger)
    refute SkyhookLedger.valid?([])
    refute SkyhookLedger.valid?(%{tracking_since: nil, emptied: [], windows: %{}})
    refute SkyhookLedger.valid?(%{ledger | emptied: %{@planet => "yesterday"}})
    refute SkyhookLedger.valid?(%{ledger | windows: %{@planet => %{start: @start}}})
  end
end
