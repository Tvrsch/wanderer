import { act, createElement } from 'react';
import { createRoot, Root } from 'react-dom/client';
import { OutCommandHandler } from '@/hooks/Mapper/types';
import { NearbyActivityPocketReply } from '@/hooks/Mapper/types/nearbyActivity.ts';
import { nearbyActivityStore } from '@/hooks/Mapper/nearbyActivity/store.ts';
import { PocketState, usePocket } from './usePocket.ts';

const reply = (origin: number): NearbyActivityPocketReply => ({
  enabled: true,
  meta: { kills_published_at: null, kills_hours: 0, skyhooks_fetched_at: null, skyhooks_stale: false },
  origin,
  rows: [],
});

type Pending = { data: { solar_system_id: number; radius: number }; resolve: (value: unknown) => void };

describe('usePocket', () => {
  let container: HTMLDivElement;
  let root: Root;
  let pending: Pending[];
  let latest: PocketState;
  const outCommand = (({ data }: { data: Pending['data'] }) =>
    new Promise(resolve => pending.push({ data, resolve }))) as unknown as OutCommandHandler;

  const Probe = ({ id, radius }: { id: number | null; radius: number }) => {
    latest = usePocket(id, radius, outCommand);
    return null;
  };

  const render = (id: number | null, radius = 5) => act(() => root.render(createElement(Probe, { id, radius })));

  beforeAll(() => {
    (globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
  });

  beforeEach(() => {
    jest.useFakeTimers();
    pending = [];
    container = document.createElement('div');
    root = createRoot(container);
  });

  afterEach(() => {
    act(() => root.unmount());
    jest.useRealTimers();
    nearbyActivityStore.reset();
  });

  it('requests the pocket at once and every 60 s', async () => {
    render(30004746);
    expect(pending.map(p => p.data)).toEqual([{ solar_system_id: 30004746, radius: 5 }]);
    expect(latest.loading).toBe(true);

    await act(async () => pending[0].resolve(reply(30004746)));
    expect(latest).toEqual({ reply: reply(30004746), loading: false, error: null });

    act(() => jest.advanceTimersByTime(60_000));
    expect(pending).toHaveLength(2);
  });

  it('ignores a reply for a target that is no longer shown', async () => {
    render(30004746);
    render(30000847);
    expect(pending.map(p => p.data.solar_system_id)).toEqual([30004746, 30000847]);

    await act(async () => pending[1].resolve(reply(30000847)));
    await act(async () => pending[0].resolve(reply(30004746)));

    expect(latest.reply).toEqual(reply(30000847));
  });

  it('requests again when the radius changes', () => {
    render(30004746, 5);
    render(30004746, 2);
    expect(pending.map(p => p.data)).toEqual([
      { solar_system_id: 30004746, radius: 5 },
      { solar_system_id: 30004746, radius: 2 },
    ]);
  });

  it('stops polling after a disabled reply', async () => {
    render(30004746);
    await act(async () => pending[0].resolve({ enabled: false }));
    expect(latest.reply).toEqual({ enabled: false });

    act(() => jest.advanceTimersByTime(180_000));
    expect(pending).toHaveLength(1);
    expect(nearbyActivityStore.getState().enabled).toBe(false);
  });

  it('stops polling when unmounted and sends nothing without a target', () => {
    render(null);
    expect(pending).toHaveLength(0);

    render(30004746);
    act(() => root.unmount());
    root = createRoot(container);
    act(() => jest.advanceTimersByTime(180_000));
    expect(pending).toHaveLength(1);
  });

  it('keeps showing an error state when the request fails', async () => {
    const warn = jest.spyOn(console, 'warn').mockImplementation(() => {});
    const failing = (() => Promise.reject(new Error('socket closed'))) as unknown as OutCommandHandler;
    const Failing = () => {
      latest = usePocket(30004746, 5, failing);
      return null;
    };
    await act(async () => root.render(createElement(Failing)));
    expect(latest).toEqual({ reply: null, loading: false, error: 'Could not load nearby activity' });
    warn.mockRestore();
  });
});
