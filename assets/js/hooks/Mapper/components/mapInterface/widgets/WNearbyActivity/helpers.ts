import { isKSpace, pickSkyhookWindow } from '@/hooks/Mapper/nearbyActivity/helpers.ts';
import { CharacterTypeRaw } from '@/hooks/Mapper/types/character.ts';
import {
  NearbyActivityPocketRow,
  NearbyActivityPocketSkyhook,
  NearbyActivityTarget,
} from '@/hooks/Mapper/types/nearbyActivity.ts';

export type ResolvedTarget =
  | { kind: 'system'; solarSystemId: number }
  | { kind: 'not-k-space' }
  | { kind: 'nothing-selected' };

type ResolveTargetInput = {
  target: NearbyActivityTarget;
  selectedSystems: string[];
  characters: CharacterTypeRaw[];
  followingCharacterEveId: string | null;
  mainCharacterEveId: string | null;
  /** undefined when the client has no static info for the system */
  systemClassOf: (solarSystemId: number) => number | undefined;
};

/** A system whose class the client does not know is sent to the server, which answers empty rows for w-space. */
export const resolveTarget = ({
  target,
  selectedSystems,
  characters,
  followingCharacterEveId,
  mainCharacterEveId,
  systemClassOf,
}: ResolveTargetInput): ResolvedTarget => {
  let solarSystemId: number | null = null;

  if (target === 'location') {
    const eveId = followingCharacterEveId ?? mainCharacterEveId;
    const character = eveId ? characters.find(c => c.eve_id === eveId) : undefined;
    solarSystemId = character?.location?.solar_system_id ?? null;
    if (solarSystemId == null) return { kind: 'not-k-space' };
  } else {
    const [selected] = selectedSystems;
    solarSystemId = selected != null ? Number(selected) : null;
    if (solarSystemId == null || !Number.isInteger(solarSystemId)) return { kind: 'nothing-selected' };
  }

  const systemClass = systemClassOf(solarSystemId);
  if (systemClass != null && !isKSpace(systemClass)) return { kind: 'not-k-space' };

  return { kind: 'system', solarSystemId };
};

export type SortColumn = 'system' | 'jumps' | 'owner' | 'npc' | 'skyhook' | 'value' | 'pvp';
export type SortState = { column: SortColumn; descending: boolean } | null;

const lastHour = (row: NearbyActivityPocketRow) => row.npc_kills?.last_hour ?? 0;
const byName = (a: NearbyActivityPocketRow, b: NearbyActivityPocketRow) =>
  a.solar_system_name.localeCompare(b.solar_system_name);

/** Time until the shown window closes (open) or opens (upcoming); open windows first. */
const skyhookRank = (row: NearbyActivityPocketRow, now: number) => {
  const state = pickSkyhookWindow(row.skyhooks, now);
  if (!state) return Number.POSITIVE_INFINITY;
  return state.open ? state.msLeft : 1e12 + state.msLeft;
};

export const formatSkyhookValue = (isk: number) => {
  if (isk < 1_000) return '0';
  if (isk < 999_500) return `${Math.round(isk / 1_000)}K`;
  if (isk < 999_500_000) return `${Math.round(isk / 1_000_000)}M`;
  return `${(isk / 1_000_000_000).toFixed(1)}B`;
};

export const VALUE_TOOLTIP = {
  lowerBound: 'At least this much: no raid on this skyhook has been seen since tracking began',
  exact: 'Estimated from the last raid seen on this skyhook',
} as const;

export type SkyhookValueCell = { isk: number; text: string; tooltip: string };

export const skyhookValueCell = (window: NearbyActivityPocketSkyhook | undefined): SkyhookValueCell | null => {
  if (window?.value_estimate == null) return null;

  const formatted = formatSkyhookValue(window.value_estimate);

  return window.value_lower_bound
    ? { isk: window.value_estimate, text: `≥${formatted}`, tooltip: VALUE_TOOLTIP.lowerBound }
    : { isk: window.value_estimate, text: formatted, tooltip: VALUE_TOOLTIP.exact };
};

const NO_VALUE = -1;

const columnValue: Record<SortColumn, (row: NearbyActivityPocketRow, now: number) => number | string> = {
  system: row => row.solar_system_name,
  jumps: row => row.jumps,
  owner: row => row.sovereignty?.ticker ?? '',
  npc: row => lastHour(row),
  skyhook: (row, now) => skyhookRank(row, now),
  value: (row, now) => skyhookValueCell(pickSkyhookWindow(row.skyhooks, now)?.window)?.isk ?? NO_VALUE,
  pvp: row => row.ship_kills + row.pod_kills,
};

export const hasFutureSkyhook = (row: NearbyActivityPocketRow, now: number) =>
  pickSkyhookWindow(row.skyhooks, now) != null;

export const sortRows = (
  rows: NearbyActivityPocketRow[],
  sort: SortState,
  npcThreshold: number,
  now: number,
): NearbyActivityPocketRow[] => {
  if (!sort) {
    const flagged = (row: NearbyActivityPocketRow) =>
      hasFutureSkyhook(row, now) || lastHour(row) >= npcThreshold ? 0 : 1;

    return [...rows].sort(
      (a, b) => flagged(a) - flagged(b) || lastHour(b) - lastHour(a) || a.jumps - b.jumps || byName(a, b),
    );
  }

  const value = columnValue[sort.column];
  const direction = sort.descending ? -1 : 1;

  return [...rows].sort((a, b) => {
    const left = value(a, now);
    const right = value(b, now);
    const compared =
      typeof left === 'string' && typeof right === 'string'
        ? left.localeCompare(right)
        : left === right
          ? 0
          : left < right
            ? -1
            : 1;
    return compared * direction || byName(a, b);
  });
};

export const nextSort = (current: SortState, column: SortColumn): SortState =>
  current?.column === column ? { column, descending: !current.descending } : { column, descending: false };

/** A sort by the Value column does not outlive the column. */
export const activeSort = (sort: SortState, showValue: boolean): SortState =>
  !showValue && sort?.column === 'value' ? null : sort;

export const filterRows = (rows: NearbyActivityPocketRow[], onlyActive: boolean, now: number) =>
  onlyActive ? rows.filter(row => lastHour(row) > 0 || hasFutureSkyhook(row, now)) : rows;

export const sparklinePoints = (values: number[], width: number, height: number) => {
  if (values.length === 0) return '';

  const max = Math.max(...values);
  const y = (value: number) => (max > 0 ? height - (value / max) * height : height);
  const series = values.length === 1 ? [values[0], values[0]] : values;
  const step = width / (series.length - 1);

  return series.map((value, i) => `${+(i * step).toFixed(2)},${+y(value).toFixed(2)}`).join(' ');
};

export const historyLabel = (hours: number) => (hours < 24 ? `${hours} of 24 hours` : '24 hours');

/** "X-7OMU VI" → "VI" */
export const planetNumeral = (planetName: string | null) => planetName?.split(' ').pop() ?? '?';
