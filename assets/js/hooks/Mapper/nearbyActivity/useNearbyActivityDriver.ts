import { useEffect, useMemo, useRef } from 'react';
import { useMapRootState } from '@/hooks/Mapper/mapRootProvider';
import { getSystemStaticInfo } from '@/hooks/Mapper/mapRootProvider/hooks/useLoadSystemStatic.ts';
import { OutCommand } from '@/hooks/Mapper/types';
import { NearbyActivitySummaryReply, NearbyActivitySummaryRequest } from '@/hooks/Mapper/types/nearbyActivity.ts';
import { isKSpace } from './helpers.ts';
import { nearbyActivityStore, useNearbyActivitySetting } from './store.ts';

const DEBOUNCE_MS = 1_000;
const POLL_MS = 60_000;

/**
 * Keeps the store filled for the k-space systems on the map. Mount exactly once.
 *
 * The host component re-renders the whole map, so this hook subscribes to nothing that changes on a
 * poll: `enabled` is read from the store when polling, not subscribed to.
 */
export const useNearbyActivityDriver = () => {
  const {
    data: { systems },
    outCommand,
  } = useMapRootState();
  const radius = useNearbyActivitySetting('radius');
  const npcThreshold = useNearbyActivitySetting('npcThreshold');

  const outCommandRef = useRef(outCommand);
  outCommandRef.current = outCommand;

  // Static info may not be loaded yet for a new system; such ids are sent too and the server skips
  // them if they are not k-space. Known k-space ids go first so the server's 100-id cap keeps them.
  // The key is the set of ids, so static info arriving for k-space systems does not restart polling.
  const { key, ids } = useMemo(() => {
    const known = new Set<number>();
    const unknown = new Set<number>();
    for (const system of systems) {
      const id = Number(system.id);
      if (!Number.isInteger(id)) continue;
      const info = system.system_static_info ?? getSystemStaticInfo(id);
      if (!info) unknown.add(id);
      else if (isKSpace(info.system_class)) known.add(id);
    }
    const byId = (a: number, b: number) => a - b;
    return {
      key: [...known, ...unknown].sort(byId).join(','),
      ids: [...[...known].sort(byId), ...[...unknown].sort(byId)],
    };
  }, [systems]);

  const idsRef = useRef(ids);
  idsRef.current = ids;

  useEffect(() => {
    if (key === '' || nearbyActivityStore.getState().enabled === false) return;

    let cancelled = false;

    const poll = async () => {
      if (nearbyActivityStore.getState().enabled === false) {
        stop();
        return;
      }

      const request: NearbyActivitySummaryRequest = {
        solar_system_ids: idsRef.current,
        radius,
        npc_threshold: npcThreshold,
      };

      try {
        const reply = await outCommandRef.current<NearbyActivitySummaryReply>({
          type: OutCommand.getNearbyActivitySummary,
          data: request,
        });
        // The flag is server-wide, so a disabled reply holds even for a run whose parameters are outdated.
        if (reply && !reply.enabled) {
          nearbyActivityStore.applySummary(reply);
          stop();
          return;
        }
        if (cancelled) return;
        nearbyActivityStore.applySummary(reply);
      } catch (error) {
        console.warn('nearby activity: summary request failed', error);
      }
    };

    const debounce = setTimeout(poll, DEBOUNCE_MS);
    const interval = setInterval(poll, POLL_MS);

    function stop() {
      cancelled = true;
      clearTimeout(debounce);
      clearInterval(interval);
    }

    return stop;
  }, [key, radius, npcThreshold]);
};
