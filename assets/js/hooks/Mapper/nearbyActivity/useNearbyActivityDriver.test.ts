import { act, createElement } from 'react';
import { createRoot, Root } from 'react-dom/client';
import { NearbyActivitySummaryReply, NearbyActivitySummaryRequest } from '@/hooks/Mapper/types/nearbyActivity.ts';
import { nearbyActivityStore } from './store.ts';
import { useNearbyActivityDriver } from './useNearbyActivityDriver.ts';

type Pending = {
  data: NearbyActivitySummaryRequest;
  resolve: (value: unknown) => void;
  reject: (error: unknown) => void;
};

let mockSystems: { id: string; system_static_info: { system_class: number } }[] = [];
let mockPending: Pending[] = [];

jest.mock('@/hooks/Mapper/mapRootProvider', () => ({
  useMapRootState: () => ({
    data: { systems: mockSystems },
    outCommand: ({ data }: { data: NearbyActivitySummaryRequest }) =>
      new Promise((resolve, reject) => mockPending.push({ data, resolve, reject })),
  }),
}));

jest.mock('@/hooks/Mapper/mapRootProvider/hooks/useLoadSystemStatic.ts', () => ({
  getSystemStaticInfo: () => undefined,
}));

const HIGHSEC = 7;
const system = (id: number) => ({ id: String(id), system_static_info: { system_class: HIGHSEC } });

const meta = { kills_published_at: null, kills_hours: 0, skyhooks_fetched_at: null, skyhooks_stale: false };
const enabledReply = (id: number): NearbyActivitySummaryReply => ({
  enabled: true,
  meta,
  systems: {
    [id]: {
      sovereignty: null,
      npc_kills: { last_hour: 12, prev_hour: 3 },
      skyhooks: [],
      nearby: { radius: 5, active_systems: 1, max_npc_kills: 12, skyhooks: 0 },
    },
  },
});
const disabledReply = { enabled: false };

describe('useNearbyActivityDriver', () => {
  let container: HTMLDivElement;
  let root: Root;

  const Driver = () => {
    useNearbyActivityDriver();
    return null;
  };

  const render = (ids: number[]) => {
    mockSystems = ids.map(system);
    act(() => root.render(createElement(Driver)));
  };

  const advance = (ms: number) => act(() => jest.advanceTimersByTime(ms));
  const settle = (fn: () => void) => act(async () => fn());

  beforeAll(() => {
    (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  });

  beforeEach(() => {
    jest.useFakeTimers();
    localStorage.clear();
    nearbyActivityStore.reset();
    mockPending = [];
    container = document.createElement('div');
    root = createRoot(container);
  });

  afterEach(() => {
    act(() => root.unmount());
    jest.useRealTimers();
  });

  it('flag off: sends one request and stops', async () => {
    render([30000142]);
    advance(1_000);
    expect(mockPending).toHaveLength(1);

    await settle(() => mockPending[0].resolve(disabledReply));
    advance(180_000);

    expect(mockPending).toHaveLength(1);
    expect(nearbyActivityStore.getState().enabled).toBe(false);
  });

  it('flag off: a disabled reply to a run cancelled by a system change still stops polling', async () => {
    render([30000142]);
    advance(1_000);
    render([30000142, 30000144]);

    await settle(() => mockPending[0].resolve(disabledReply));
    advance(180_000);

    expect(mockPending).toHaveLength(1);
    expect(nearbyActivityStore.getState().enabled).toBe(false);
  });

  it.each([
    ['radius', { radius: 2 }],
    ['NPC threshold', { npcThreshold: 500 }],
  ])('flag off: a disabled reply to a run cancelled by a %s change still stops polling', async (_, patch) => {
    render([30000142]);
    advance(1_000);
    act(() => nearbyActivityStore.updateSettings(patch));

    await settle(() => mockPending[0].resolve(disabledReply));
    advance(180_000);

    expect(mockPending).toHaveLength(1);
  });

  it('flag on: ignores an enabled reply to a cancelled run and polls with the new systems', async () => {
    render([30000142]);
    advance(1_000);
    render([30000142, 30000144]);

    await settle(() => mockPending[0].resolve(enabledReply(30000142)));
    expect(nearbyActivityStore.getState().enabled).toBeUndefined();
    expect(nearbyActivityStore.getState().systems).toEqual({});

    advance(1_000);
    expect(mockPending).toHaveLength(2);
    expect(mockPending[1].data.solar_system_ids).toEqual([30000142, 30000144]);

    await settle(() => mockPending[1].resolve(enabledReply(30000144)));
    expect(Object.keys(nearbyActivityStore.getState().systems)).toEqual(['30000144']);
  });

  it('flag on: polls after the debounce and then every 60 s with the current settings', async () => {
    render([30000144, 30000142]);
    advance(999);
    expect(mockPending).toHaveLength(0);

    advance(1);
    expect(mockPending.map(p => p.data)).toEqual([
      { solar_system_ids: [30000142, 30000144], radius: 5, npc_threshold: 100 },
    ]);
    await settle(() => mockPending[0].resolve(enabledReply(30000142)));
    expect(nearbyActivityStore.getState().enabled).toBe(true);

    advance(60_000);
    expect(mockPending).toHaveLength(2);
  });

  it('sends nothing when the store already knows the feature is off', () => {
    nearbyActivityStore.applySummary({ enabled: false });
    render([30000142]);
    advance(180_000);
    expect(mockPending).toHaveLength(0);
  });

  it('keeps polling after a failed request, also when a cancelled run fails', async () => {
    const warn = jest.spyOn(console, 'warn').mockImplementation(() => {});

    render([30000142]);
    advance(1_000);
    render([30000142, 30000144]);
    await settle(() => mockPending[0].reject(new Error('socket closed')));
    advance(1_000);
    expect(mockPending).toHaveLength(2);

    await settle(() => mockPending[1].reject(new Error('socket closed')));
    advance(60_000);
    expect(mockPending).toHaveLength(3);
    expect(warn).toHaveBeenCalledTimes(2);

    warn.mockRestore();
  });

  it('sends nothing for a map without systems', () => {
    render([]);
    advance(180_000);
    expect(mockPending).toHaveLength(0);
  });
});
