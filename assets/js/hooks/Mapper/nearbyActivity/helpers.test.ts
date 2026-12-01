import {
  formatDuration,
  formatSkyhookCountdown,
  getTrend,
  isKSpace,
  normalizeSettings,
  pickSkyhookWindow,
  DEFAULT_NEARBY_ACTIVITY_SETTINGS,
} from './helpers';

const NOW = Date.parse('2026-11-28T13:00:00Z');
const at = (minutes: number) => new Date(NOW + minutes * 60_000).toISOString();
const skyhookWindow = (planet_id: number, startMin: number, endMin: number) => ({
  planet_id,
  start: at(startMin),
  end: at(endMin),
});

describe('getTrend', () => {
  it('is up above 125% of the previous hour', () => {
    expect(getTrend(126, 100)).toBe('up');
    expect(getTrend(125, 100)).toBeNull();
  });

  it('is down below 75% of the previous hour', () => {
    expect(getTrend(74, 100)).toBe('down');
    expect(getTrend(75, 100)).toBeNull();
  });

  it('is none without a previous hour', () => {
    expect(getTrend(500, null)).toBeNull();
    expect(getTrend(500, undefined)).toBeNull();
  });

  it('treats a rise from zero as up', () => {
    expect(getTrend(3, 0)).toBe('up');
    expect(getTrend(0, 0)).toBeNull();
  });
});

describe('pickSkyhookWindow', () => {
  it('prefers the open window', () => {
    const state = pickSkyhookWindow([skyhookWindow(1, 20, 140), skyhookWindow(2, -73, 47)], NOW);
    expect(state).toEqual({ window: skyhookWindow(2, -73, 47), open: true, msLeft: 47 * 60_000 });
  });

  it('otherwise takes the earliest upcoming window', () => {
    const state = pickSkyhookWindow([skyhookWindow(1, 95, 215), skyhookWindow(2, 80, 200)], NOW);
    expect(state?.window.planet_id).toBe(2);
    expect(state?.open).toBe(false);
    expect(state?.msLeft).toBe(80 * 60_000);
  });

  it('ignores windows that already ended', () => {
    expect(pickSkyhookWindow([skyhookWindow(1, -130, -10)], NOW)).toBeNull();
    expect(pickSkyhookWindow([], NOW)).toBeNull();
    expect(pickSkyhookWindow(undefined, NOW)).toBeNull();
  });
});

describe('countdown formatting', () => {
  it('formats minutes and hours', () => {
    expect(formatDuration(47 * 60_000)).toBe('47m');
    expect(formatDuration(80 * 60_000)).toBe('1h20m');
    expect(formatDuration(120 * 60_000)).toBe('2h');
    expect(formatDuration(30_000)).toBe('<1m');
    expect(formatDuration(-5)).toBe('<1m');
  });

  it('shows time left for an open window and time to start for an upcoming one', () => {
    expect(formatSkyhookCountdown({ window: skyhookWindow(1, -73, 47), open: true, msLeft: 47 * 60_000 })).toBe('47m');
    expect(formatSkyhookCountdown({ window: skyhookWindow(1, 80, 200), open: false, msLeft: 80 * 60_000 })).toBe(
      'in 1h20m',
    );
  });
});

describe('isKSpace', () => {
  it('is highsec, lowsec and nullsec only', () => {
    expect([7, 8, 9].map(isKSpace)).toEqual([true, true, true]);
    expect([1, 6, 12, 25, 10100].map(isKSpace)).toEqual([false, false, false, false, false]);
    expect(isKSpace(undefined)).toBe(false);
  });
});

describe('normalizeSettings', () => {
  it('fills defaults and clamps ranges', () => {
    expect(normalizeSettings(null)).toEqual(DEFAULT_NEARBY_ACTIVITY_SETTINGS);
    expect(normalizeSettings({ radius: 40, npcThreshold: 0, target: 'nowhere', showNodeBadge: 'yes' })).toEqual({
      ...DEFAULT_NEARBY_ACTIVITY_SETTINGS,
      radius: 10,
      npcThreshold: 1,
    });
  });

  it('shows the skyhook value unless the browser stored it off', () => {
    expect(normalizeSettings(null).showValue).toBe(true);
    expect(normalizeSettings({ radius: 7 }).showValue).toBe(true);
    expect(normalizeSettings({ radius: 7, showValue: false })).toEqual({
      ...DEFAULT_NEARBY_ACTIVITY_SETTINGS,
      radius: 7,
      showValue: false,
    });
  });
});
