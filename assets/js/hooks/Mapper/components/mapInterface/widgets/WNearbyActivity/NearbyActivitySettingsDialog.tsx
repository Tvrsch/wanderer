import { useEffect, useState } from 'react';
import { Dialog } from 'primereact/dialog';
import { WdButton } from '@/hooks/Mapper/components/ui-kit';
import { nearbyActivityStore, normalizeSettings } from '@/hooks/Mapper/nearbyActivity';
import { NearbyActivitySettings } from '@/hooks/Mapper/types/nearbyActivity.ts';

type NearbyActivitySettingsDialogProps = {
  visible: boolean;
  setVisible: (visible: boolean) => void;
};

type Draft = Pick<NearbyActivitySettings, 'radius' | 'npcThreshold' | 'showNodeBadge' | 'onlyActive' | 'showValue'>;

const draftOf = ({ radius, npcThreshold, showNodeBadge, onlyActive, showValue }: NearbyActivitySettings): Draft => ({
  radius,
  npcThreshold,
  showNodeBadge,
  onlyActive,
  showValue,
});

export const NearbyActivitySettingsDialog = ({ visible, setVisible }: NearbyActivitySettingsDialogProps) => {
  const [draft, setDraft] = useState<Draft>(() => draftOf(nearbyActivityStore.getState().settings));

  useEffect(() => {
    if (visible) setDraft(draftOf(nearbyActivityStore.getState().settings));
  }, [visible]);

  const apply = () => {
    const { radius, npcThreshold } = normalizeSettings({ ...nearbyActivityStore.getState().settings, ...draft });
    nearbyActivityStore.updateSettings({ ...draft, radius, npcThreshold });
    setVisible(false);
  };

  return (
    <Dialog
      header="Nearby Activity Settings"
      visible={visible}
      style={{ width: '360px' }}
      draggable={false}
      onHide={() => setVisible(false)}
    >
      <div className="flex flex-col gap-3 p-2.5 text-sm">
        <label className="flex items-center justify-between gap-2">
          <span>Radius, stargate jumps (1–10)</span>
          <input
            type="number"
            min={1}
            max={10}
            className="w-20 p-inputtext p-inputtext-sm"
            value={draft.radius}
            onChange={e => setDraft(d => ({ ...d, radius: Number(e.target.value) }))}
          />
        </label>

        <label className="flex items-center justify-between gap-2">
          <span>Active system: NPC kills per hour (1–1000)</span>
          <input
            type="number"
            min={1}
            max={1000}
            className="w-20 p-inputtext p-inputtext-sm"
            value={draft.npcThreshold}
            onChange={e => setDraft(d => ({ ...d, npcThreshold: Number(e.target.value) }))}
          />
        </label>

        <label className="flex items-center gap-2 cursor-pointer">
          <input
            type="checkbox"
            checked={draft.showNodeBadge}
            onChange={e => setDraft(d => ({ ...d, showNodeBadge: e.target.checked }))}
          />
          <span>Show the badge on map systems</span>
        </label>

        <label className="flex items-center gap-2 cursor-pointer">
          <input
            type="checkbox"
            checked={draft.onlyActive}
            onChange={e => setDraft(d => ({ ...d, onlyActive: e.target.checked }))}
          />
          <span>Only systems with NPC kills or a skyhook window</span>
        </label>

        <label className="flex items-center gap-2 cursor-pointer">
          <input
            type="checkbox"
            checked={draft.showValue}
            onChange={e => setDraft(d => ({ ...d, showValue: e.target.checked }))}
          />
          <span>Show the skyhook value estimate</span>
        </label>

        <div className="flex justify-end gap-2 pt-1">
          <WdButton label="Cancel" size="small" outlined onClick={() => setVisible(false)} />
          <WdButton label="Apply" size="small" onClick={apply} />
        </div>
      </div>
    </Dialog>
  );
};
