import { memo, useMemo } from 'react';
import clsx from 'clsx';
import { PrimeIcons } from 'primereact/api';
import { TooltipPosition, WdTooltip } from '@/hooks/Mapper/components/ui-kit/WdTooltip';
import {
  formatDuration,
  formatSkyhookCountdown,
  getTrend,
  nearbyActivityStore,
  pickSkyhookWindow,
  SkyhookWindowState,
  Trend,
  useNearbyActivityNow,
  useNearbyActivitySettings,
  useNearbyActivitySummary,
} from '@/hooks/Mapper/nearbyActivity';
import { NearbyActivitySystemSummary } from '@/hooks/Mapper/types/nearbyActivity.ts';

type NearbyActivityBadgeProps = {
  solarSystemId: string;
  isWormhole: boolean;
  /** the node's CSS module: Bookmark, BookmarkWithIcon, icon and text are reused so the badge matches the other markers */
  nodeClasses: Record<string, string>;
};

const TREND_ARROW: Record<Exclude<Trend, null>, string> = { up: '↑', down: '↓' };

const NpcKillsItem = ({
  lastHour,
  prevHour,
  highlight,
  className,
  nodeClasses,
}: {
  lastHour: number;
  prevHour: number | null;
  highlight: boolean;
  className: string;
  nodeClasses: Record<string, string>;
}) => {
  const trend = getTrend(lastHour, prevHour);

  return (
    <div className={clsx(nodeClasses.Bookmark, className, highlight ? 'bg-amber-600' : 'bg-stone-600')}>
      <div className={nodeClasses.BookmarkWithIcon}>
        <span className={clsx(PrimeIcons.CHART_LINE, nodeClasses.icon)} />
        <span className={nodeClasses.text}>
          {lastHour}
          {trend && TREND_ARROW[trend]}
        </span>
      </div>
    </div>
  );
};

/** Separate so only nodes that show a skyhook re-render on the shared 30 s tick. */
const SkyhookItem = ({
  summary,
  className,
  nodeClasses,
}: {
  summary: NearbyActivitySystemSummary;
  className: string;
  nodeClasses: Record<string, string>;
}) => {
  const now = useNearbyActivityNow();
  const state = pickSkyhookWindow(summary.skyhooks, now);
  if (!state) return null;

  return (
    <div className={clsx(nodeClasses.Bookmark, className, state.open ? 'bg-emerald-700' : 'bg-sky-800')}>
      <div className={nodeClasses.BookmarkWithIcon}>
        <span className={clsx(PrimeIcons.CLOCK, nodeClasses.icon)} />
        <span className={nodeClasses.text}>{formatSkyhookCountdown(state)}</span>
      </div>
    </div>
  );
};

const skyhookLine = (state: SkyhookWindowState | null, count: number) => {
  if (!state) return null;
  const more = count > 1 ? ` (${count} windows)` : '';
  return state.open
    ? `Skyhook theft window open, ${formatDuration(state.msLeft)} left${more}`
    : `Skyhook theft window opens in ${formatDuration(state.msLeft)}${more}`;
};

const hourAge = (publishedAt: string | null | undefined, now: number) => {
  if (!publishedAt) return null;
  const published = new Date(publishedAt);
  if (Number.isNaN(published.getTime())) return null;
  const time = published.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
  return `hour ended ${time} (${formatDuration(now - published.getTime())} ago)`;
};

const TooltipContent = ({ summary, npcThreshold }: { summary: NearbyActivitySystemSummary; npcThreshold: number }) => {
  const now = Date.now();
  const { meta } = nearbyActivityStore.getState();
  const { sovereignty, npc_kills: npc, nearby } = summary;
  const skyhook = skyhookLine(pickSkyhookWindow(summary.skyhooks, now), summary.skyhooks.length);
  const age = hourAge(meta?.kills_published_at, now);

  return (
    <div className="flex flex-col gap-0.5 text-xs">
      <div>
        {sovereignty
          ? `Sovereignty: ${sovereignty.name ?? `alliance ${sovereignty.alliance_id}`}${
              sovereignty.ticker ? ` [${sovereignty.ticker}]` : ''
            }`
          : 'No alliance sovereignty'}
      </div>
      <div>
        {npc
          ? `NPC kills: ${npc.last_hour}${npc.prev_hour != null ? ` (previous hour ${npc.prev_hour})` : ''}${
              age ? `, ${age}` : ''
            }`
          : 'NPC kills: no data yet'}
      </div>
      {skyhook && <div>{skyhook}</div>}
      <div>
        {`Within ${nearby.radius} jumps: ${nearby.active_systems} systems with ${npcThreshold}+ NPC kills` +
          (nearby.max_npc_kills > 0 ? `, busiest ${nearby.max_npc_kills}` : '') +
          (nearby.skyhooks > 0 ? `, ${nearby.skyhooks} skyhook windows` : '')}
      </div>
      {meta?.skyhooks_stale && <div className="text-amber-400">Skyhook data is out of date</div>}
    </div>
  );
};

export const NearbyActivityBadge = memo(({ solarSystemId, isWormhole, nodeClasses }: NearbyActivityBadgeProps) => {
  const summary = useNearbyActivitySummary(solarSystemId);
  const { showNodeBadge, npcThreshold } = useNearbyActivitySettings();
  const triggerClass = useMemo(() => `nearby-activity-${Math.random().toString(36).slice(2, 9)}`, []);

  if (isWormhole || !summary || !showNodeBadge) return null;

  const { sovereignty, npc_kills: npc, nearby } = summary;
  const showNearby = nearby.active_systems > 0 || nearby.skyhooks > 0;

  return (
    <>
      {sovereignty?.ticker && (
        <div className={clsx(nodeClasses.Bookmark, triggerClass, 'bg-slate-600')}>{sovereignty.ticker}</div>
      )}

      {npc && npc.last_hour > 0 && (
        <NpcKillsItem
          lastHour={npc.last_hour}
          prevHour={npc.prev_hour}
          highlight={npc.last_hour >= npcThreshold}
          className={triggerClass}
          nodeClasses={nodeClasses}
        />
      )}

      {summary.skyhooks.length > 0 && (
        <SkyhookItem summary={summary} className={triggerClass} nodeClasses={nodeClasses} />
      )}

      {showNearby && (
        <div className={clsx(nodeClasses.Bookmark, triggerClass, 'bg-indigo-700')}>
          {nearby.active_systems > 0 ? `+${nearby.active_systems}` : '•'}
        </div>
      )}

      <WdTooltip
        targetSelector={`.${triggerClass}`}
        position={TooltipPosition.top}
        content={() => <TooltipContent summary={summary} npcThreshold={npcThreshold} />}
      />
    </>
  );
});

NearbyActivityBadge.displayName = 'NearbyActivityBadge';
