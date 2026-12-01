import { CharacterTypeRaw } from '@/hooks/Mapper/types/character.ts';
import { NearbyActivityPocketRow, NearbyActivityPocketSkyhook } from '@/hooks/Mapper/types/nearbyActivity.ts';
import { hourAge, pickSkyhookWindow } from '@/hooks/Mapper/nearbyActivity/helpers.ts';
import {
  activeSort,
  filterRows,
  formatSkyhookValue,
  historyLabel,
  nextSort,
  planetNumeral,
  resolveTarget,
  skyhookValueCell,
  sortRows,
  sparklinePoints,
  VALUE_TOOLTIP,
} from './helpers.ts';

const NOW = Date.parse('2026-11-28T13:00:00Z');
const iso = (offsetMinutes: number) => new Date(NOW + offsetMinutes * 60_000).toISOString();

const row = (
  name: string,
  jumps: number,
  lastHour: number | null,
  extra: Partial<NearbyActivityPocketRow> = {},
): NearbyActivityPocketRow => ({
  solar_system_id: 30_000_000 + name.charCodeAt(0),
  solar_system_name: name,
  region_name: 'Deklein',
  security: '-0.4',
  jumps,
  sovereignty: null,
  npc_kills: lastHour == null ? null : { last_hour: lastHour, prev_hour: null, history: [lastHour], hours: 1 },
  ship_kills: 0,
  pod_kills: 0,
  skyhooks: [],
  ...extra,
});

const skyhook = (
  startMinutes: number,
  endMinutes: number,
  value: number | null = null,
  lowerBound = false,
): NearbyActivityPocketSkyhook => ({
  planet_id: 1,
  planet_name: 'X-7OMU VI',
  reagent_type_id: 81143,
  start: iso(startMinutes),
  end: iso(endMinutes),
  value_estimate: value,
  value_lower_bound: lowerBound,
});

const shownValue = (windows: NearbyActivityPocketSkyhook[]) =>
  skyhookValueCell(pickSkyhookWindow(windows, NOW)?.window);

const character = (eveId: string, solarSystemId: number | null) =>
  ({ eve_id: eveId, location: solarSystemId == null ? null : { solar_system_id: solarSystemId } }) as CharacterTypeRaw;

describe('resolveTarget', () => {
  const base = {
    selectedSystems: [] as string[],
    characters: [character('main', 30004746), character('alt', 30000847), character('wh', 31001916)],
    followingCharacterEveId: null,
    mainCharacterEveId: 'main',
    systemClassOf: (id: number) => ({ 30004746: 9, 30000847: 9, 31001916: 5 })[id],
  };

  it('uses the main character in location mode', () => {
    expect(resolveTarget({ ...base, target: 'location' })).toEqual({ kind: 'system', solarSystemId: 30004746 });
  });

  it('prefers the followed character over the main one', () => {
    expect(resolveTarget({ ...base, target: 'location', followingCharacterEveId: 'alt' })).toEqual({
      kind: 'system',
      solarSystemId: 30000847,
    });
  });

  it('is not k-space for a character in w-space or without a location', () => {
    expect(resolveTarget({ ...base, target: 'location', mainCharacterEveId: 'wh' })).toEqual({ kind: 'not-k-space' });
    expect(resolveTarget({ ...base, target: 'location', characters: [character('main', null)] })).toEqual({
      kind: 'not-k-space',
    });
    expect(resolveTarget({ ...base, target: 'location', mainCharacterEveId: null })).toEqual({ kind: 'not-k-space' });
  });

  it('asks the server when the class of the system is not known on the client', () => {
    expect(resolveTarget({ ...base, target: 'location', characters: [character('main', 30002805)] })).toEqual({
      kind: 'system',
      solarSystemId: 30002805,
    });
  });

  it('uses the first selected system in selected mode', () => {
    expect(resolveTarget({ ...base, target: 'selected', selectedSystems: ['30000847', '30004746'] })).toEqual({
      kind: 'system',
      solarSystemId: 30000847,
    });
    expect(resolveTarget({ ...base, target: 'selected' })).toEqual({ kind: 'nothing-selected' });
    expect(resolveTarget({ ...base, target: 'selected', selectedSystems: ['31001916'] })).toEqual({
      kind: 'not-k-space',
    });
  });
});

