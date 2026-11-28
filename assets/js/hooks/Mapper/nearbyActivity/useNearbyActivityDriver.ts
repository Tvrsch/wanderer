import { useEffect, useMemo, useRef } from 'react';
import { useMapRootState } from '@/hooks/Mapper/mapRootProvider';
import { OutCommand } from '@/hooks/Mapper/types';
import { NearbyActivitySummaryReply, NearbyActivitySummaryRequest } from '@/hooks/Mapper/types/nearbyActivity.ts';
import { isKSpace } from './helpers.ts';
import { nearbyActivityStore, useNearbyActivityEnabled, useNearbyActivitySettings } from './store.ts';

const DEBOUNCE_MS = 1_000;
const POLL_MS = 60_000;

/** Keeps the store filled for the k-space systems on the map. Mount exactly once. */
export const useNearbyActivityDriver = () => {
  const {
    data: { systems },
    outCommand,
  } = useMapRootState();
  const { radius, npcThreshold } = useNearbyActivitySettings();
  const enabled = useNearbyActivityEnabled();

  const outCommandRef = useRef(outCommand);
  outCommandRef.current = outCommand;

  const kSpaceKey = useMemo(() => {
    const ids = new Set<number>();
    for (const system of systems) {
      const info = system.system_static_info;
      if (info && isKSpace(info.system_class)) ids.add(info.solar_system_id);
    }
    return [...ids].sort((a, b) => a - b).join(',');
  }, [systems]);

  useEffect(() => {
    if (enabled === false || kSpaceKey === '') return;

    const request: NearbyActivitySummaryRequest = {
      solar_system_ids: kSpaceKey.split(',').map(Number),
      radius,
      npc_threshold: npcThreshold,
    };
    let cancelled = false;

    const poll = async () => {
      try {
        const reply = await outCommandRef.current<NearbyActivitySummaryReply>({
          type: OutCommand.getNearbyActivitySummary,
          data: request,
        });
        if (!cancelled) nearbyActivityStore.applySummary(reply);
      } catch (error) {
        console.warn('nearby activity: summary request failed', error);
      }
    };

    const debounce = setTimeout(poll, DEBOUNCE_MS);
    const interval = setInterval(poll, POLL_MS);

    return () => {
      cancelled = true;
      clearTimeout(debounce);
      clearInterval(interval);
    };
  }, [enabled, kSpaceKey, radius, npcThreshold]);
};
