import { useSyncExternalStore } from 'react';
import {
  NearbyActivityMeta,
  NearbyActivitySettings,
  NearbyActivitySummaryReply,
  NearbyActivitySystemSummary,
} from '@/hooks/Mapper/types/nearbyActivity.ts';
import { NEARBY_ACTIVITY_SETTINGS_KEY, normalizeSettings } from './helpers.ts';

export type NearbyActivityState = {
  /** undefined until the server answered once */
  enabled: boolean | undefined;
  meta: NearbyActivityMeta | null;
  systems: Record<string, NearbyActivitySystemSummary>;
  settings: NearbyActivitySettings;
};

type Listener = () => void;

const TICK_MS = 30_000;

const loadSettings = (): NearbyActivitySettings => {
  try {
    const stored = localStorage.getItem(NEARBY_ACTIVITY_SETTINGS_KEY);
    return normalizeSettings(stored ? JSON.parse(stored) : null);
  } catch {
    return normalizeSettings(null);
  }
};

let state: NearbyActivityState = {
  enabled: undefined,
  meta: null,
  systems: {},
  settings: loadSettings(),
};

const listeners = new Set<Listener>();
const emit = () => listeners.forEach(listener => listener());

const setState = (next: NearbyActivityState) => {
  state = next;
  emit();
};

/** Keeps the previous object for every system whose data did not change, so its node does not re-render. */
export const mergeSystems = (
  previous: Record<string, NearbyActivitySystemSummary>,
  incoming: Record<string, NearbyActivitySystemSummary>,
) => {
  let changed = Object.keys(previous).length !== Object.keys(incoming).length;
  const merged: Record<string, NearbyActivitySystemSummary> = {};

  for (const [id, summary] of Object.entries(incoming)) {
    const old = previous[id];
    if (old && JSON.stringify(old) === JSON.stringify(summary)) {
      merged[id] = old;
    } else {
      merged[id] = summary;
      changed = true;
    }
  }

  return changed ? merged : previous;
};

export const nearbyActivityStore = {
  getState: () => state,

  subscribe: (listener: Listener) => {
    listeners.add(listener);
    return () => {
      listeners.delete(listener);
    };
  },

  applySummary: (reply: NearbyActivitySummaryReply | null | undefined) => {
    if (!reply) return;

    if (!reply.enabled) {
      setState({ ...state, enabled: false, meta: null, systems: {} });
      return;
    }

    const systems = mergeSystems(state.systems, reply.systems ?? {});
    const meta = JSON.stringify(state.meta) === JSON.stringify(reply.meta) ? state.meta : reply.meta;

    if (state.enabled === true && systems === state.systems && meta === state.meta) return;
    setState({ ...state, enabled: true, meta, systems });
  },

  updateSettings: (patch: Partial<NearbyActivitySettings>) => {
    const settings = normalizeSettings({ ...state.settings, ...patch });
    if (JSON.stringify(settings) === JSON.stringify(state.settings)) return;

    try {
      localStorage.setItem(NEARBY_ACTIVITY_SETTINGS_KEY, JSON.stringify(settings));
    } catch {
      // storage full or disabled: the setting still applies for this page
    }

    setState({ ...state, settings });
  },

  /** Test helper: back to the state of a fresh page. */
  reset: () => {
    state = { enabled: undefined, meta: null, systems: {}, settings: loadSettings() };
    emit();
  },
};

// One shared clock for countdowns, running only while something reads it.
let now = Date.now();
let ticker: ReturnType<typeof setInterval> | null = null;
const nowListeners = new Set<Listener>();

const subscribeNow = (listener: Listener) => {
  nowListeners.add(listener);

  if (!ticker) {
    now = Date.now();
    ticker = setInterval(() => {
      now = Date.now();
      nowListeners.forEach(l => l());
    }, TICK_MS);
  }

  return () => {
    nowListeners.delete(listener);
    if (nowListeners.size === 0 && ticker) {
      clearInterval(ticker);
      ticker = null;
    }
  };
};

const getNow = () => now;

export const useNearbyActivityNow = () => useSyncExternalStore(subscribeNow, getNow);

export const useNearbyActivitySummary = (solarSystemId: string | number | null | undefined) =>
  useSyncExternalStore(nearbyActivityStore.subscribe, () =>
    solarSystemId == null ? undefined : state.systems[String(solarSystemId)],
  );

export const useNearbyActivitySettings = () =>
  useSyncExternalStore(nearbyActivityStore.subscribe, () => state.settings);

/** One setting only, so a change of another setting does not re-render the caller. */
export const useNearbyActivitySetting = <K extends keyof NearbyActivitySettings>(key: K) =>
  useSyncExternalStore(nearbyActivityStore.subscribe, () => state.settings[key]);

export const useNearbyActivityEnabled = () => useSyncExternalStore(nearbyActivityStore.subscribe, () => state.enabled);
