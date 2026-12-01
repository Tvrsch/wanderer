export type NearbyActivitySovereignty = {
  alliance_id: number;
  ticker: string | null;
  name: string | null;
};

export type NearbyActivitySkyhookWindow = {
  planet_id: number;
  start: string;
  end: string;
};

export type NearbyActivityNpcKills = {
  last_hour: number;
  prev_hour: number | null;
};

export type NearbyActivityNearby = {
  radius: number;
  active_systems: number;
  max_npc_kills: number;
  skyhooks: number;
};

export type NearbyActivitySystemSummary = {
  sovereignty: NearbyActivitySovereignty | null;
  npc_kills: NearbyActivityNpcKills | null;
  skyhooks: NearbyActivitySkyhookWindow[];
  nearby: NearbyActivityNearby;
};

export type NearbyActivityMeta = {
  kills_published_at: string | null;
  kills_hours: number;
  skyhooks_fetched_at: string | null;
  skyhooks_stale: boolean;
};

export type NearbyActivitySummaryRequest = {
  solar_system_ids: number[];
  radius: number;
  npc_threshold: number;
};

export type NearbyActivitySummaryReply =
  | { enabled: false }
  | {
      enabled: true;
      meta: NearbyActivityMeta;
      systems: Record<string, NearbyActivitySystemSummary>;
    };

export type NearbyActivityPocketRequest = {
  solar_system_id: number;
  radius: number;
};

export type NearbyActivityPocketSkyhook = NearbyActivitySkyhookWindow & {
  planet_name: string | null;
  reagent_type_id: number | null;
  value_estimate: number | null;
  value_lower_bound: boolean;
};

export type NearbyActivityPocketRow = {
  solar_system_id: number;
  solar_system_name: string;
  region_name: string;
  security: string;
  jumps: number;
  sovereignty: NearbyActivitySovereignty | null;
  npc_kills: (NearbyActivityNpcKills & { history: number[]; hours: number }) | null;
  ship_kills: number;
  pod_kills: number;
  skyhooks: NearbyActivityPocketSkyhook[];
};

export type NearbyActivityPocketReply =
  | { enabled: false }
  | {
      enabled: true;
      meta: NearbyActivityMeta;
      origin: number;
      rows: NearbyActivityPocketRow[];
    };

export type NearbyActivityTarget = 'location' | 'selected';

export type NearbyActivitySettings = {
  radius: number;
  npcThreshold: number;
  showNodeBadge: boolean;
  target: NearbyActivityTarget;
  onlyActive: boolean;
  showValue: boolean;
};
