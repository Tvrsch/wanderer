import { MouseEvent, ReactNode, useCallback, useMemo, useRef, useState } from 'react';
import clsx from 'clsx';
import { PrimeIcons } from 'primereact/api';
import { ContextMenu } from 'primereact/contextmenu';
import { MenuItem } from 'primereact/menuitem';
import { Widget } from '@/hooks/Mapper/components/mapInterface/components';
import { LayoutEventBlocker, TooltipPosition, WdImgButton, WdTooltipWrapper } from '@/hooks/Mapper/components/ui-kit';
import { useWaypointMenu } from '@/hooks/Mapper/components/contexts/hooks';
import { WaypointSetContextHandler } from '@/hooks/Mapper/components/contexts/types.ts';
import { SOLAR_SYSTEM_CLASS_IDS } from '@/hooks/Mapper/components/map/constants.ts';
import { useMapRootState } from '@/hooks/Mapper/mapRootProvider';
import { getSystemStaticInfo } from '@/hooks/Mapper/mapRootProvider/hooks/useLoadSystemStatic.ts';
import {
  formatSkyhookCountdown,
  getTrend,
  hourAge,
  nearbyActivityStore,
  pickSkyhookWindow,
  useNearbyActivityEnabled,
  useNearbyActivityNow,
  useNearbyActivitySetting,
} from '@/hooks/Mapper/nearbyActivity';
import { OutCommand } from '@/hooks/Mapper/types';
import { NearbyActivityMeta, NearbyActivityPocketRow } from '@/hooks/Mapper/types/nearbyActivity.ts';
import { ctxManager } from '@/hooks/Mapper/utils/contextManager.ts';
import {
  activeSort,
  filterRows,
  historyLabel,
  nextSort,
  planetNumeral,
  resolveTarget,
  skyhookValueCell,
  SortColumn,
  SortState,
  sortRows,
  sparklinePoints,
} from './helpers.ts';
import { NearbyActivitySettingsDialog } from './NearbyActivitySettingsDialog.tsx';
import { usePocket } from './usePocket.ts';

const SPARK_WIDTH = 60;
const SPARK_HEIGHT = 14;
const TREND_ARROW = { up: '↑', down: '↓' } as const;

const COLUMNS: { column: SortColumn; label: string; className?: string }[] = [
  { column: 'system', label: 'System' },
  { column: 'jumps', label: 'J', className: 'text-right' },
  { column: 'owner', label: 'Owner' },
  { column: 'npc', label: 'NPC 1h', className: 'text-right' },
  { column: 'npc', label: '24h' },
  { column: 'skyhook', label: 'Skyhook' },
  { column: 'value', label: 'Value', className: 'text-right' },
  { column: 'pvp', label: 'PvP', className: 'text-right' },
];

const Message = ({ children }: { children: ReactNode }) => (
  <div className="w-full h-full flex flex-col gap-1 items-center justify-center select-none text-center text-stone-400/80 text-sm">
    {children}
  </div>
);

const Sparkline = ({ history, hours }: { history: number[]; hours: number }) => (
  <svg width={SPARK_WIDTH} height={SPARK_HEIGHT} className="overflow-visible">
    <title>{historyLabel(hours)}</title>
    {history.length > 0 && (
      <polyline
        points={sparklinePoints(history, SPARK_WIDTH, SPARK_HEIGHT)}
        fill="none"
        stroke="currentColor"
        strokeWidth={1}
        className="text-amber-500"
      />
    )}
  </svg>
);