describe('sortRows', () => {
  const rows = [
    row('Quiet', 1, 5),
    row('Busy', 3, 412),
    row('Hook', 4, 0, { skyhooks: [skyhook(30, 150)] }),
    row('Medium', 2, 188),
    row('Origin', 0, 12),
    row('Ended', 2, 0, { skyhooks: [skyhook(-150, -30)] }),
  ];

  it('puts skyhook and threshold rows first, then NPC kills, jumps and name', () => {
    expect(sortRows(rows, null, 100, NOW).map(r => r.solar_system_name)).toEqual([
      'Busy',
      'Medium',
      'Hook',
      'Origin',
      'Quiet',
      'Ended',
    ]);
  });

  it('sorts by a column and reverses on the second click', () => {
    const byJumps = nextSort(null, 'jumps');
    expect(byJumps).toEqual({ column: 'jumps', descending: false });
    expect(sortRows(rows, byJumps, 100, NOW).map(r => r.jumps)).toEqual([0, 1, 2, 2, 3, 4]);

    const reversed = nextSort(byJumps, 'jumps');
    expect(reversed).toEqual({ column: 'jumps', descending: true });
    expect(sortRows(rows, reversed, 100, NOW).map(r => r.jumps)).toEqual([4, 3, 2, 2, 1, 0]);

    expect(nextSort(reversed, 'npc')).toEqual({ column: 'npc', descending: false });
  });

  it('sorts open windows before upcoming ones before none', () => {
    const hooks = [
      row('None', 1, 0),
      row('Later', 1, 0, { skyhooks: [skyhook(30, 150)] }),
      row('Open', 1, 0, { skyhooks: [skyhook(-60, 60)] }),
    ];
    expect(sortRows(hooks, nextSort(null, 'skyhook'), 100, NOW).map(r => r.solar_system_name)).toEqual([
      'Open',
      'Later',
      'None',
    ]);
  });

  it('sorts by the value of the shown window, rows without a value lowest, ties by name', () => {
    const valued = [
      row('Rich', 1, 0, { skyhooks: [skyhook(-60, 60, 564_000_000, true)] }),
      row('None', 1, 0),
      row('Twin B', 1, 0, { skyhooks: [skyhook(30, 150, 313_000_000)] }),
      row('Unknown', 1, 0, { skyhooks: [skyhook(30, 150)] }),
      row('Twin A', 1, 0, { skyhooks: [skyhook(30, 150, 313_000_000)] }),
      row('Ended', 1, 0, { skyhooks: [skyhook(-150, -30, 999_000_000)] }),
    ];

    const ascending = nextSort(null, 'value');
    expect(sortRows(valued, ascending, 100, NOW).map(r => r.solar_system_name)).toEqual([
      'Ended',
      'None',
      'Unknown',
      'Twin A',
      'Twin B',
      'Rich',
    ]);

    expect(sortRows(valued, nextSort(ascending, 'value'), 100, NOW).map(r => r.solar_system_name)).toEqual([
      'Rich',
      'Twin A',
      'Twin B',
      'Ended',
      'None',
      'Unknown',
    ]);
  });

  it('drops a sort by value when the column is hidden and keeps any other sort', () => {
    const byValue = nextSort(null, 'value');
    const byJumps = nextSort(null, 'jumps');

    expect(activeSort(byValue, true)).toBe(byValue);
    expect(activeSort(byValue, false)).toBeNull();
    expect(activeSort(byJumps, false)).toBe(byJumps);
    expect(activeSort(null, false)).toBeNull();
    expect(sortRows(rows, activeSort(byValue, false), 100, NOW)).toEqual(sortRows(rows, null, 100, NOW));
  });
});

