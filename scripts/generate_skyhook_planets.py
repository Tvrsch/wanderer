#!/usr/bin/env python3
"""Generate priv/repo/data/skyhook_planets.json from the official EVE SDE JSONL export.

    scripts/generate_skyhook_planets.py <sde.zip | extracted SDE directory> [--out PATH]

One entry per planet with a reagent row in planetResources.jsonl:
    "<planet_id>": [solar_system_id, celestial_index, reagent_type_id, amount_per_cycle, unsecured_capacity]
"""

import argparse
import io
import json
import os
import sys
import tempfile
import zipfile

DEFAULT_OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "priv", "repo", "data", "skyhook_planets.json")


def open_member(source, name):
    if os.path.isdir(source):
        return open(os.path.join(source, name), encoding="utf-8")
    archive = zipfile.ZipFile(source)
    return io.TextIOWrapper(archive.open(name), encoding="utf-8")


def rows(source, name):
    with open_member(source, name) as f:
        for line in f:
            if line.strip():
                yield json.loads(line)


def build(source):
    build_number = next(rows(source, "_sde.jsonl")).get("buildNumber")

    reagents = {row["_key"]: row["reagent"] for row in rows(source, "planetResources.jsonl") if row.get("reagent")}

    planets = {}
    for row in rows(source, "mapPlanets.jsonl"):
        if row["_key"] in reagents:
            planets[row["_key"]] = (row["solarSystemID"], row["celestialIndex"])

    missing = sorted(set(reagents) - set(planets))
    if missing:
        raise SystemExit(f"reagent planets missing from mapPlanets.jsonl: {', '.join(map(str, missing))}")

    entries = {
        planet_id: [
            planets[planet_id][0],
            planets[planet_id][1],
            reagent["type_id"],
            reagent["amount_per_cycle"],
            reagent["unsecured_capacity"],
        ]
        for planet_id, reagent in reagents.items()
    }
    return build_number, entries


def render(entries):
    lines = [f'"{planet_id}":{json.dumps(entries[planet_id], separators=(",", ":"))}' for planet_id in sorted(entries)]
    return "{\n" + ",\n".join(lines) + "\n}\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("source", help="path to the SDE JSONL zip or its extracted directory")
    parser.add_argument("--out", default=DEFAULT_OUT)
    args = parser.parse_args()

    build_number, entries = build(args.source)
    out = os.path.abspath(args.out)

    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(out), prefix=".skyhook_planets.")
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(render(entries))
    os.chmod(tmp, 0o644)
    os.replace(tmp, out)

    print(f"SDE build {build_number}: {len(entries)} reagent planets written to {out}")


if __name__ == "__main__":
    sys.exit(main())