const PocketRow = ({
  row,
  now,
  npcThreshold,
  showValue,
  onContextMenu,
}: {
  row: NearbyActivityPocketRow;
  now: number;
  npcThreshold: number;
  showValue: boolean;
  onContextMenu: (event: MouseEvent, row: NearbyActivityPocketRow) => void;
}) => {
  const npc = row.npc_kills;
  const trend = npc ? getTrend(npc.last_hour, npc.prev_hour) : null;
  const skyhook = pickSkyhookWindow(row.skyhooks, now);
  const value = skyhookValueCell(skyhook?.window);
  const pvp = row.ship_kills + row.pod_kills;

  return (
    <tr className="hover:bg-stone-700/40 cursor-context-menu" onContextMenu={e => onContextMenu(e, row)}>
      <td className="px-1 whitespace-nowrap">{row.solar_system_name}</td>
      <td className="px-1 text-right text-stone-400">{row.jumps}</td>
      <td className="px-1 whitespace-nowrap text-stone-300">
        {row.sovereignty?.ticker ? `[${row.sovereignty.ticker}]` : ''}
      </td>
      <td
        className={clsx('px-1 text-right whitespace-nowrap', npc && npc.last_hour >= npcThreshold && 'text-amber-400')}
      >
        {npc ? npc.last_hour : '—'}
        <span className="inline-block w-3 text-left">{trend ? TREND_ARROW[trend] : ''}</span>
      </td>
      <td className="px-1">{npc && <Sparkline history={npc.history} hours={npc.hours} />}</td>
      <td className={clsx('px-1 whitespace-nowrap', skyhook?.open ? 'text-emerald-400' : 'text-sky-400')}>
        {skyhook
          ? `${planetNumeral(skyhook.window.planet_name)} ${skyhook.open ? 'open ' : ''}${formatSkyhookCountdown(skyhook)}`
          : '—'}
      </td>
      {showValue && (
        <td className="px-1 text-right whitespace-nowrap" title={value?.tooltip}>
          {value ? value.text : '—'}
        </td>
      )}
      <td className="px-1 text-right text-stone-400">{pvp}</td>
    </tr>
  );
};

const PocketTable = ({
  rows,
  onContextMenu,
}: {
  rows: NearbyActivityPocketRow[];
  onContextMenu: (event: MouseEvent, row: NearbyActivityPocketRow) => void;
}) => {
  const now = useNearbyActivityNow();
  const npcThreshold = useNearbyActivitySetting('npcThreshold');
  const onlyActive = useNearbyActivitySetting('onlyActive');
  const showValue = useNearbyActivitySetting('showValue');
  const [chosenSort, setSort] = useState<SortState>(null);
  const sort = activeSort(chosenSort, showValue);

  const shown = useMemo(
    () => sortRows(filterRows(rows, onlyActive, now), sort, npcThreshold, now),
    [rows, onlyActive, now, sort, npcThreshold],
  );

  if (shown.length === 0) return <Message>No systems with NPC kills or skyhook windows nearby</Message>;

  return (
    <table className="w-full text-xs">
      <thead className="sticky top-0 bg-neutral-900">
        <tr className="text-stone-400">
          {COLUMNS.filter(({ column }) => showValue || column !== 'value').map(({ column, label, className }) => (
            <th
              key={label}
              className={clsx(
                'px-1 font-normal cursor-pointer select-none hover:text-stone-200',
                className ?? 'text-left',
              )}
              onClick={() => setSort(current => nextSort(current, column))}
            >
              {label}
              {sort?.column === column && label !== '24h' ? (sort.descending ? ' ▾' : ' ▴') : ''}
            </th>
          ))}
        </tr>
      </thead>
      <tbody>
        {shown.map(row => (
          <PocketRow
            key={row.solar_system_id}
            row={row}
            now={now}
            npcThreshold={npcThreshold}
            showValue={showValue}
            onContextMenu={onContextMenu}
          />
        ))}
      </tbody>
    </table>
  );
};

const Header = ({
  systemName,
  radius,
  meta,
  onOpenSettings,
}: {
  systemName: string | null;
  radius: number;
  meta: NearbyActivityMeta | null;
  onOpenSettings: () => void;
}) => {
  const target = useNearbyActivitySetting('target');
  const now = useNearbyActivityNow();
  const age = hourAge(meta?.kills_published_at, now);

  return (
    <div className="flex w-full items-center justify-between gap-2 text-xs">
      <div className="flex items-center gap-1 whitespace-nowrap overflow-hidden">
        <span className="text-stone-400">Nearby activity</span>
        {systemName && <span>· {systemName}</span>}
        <span className="text-stone-400">· {radius} jumps</span>
      </div>

      <LayoutEventBlocker className="flex items-center gap-2 justify-end whitespace-nowrap">
        {age && <span className="text-stone-400">NPC {age}</span>}
        {meta?.skyhooks_stale && (
          <WdTooltipWrapper content="Skyhook data is out of date" position={TooltipPosition.top}>
            <span className={clsx(PrimeIcons.EXCLAMATION_TRIANGLE, 'text-amber-400 text-[11px]')} />
          </WdTooltipWrapper>
        )}
        <WdTooltipWrapper
          content={
            target === 'location'
              ? 'Showing your character’s system; click to show the selected system'
              : 'Showing the selected system; click to show your character’s system'
          }
          position={TooltipPosition.top}
        >
          <button
            type="button"
            className="text-stone-400 hover:text-stone-200 transition duration-300"
            onClick={() =>
              nearbyActivityStore.updateSettings({ target: target === 'location' ? 'selected' : 'location' })
            }
          >
            {target === 'location' ? 'Location' : 'Selected'}
          </button>
        </WdTooltipWrapper>
        <WdImgButton
          className={PrimeIcons.SLIDERS_H}
          onClick={onOpenSettings}
          tooltip={{ content: 'Nearby activity settings', position: TooltipPosition.top }}
        />
      </LayoutEventBlocker>
    </div>
  );
};

