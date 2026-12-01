# Nearby Activity

K-space intel on the map: for each high, low and nullsec system the node badge shows the sovereignty
holder, NPC kills in the last ESI hour with a trend arrow, raidable skyhook windows and how many active
systems lie within a few stargate jumps. The "Nearby Activity" widget lists every system within N jumps of
the character's current system (or of the selected one) with the same data per row.

All data comes from public ESI routes, fetched once per instance on the server and kept in memory; the
browser polls the server every 60 seconds. Nothing is stored in the database.

## Configuration

| Env var | Default | Meaning |
|---|---|---|
| `WANDERER_NEARBY_ACTIVITY_ENABLED` | `false` | Starts the fetchers and enables the badge and the widget. |
| `WANDERER_NEARBY_ACTIVITY_DATA_DIR` | unset | Directory for a snapshot of the NPC kills history, so the 24 h sparkline survives a restart. |

Radius, NPC threshold and display options are per browser, in the widget settings.

## Skyhook planet data

`priv/repo/data/skyhook_planets.json` maps every planet that has a skyhook reagent to
`[solar_system_id, celestial_index, reagent_type_id, amount_per_cycle, unsecured_capacity]`. It is generated
from the official SDE JSONL export and only changes when CCP changes planet resources. The committed file
comes from SDE build 3754864 (3,462 planets).

To regenerate it:

```bash
curl -LO https://developers.eveonline.com/static-data/eve-online-static-data-latest-jsonl.zip
python3 scripts/generate_skyhook_planets.py eve-online-static-data-latest-jsonl.zip
```

The script takes the zip or its extracted directory, prints the SDE build number and the planet count, and
fails without writing anything if a reagent planet is missing from `mapPlanets.jsonl`.
