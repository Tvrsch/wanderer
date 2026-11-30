import { useEffect, useRef, useState } from 'react';
import { OutCommand, OutCommandHandler } from '@/hooks/Mapper/types';
import { nearbyActivityStore } from '@/hooks/Mapper/nearbyActivity/store.ts';
import { NearbyActivityPocketReply, NearbyActivityPocketRequest } from '@/hooks/Mapper/types/nearbyActivity.ts';

const POLL_MS = 60_000;

export type PocketState = {
  reply: NearbyActivityPocketReply | null;
  loading: boolean;
  error: string | null;
};

const EMPTY: PocketState = { reply: null, loading: false, error: null };

export const usePocket = (solarSystemId: number | null, radius: number, outCommand: OutCommandHandler) => {
  const [state, setState] = useState<PocketState>(EMPTY);

  const outCommandRef = useRef(outCommand);
  outCommandRef.current = outCommand;

  useEffect(() => {
    if (solarSystemId == null) {
      setState(EMPTY);
      return;
    }

    let cancelled = false;
    setState({ reply: null, loading: true, error: null });

    const poll = async () => {
      const request: NearbyActivityPocketRequest = { solar_system_id: solarSystemId, radius };

      try {
        const reply = await outCommandRef.current<NearbyActivityPocketReply>({
          type: OutCommand.getNearbyActivityPocket,
          data: request,
        });
        if (cancelled) return;
        setState({ reply, loading: false, error: null });
        if (reply && !reply.enabled) {
          stop();
          nearbyActivityStore.applySummary(reply);
        }
      } catch (error) {
        if (cancelled) return;
        console.warn('nearby activity: pocket request failed', error);
        setState(previous => ({ ...previous, loading: false, error: 'Could not load nearby activity' }));
      }
    };

    poll();
    const interval = setInterval(poll, POLL_MS);

    function stop() {
      cancelled = true;
      clearInterval(interval);
    }

    return stop;
  }, [solarSystemId, radius]);

  return state;
};
