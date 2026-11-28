import { mergeSystems, nearbyActivityStore } from './store';
import { NEARBY_ACTIVITY_SETTINGS_KEY } from './helpers';
import { NearbyActivitySummaryReply, NearbyActivitySystemSummary } from '@/hooks/Mapper/types/nearbyActivity';

const summary = (lastHour: number): NearbyActivitySystemSummary => ({
  sovereignty: { alliance_id: 1354830081, ticker: 'CONDI', name: 'Goonswarm Federation' },
  npc_kills: { last_hour: lastHour, prev_hour: 40 },
  skyhooks: [{ planet_id: 40300501, start: '2026-11-28T11:12:41Z', end: '2026-11-28T13:12:41Z' }],
  nearby: { radius: 5, active_systems: 3, max_npc_kills: 412, skyhooks: 2 },
});

const meta = {
  kills_published_at: '2026-11-28T12:41:25Z',
  kills_hours: 7,
  skyhooks_fetched_at: '2026-11-28T13:12:30Z',
  skyhooks_stale: false,
};

const reply = (systems: Record<string, NearbyActivitySystemSummary>): NearbyActivitySummaryReply => ({
  enabled: true,
  meta,
  systems,
});

beforeEach(() => {
  localStorage.clear();
  nearbyActivityStore.reset();
});

describe('mergeSystems', () => {
  it('keeps the previous object for unchanged systems', () => {
    const previous = { '1': summary(12), '2': summary(30) };
    const merged = mergeSystems(previous, { '1': summary(12), '2': summary(31) });

    expect(merged['1']).toBe(previous['1']);
    expect(merged['2']).not.toBe(previous['2']);
  });

  it('returns the previous record itself when nothing changed', () => {
    const previous = { '1': summary(12) };
    expect(mergeSystems(previous, { '1': summary(12) })).toBe(previous);
  });

  it('drops systems no longer on the map', () => {
    const previous = { '1': summary(12), '2': summary(30) };
    const merged = mergeSystems(previous, { '1': summary(12) });

    expect(Object.keys(merged)).toEqual(['1']);
    expect(merged['1']).toBe(previous['1']);
  });
});

describe('nearbyActivityStore', () => {
  it('keeps per-system snapshots stable across identical polls and does not notify', () => {
    nearbyActivityStore.applySummary(reply({ '1': summary(12), '2': summary(30) }));
    const first = nearbyActivityStore.getState();

    const listener = jest.fn();
    const unsubscribe = nearbyActivityStore.subscribe(listener);
    nearbyActivityStore.applySummary(reply({ '1': summary(12), '2': summary(30) }));
    unsubscribe();

    expect(listener).not.toHaveBeenCalled();
    expect(nearbyActivityStore.getState().systems['1']).toBe(first.systems['1']);
  });

  it('replaces only the changed system on a poll with new data', () => {
    nearbyActivityStore.applySummary(reply({ '1': summary(12), '2': summary(30) }));
    const first = nearbyActivityStore.getState().systems;

    nearbyActivityStore.applySummary(reply({ '1': summary(12), '2': summary(55) }));
    const second = nearbyActivityStore.getState().systems;

    expect(second['1']).toBe(first['1']);
    expect(second['2']).not.toBe(first['2']);
    expect(second['2'].npc_kills?.last_hour).toBe(55);
  });

  it('marks the feature disabled and clears data on enabled: false', () => {
    nearbyActivityStore.applySummary(reply({ '1': summary(12) }));
    nearbyActivityStore.applySummary({ enabled: false });

    expect(nearbyActivityStore.getState()).toMatchObject({ enabled: false, systems: {}, meta: null });
  });

  it('persists settings in localStorage and normalizes them', () => {
    nearbyActivityStore.updateSettings({ radius: 3, npcThreshold: 5000 });

    expect(nearbyActivityStore.getState().settings).toMatchObject({ radius: 3, npcThreshold: 1000 });
    expect(JSON.parse(localStorage.getItem(NEARBY_ACTIVITY_SETTINGS_KEY) ?? '{}')).toMatchObject({
      radius: 3,
      npcThreshold: 1000,
    });

    nearbyActivityStore.reset();
    expect(nearbyActivityStore.getState().settings.radius).toBe(3);
  });
});
