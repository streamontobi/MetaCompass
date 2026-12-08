#!/usr/bin/env python3
"""
MetaCompass - Sicherung vor dem Commit
Vergleicht den neuen Zwischenstand (Data/specs.json) mit dem zuletzt committeten.
Hat ein Lauf Daten verloren (weniger Specs, Specs ohne M+ oder Raid, fehlende Klassen-Dateien),
wird NICHT committet - der alte, funktionierende Stand bleibt und der Lauf wird rot.

Aufruf: python3 tools/check_data.py <alte specs.json> <neue specs.json>
"""
import json
import sys
from pathlib import Path


def complete(spec):
    """(hat M+, hat Raid) eines Specs."""
    mplus = bool(((spec.get("mplus") or {}).get("all") or {}).get("n"))
    raid = spec.get("raid") or {}
    raid_ok = any(((raid.get(k) or {}).get("all") or {}).get("n") for k in ("pool", "mythic", "heroic"))
    return mplus, raid_ok


def summary(state):
    specs = state.get("specs") or {}
    m = sum(1 for s in specs.values() if complete(s)[0])
    r = sum(1 for s in specs.values() if complete(s)[1])
    return len(specs), m, r


def main():
    old_path, new_path = Path(sys.argv[1]), Path(sys.argv[2])
    try:
        new = json.loads(new_path.read_text("utf-8"))
    except (OSError, ValueError) as e:
        print(f"::error::Neue Daten nicht lesbar: {e}")
        return 1
    try:
        old = json.loads(old_path.read_text("utf-8"))
    except (OSError, ValueError):
        old = {}  # erster Lauf: nichts zum Vergleichen
    n_old, m_old, r_old = summary(old)
    n_new, m_new, r_new = summary(new)
    print(f"Specs: {n_old} -> {n_new}   mit M+: {m_old} -> {m_new}   mit Raid: {r_old} -> {r_new}")
    problems = []
    if n_new < n_old:
        problems.append(f"weniger Specs als vorher ({n_old} -> {n_new})")
    if m_new < m_old:
        problems.append(f"weniger Specs mit M+-Daten ({m_old} -> {m_new})")
    if r_new < r_old:
        problems.append(f"weniger Specs mit Raid-Daten ({r_old} -> {r_new})")
    # jede Klasse braucht ihr Daten-Addon
    root = new_path.resolve().parent.parent
    sys.path.insert(0, str(root / "tools"))
    try:
        from build_data import CLASS_OF
        for tok in sorted({CLASS_OF.get(int(s)) for s in (new.get("specs") or {})} - {None}):
            d = root / "Classes" / f"MetaCompass_{tok}"
            for f in (d / "Data.lua", d / f"MetaCompass_{tok}.toc"):
                if not f.exists() or f.stat().st_size < 50:
                    problems.append(f"Datei fehlt oder ist leer: {f.relative_to(root)}")
    except ImportError as e:
        problems.append(f"build_data.py nicht ladbar: {e}")
    if problems:
        for p in problems:
            print(f"::error::Sicherung: {p} - alter Stand bleibt, nichts wird committet")
        return 1
    print("Sicherung: Daten vollständig - Commit erlaubt")
    return 0


if __name__ == "__main__":
    sys.exit(main())
