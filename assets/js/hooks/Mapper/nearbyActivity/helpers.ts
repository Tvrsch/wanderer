import { SOLAR_SYSTEM_CLASS_IDS } from '@/hooks/Mapper/components/map/constants.ts';
import { NearbyActivitySettings, NearbyActivitySkyhookWindow } from '@/hooks/Mapper/types/nearbyActivity.ts';

export const K_SPACE_CLASSES: number[] = [
  SOLAR_SYSTEM_CLASS_IDS.hs,
  SOLAR_SYSTEM_CLASS_IDS.ls,
  SOLAR_SYSTEM_CLASS_IDS.ns,
];

export const isKSpace = (systemClass: number | null | undefined) =>
  systemClass != null && K_SPACE_CLASSES.includes(systemClass);

export type Trend = 'up' | 'down' | null;

export const getTrend = (lastHour: number, prevHour: number | null | undefined): Trend => {
  if (prevHour == null) return null;
  if (lastHour > prevHour * 1.25) return 'up';
  if (lastHour < prevHour * 0.75) return 'down';
  return null;
};

export type SkyhookWindowState<W extends NearbyActivitySkyhookWindow = NearbyActivitySkyhookWindow> = {
  window: W;
  open: boolean;
  msLeft: number;
};

/** The open window if there is one, otherwise the earliest upcoming one; windows that ended are ignored. */
export const pickSkyhookWindow = <W extends NearbyActivitySkyhookWindow>(
  windows: W[] | undefined,
  now: number,
): SkyhookWindowState<W> | null => {
  let upcoming: { window: W; start: number } | null = null;

  for (const window of windows ?? []) {
    const start = Date.parse(window.start);
    const end = Date.parse(window.end);
    if (Number.isNaN(start) || Number.isNaN(end) || end <= now) continue;

    if (start <= now) return { window, open: true, msLeft: end - now };
    if (!upcoming || start < upcoming.start) upcoming = { window, start };
  }

  return upcoming ? { window: upcoming.window, open: false, msLeft: upcoming.start - now } : null;
};

export const formatDuration = (ms: number) => {
  const minutes = Math.floor(Math.max(ms, 0) / 60_000);
  if (minutes < 1) return '<1m';
  const hours = Math.floor(minutes / 60);
  const rest = minutes % 60;
  if (hours === 0) return `${rest}m`;
  return rest === 0 ? `${hours}h` : `${hours}h${rest}m`;
};

export const formatSkyhookCountdown = ({ open, msLeft }: SkyhookWindowState) =>
  open ? formatDuration(msLeft) : `in ${formatDuration(msLeft)}`;

export const hourAge = (publishedAt: string | null | undefined, now: number) => {
  if (!publishedAt) return null;
  const published = new Date(publishedAt);
  if (Number.isNaN(published.getTime())) return null;
  const time = published.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
  return `hour ended ${time} (${formatDuration(now - published.getTime())} ago)`;
};

export const NEARBY_ACTIVITY_SETTINGS_KEY = 'nearby-activity:settings';

export const DEFAULT_NEARBY_ACTIVITY_SETTINGS: NearbyActivitySettings = {
  radius: 5,
  npcThreshold: 100,
  showNodeBadge: true,
  target: 'location',
  onlyActive: false,
  showValue: false,
};

const clampInt = (value: unknown, min: number, max: number, fallback: number) =>
  typeof value === 'number' && Number.isFinite(value) ? Math.min(max, Math.max(min, Math.round(value))) : fallback;

const bool = (value: unknown, fallback: boolean) => (typeof value === 'boolean' ? value : fallback);

export const normalizeSettings = (raw: unknown): NearbyActivitySettings => {
  const value = (raw && typeof raw === 'object' ? raw : {}) as Partial<Record<keyof NearbyActivitySettings, unknown>>;
  const defaults = DEFAULT_NEARBY_ACTIVITY_SETTINGS;

  return {
    radius: clampInt(value.radius, 1, 10, defaults.radius),
    npcThreshold: clampInt(value.npcThreshold, 1, 1000, defaults.npcThreshold),
    showNodeBadge: bool(value.showNodeBadge, defaults.showNodeBadge),
    target: value.target === 'selected' || value.target === 'location' ? value.target : defaults.target,
    onlyActive: bool(value.onlyActive, defaults.onlyActive),
    showValue: bool(value.showValue, defaults.showValue),
  };
};