export const WNearbyActivity = () => {
  const {
    data: { selectedSystems, characters, followingCharacterEveId, mainCharacterEveId, systems },
    outCommand,
  } = useMapRootState();

  const target = useNearbyActivitySetting('target');
  const radius = useNearbyActivitySetting('radius');
  const storeEnabled = useNearbyActivityEnabled();
  const [settingsVisible, setSettingsVisible] = useState(false);

  const systemClassOf = useCallback(
    (solarSystemId: number) => {
      const onMap = systems.find(system => system.id === String(solarSystemId))?.system_static_info;
      return (onMap ?? getSystemStaticInfo(solarSystemId))?.system_class;
    },
    [systems],
  );

  const resolved = resolveTarget({
    target,
    selectedSystems,
    characters,
    followingCharacterEveId,
    mainCharacterEveId,
    systemClassOf,
  });

  const solarSystemId = resolved.kind === 'system' ? resolved.solarSystemId : null;
  const { reply, loading, error } = usePocket(storeEnabled === false ? null : solarSystemId, radius, outCommand);

  const contextMenuRef = useRef<ContextMenu | null>(null);
  const [menuItems, setMenuItems] = useState<MenuItem[]>([]);

  const onWaypointSet: WaypointSetContextHandler = useCallback(
    ({ charIds, clearWay, fromBeginning, destination }) => {
      outCommand({
        type: OutCommand.setAutopilotWaypoint,
        data: {
          character_eve_ids: charIds,
          add_to_beginning: fromBeginning,
          clear_other_waypoints: clearWay,
          destination_id: destination,
        },
      });
    },
    [outCommand],
  );

  const getWaypointMenu = useWaypointMenu(onWaypointSet);

  const onRowContextMenu = useCallback(
    (event: MouseEvent, row: NearbyActivityPocketRow) => {
      event.preventDefault();
      const items = getWaypointMenu(String(row.solar_system_id), SOLAR_SYSTEM_CLASS_IDS.ns);
      if (items.length === 0) return;
      setMenuItems(items);
      ctxManager.next('ctxNearbyActivity', contextMenuRef.current);
      contextMenuRef.current?.show(event);
    },
    [getWaypointMenu],
  );

  const disabled = storeEnabled === false || reply?.enabled === false;
  const rows = reply?.enabled ? reply.rows : null;
  const meta = reply?.enabled ? reply.meta : null;
  const origin = rows?.find(row => row.jumps === 0) ?? null;

  const notKSpace = resolved.kind === 'not-k-space' || (rows != null && rows.length === 0);

  let content: ReactNode;
  if (disabled) {
    content = <Message>Nearby activity is disabled on this server</Message>;
  } else if (resolved.kind === 'nothing-selected' || (target === 'selected' && notKSpace)) {
    content = <Message>Select a k-space system</Message>;
  } else if (notKSpace) {
    content = (
      <Message>
        <span>Your character is not in k-space</span>
        <button
          type="button"
          className="text-sky-400 hover:text-sky-300 underline"
          onClick={() => nearbyActivityStore.updateSettings({ target: 'selected' })}
        >
          Show the selected system instead
        </button>
      </Message>
    );
  } else if (error && !rows) {
    content = <Message>{error}</Message>;
  } else if (loading || !rows) {
    content = <Message>Loading nearby activity…</Message>;
  } else {
    content = <PocketTable rows={rows} onContextMenu={onRowContextMenu} />;
  }

  return (
    <Widget
      label={
        <Header
          systemName={origin?.solar_system_name ?? null}
          radius={radius}
          meta={meta}
          onOpenSettings={() => setSettingsVisible(true)}
        />
      }
    >
      {content}
      <ContextMenu model={menuItems} ref={contextMenuRef} breakpoint="767px" />
      {settingsVisible && <NearbyActivitySettingsDialog visible setVisible={setSettingsVisible} />}
    </Widget>
  );
};
