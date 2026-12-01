# Nearby Activity

K-space intel on the map: for each high, low and nullsec system the node badge shows the sovereignty
holder, NPC kills in the last ESI hour with a trend arrow, raidable skyhook windows and how many active
systems lie within a few stargate jumps. The "Nearby Activity" widget lists every system within N jumps of
the character's current system (or of the selected one) with the same data per row, plus an ISK estimate of
what can be stolen from each listed skyhook.

All data comes from public ESI routes, fetched once per instance on the server and kept in memory; the
browser polls the server every 60 seconds. Nothing is stored in the database.

## Configuration

| Env var | Default | Meaning |
|---|---|---|
| `WANDERER_NEARBY_ACTIVITY_ENABLED` | `false` | Starts the fetchers and enables the badge and the widget. |
| `WANDERER_NEARBY_ACTIVITY_DATA_DIR` | unset | Directory for two snapshot files: the NPC kills history, so the 24 h sparkline survives a restart, and the skyhook raid ledger, so the value estimate does. Mount it on a volume: without it every restart starts the estimate over. |

Radius, NPC threshold and display options are per browser, in the widget settings.

## Skyhook value estimate

ESI gives the stock of a skyhook only to the corporation that owns it, so the `Value` column is an estimate
built from the public list of raidable skyhooks (`/skyhooks/raidable`, read every 5 minutes):

```
value = 0.5 * amount_per_cycle * hours since the surplus bay was last emptied * average price
```

- Half of a planet's hourly output (`amount_per_cycle` in the planet data below) goes to the surplus bay, the
  only bay a raid can take. A raid drops the whole bay; what is not stolen stays for the next window. The
  result is capped at the planet's `unsecured_capacity`.
- A raid shows in the data as an entry that leaves the list before the `end` of its window. The server
  records the time of the first reading that misses it, and takes it back if the entry returns.
- The price is `average_price` of the reagent from `/markets/prices`, read hourly.
- `467M` means a raid on that skyhook has been seen and the value counts from it. `≥432M` means none has been
  seen: the value counts from the first reading the server ever took, so the bay holds at least that much.

The column is shown while "Show the skyhook value estimate" is ticked in the widget settings. It is on by
default; a browser that saved widget settings before the column existed has it off until it is ticked.

Limits of the estimate:

- After the first start every value is a lower bound. A skyhook gets an exact value once it is seen raided;
  about one window in five is raided and a window comes every three days.
- A raid in a window that ends between two readings is not seen: the last minutes of a window, or any window
  that passes while the server is down or ESI does not answer. The value then stays too high until the next
  raid seen on that skyhook. Records are kept across such a gap.
- A skyhook that is destroyed, unanchored or switched off during its window leaves the list like a raided one.
- Whether an owner can empty the surplus bay is unknown; such a withdrawal would not be seen.
- The half split and the capacity come from CCP's descriptions and from a match with a third-party raid tool,
  not from a measurement in game.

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