describe('skyhook value', () => {
  it('formats ISK in K, M and B', () => {
    const cases: [number, string][] = [
      [0, '0'],
      [999, '0'],
      [1_000, '1K'],
      [51_400, '51K'],
      [999_499, '999K'],
      [999_500, '1M'],
      [467_400_000, '467M'],
      [999_499_999, '999M'],
      [999_500_000, '1.0B'],
      [1_234_000_000, '1.2B'],
    ];

    for (const [isk, text] of cases) expect(formatSkyhookValue(isk)).toBe(text);
  });

  it('shows an exact value plainly and a lower bound with ≥, each with its tooltip', () => {
    expect(skyhookValueCell(skyhook(-60, 60, 467_400_000))).toEqual({
      isk: 467_400_000,
      text: '467M',
      tooltip: 'Estimated from the last raid seen on this skyhook',
    });
    expect(skyhookValueCell(skyhook(-60, 60, 432_640_344, true))).toEqual({
      isk: 432_640_344,
      text: '≥433M',
      tooltip: 'At least this much: no raid on this skyhook has been seen since tracking began',
    });
    expect(VALUE_TOOLTIP.exact).not.toBe(VALUE_TOOLTIP.lowerBound);
  });

  it('has no cell without a shown window or without an estimate', () => {
    expect(shownValue([])).toBeNull();
    expect(shownValue([skyhook(-60, 60)])).toBeNull();
    expect(skyhookValueCell(undefined)).toBeNull();
  });

  it('belongs to the window the Skyhook cell shows', () => {
    expect(shownValue([skyhook(-150, -30, 900_000_000), skyhook(30, 150, 120_000_000)])?.text).toBe('120M');
    expect(shownValue([skyhook(30, 150, 120_000_000), skyhook(-60, 60, 340_000_000, true)])?.text).toBe('≥340M');
  });
});

describe('filterRows', () => {
  const rows = [
    row('Kills', 1, 3),
    row('Zero', 1, 0),
    row('NoData', 1, null),
    row('Hook', 1, 0, { skyhooks: [skyhook(10, 130)] }),
    row('Ended', 1, 0, { skyhooks: [skyhook(-130, -10)] }),
  ];

  it('keeps every row when off', () => {
    expect(filterRows(rows, false, NOW)).toHaveLength(5);
  });

  it('keeps only rows with NPC kills or a future skyhook window when on', () => {
    expect(filterRows(rows, true, NOW).map(r => r.solar_system_name)).toEqual(['Kills', 'Hook']);
  });
});

describe('sparkline', () => {
  it('draws nothing for an empty history', () => {
    expect(sparklinePoints([], 60, 14)).toBe('');
  });

  it('draws a flat line for one value', () => {
    expect(sparklinePoints([7], 60, 14)).toBe('0,0 60,0');
    expect(sparklinePoints([0], 60, 14)).toBe('0,14 60,14');
  });

  it('scales 24 values to the box without NaN', () => {
    const values = Array.from({ length: 24 }, (_, i) => i * 10);
    const points = sparklinePoints(values, 60, 14).split(' ');
    expect(points).toHaveLength(24);
    expect(points[0]).toBe('0,14');
    expect(points[23]).toBe('60,0');
    expect(points.join(' ')).not.toContain('NaN');
  });

  it('says how many hours are covered', () => {
    expect(historyLabel(3)).toBe('3 of 24 hours');
    expect(historyLabel(24)).toBe('24 hours');
  });
});

describe('labels', () => {
  it('takes the numeral of a planet name', () => {
    expect(planetNumeral('X-7OMU VI')).toBe('VI');
    expect(planetNumeral(null)).toBe('?');
  });

  it('formats the age of the NPC hour and tolerates a missing one', () => {
    expect(hourAge(iso(-36), NOW)).toMatch(/^hour ended .+ \(36m ago\)$/);
    expect(hourAge(null, NOW)).toBeNull();
    expect(hourAge('not a date', NOW)).toBeNull();
  });
});
