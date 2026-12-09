#!/usr/bin/env python3
"""
MetaCompass - Daten-Generator
Erzeugt ../Data/Specs.lua mit Zielwerten, Gear-Check und Meta-Talentbuilds
aus den Top-100-Spielern je Spec (per --top einstellbar), getrennt nach Mythic+ und Raid.

Quellen
  - Raider.IO   (oeffentliche API)        -> Top-M+-Spieler je Spec
  - Warcraft Logs (API v2, Client-Key)      -> Top-Raid-Spieler je Spec
  - Blizzard Profile API (Client-Key)       -> echte Sekundaerwerte + Talent-Import-Code
                                               jedes gefundenen Spielers

Umgebungsvariablen
  BLIZZARD_CLIENT_ID / BLIZZARD_CLIENT_SECRET   (Pflicht, develop.battle.net)
  WCL_CLIENT_ID / WCL_CLIENT_SECRET             (optional, fuer Raid-Daten)

Beispiel
  python3 build_data.py --region eu   (Raid-Zone wird automatisch erkannt)
"""
from __future__ import annotations

import argparse
import collections
import datetime as dt
import gzip
import hashlib
import sqlite3
import threading
import json
import os
import re
import statistics
import sys
import threading
import time
import unicodedata
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import requests

TOP_N = 100  # Top-Spieler je Spec für Werte, Gear-Check und Talente (per --top einstellbar)
MIN_SCORE_PCT = 0.85  # M+: nur Spieler ab 85 % der Bestwertung des Specs (per --min-score einstellbar)
MIN_SAMPLE = 20       # ... aber immer mindestens so viele Spieler
UA = {"User-Agent": "MetaCompass-DataBuilder/1.0 (WoW addon by streamontobi)"}
RIO_KEY = os.environ.get("RIO_API_KEY", "").strip()  # optional: höheres Raider.IO-Limit

session = requests.Session()
session.headers.update(UA)
CACHE_TTL = 12 * 3600    # Ranglisten - per --cache-hours einstellbar
PROFILE_TTL = 72 * 3600  # Blizzard-Profile (Werte, Talente, Ausrüstung) - per --profile-hours einstellbar
LEGACY_CACHE = Path(__file__).with_name(".cache")   # alter Datei-Cache (wird beim Start übernommen)


def default_cache_dir():
    """tools/.cache, oder ein eigener Ort per Umgebungsvariable METACOMPASS_CACHE."""
    env = os.environ.get("METACOMPASS_CACHE")
    return Path(env) if env else LEGACY_CACHE


CACHE_DIR = default_cache_dir()
DB_NAME = "metacompass.db"


class Store:
    """Der gesamte Cache in EINER SQLite-Datei, Inhalte komprimiert.
    kv:    Schlüssel -> (Zeitpunkt, gepackter Text) - Ranglisten-Seiten und kompakte Fakten
    kills: Talente + Gear je Kill aus Warcraft Logs (dauerhaft, ändern sich nie)"""

    def __init__(self, path):
        path.parent.mkdir(parents=True, exist_ok=True)
        self.db = sqlite3.connect(str(path), check_same_thread=False, timeout=120, isolation_level=None)
        self.lock = threading.Lock()
        with self.lock:
            self.db.execute("PRAGMA journal_mode=WAL")
            self.db.execute("PRAGMA synchronous=NORMAL")
            self.db.execute("CREATE TABLE IF NOT EXISTS kv (k TEXT PRIMARY KEY, ts REAL, v BLOB)")
            self.db.execute("CREATE TABLE IF NOT EXISTS kills (k TEXT PRIMARY KEY, kind TEXT, txt TEXT, "
                            "day INTEGER, gear BLOB)")

    def get(self, k, ttl):
        with self.lock:
            row = self.db.execute("SELECT ts, v FROM kv WHERE k=?", (k,)).fetchone()
        if row and time.time() - row[0] < ttl:
            return gzip.decompress(row[1]).decode("utf-8")
        return None

    def put(self, k, text, ts=None):
        blob = gzip.compress(text.encode("utf-8"), 6)
        with self.lock:
            self.db.execute("INSERT OR REPLACE INTO kv (k, ts, v) VALUES (?, ?, ?)", (k, ts or time.time(), blob))

    def get_json(self, k, ttl):
        t = self.get(k, ttl)
        return None if t is None else json.loads(t)

    def put_json(self, k, obj, ts=None):
        self.put(k, json.dumps(obj, separators=(",", ":")), ts)

    def prune(self, short_ttl):
        """Abgelaufenes löschen: Fakten zu Run-Details 31 Tage, Kampfdaten 1 Jahr, Rest short_ttl + 1 Tag."""
        now = time.time()
        with self.lock:
            n = self.db.execute(
                "DELETE FROM kv WHERE k NOT LIKE 'keep|%' AND ts < CASE "
                "WHEN k LIKE 'wcl_fight_%' THEN ? WHEN k LIKE 'run|%' THEN ? ELSE ? END",
                (now - 365 * 86400, now - 31 * 86400, now - short_ttl - 86400)).rowcount
        return n

    def kills_load(self):
        with self.lock:
            return self.db.execute("SELECT k, kind, txt, day, gear FROM kills").fetchall()

    def kills_save(self, rows, drop_before_day):
        with self.lock:
            self.db.execute("BEGIN")
            self.db.executemany("INSERT OR REPLACE INTO kills (k, kind, txt, day, gear) VALUES (?, ?, ?, ?, ?)", rows)
            self.db.execute("DELETE FROM kills WHERE day < ?", (drop_before_day,))
            self.db.execute("COMMIT")

    def vacuum(self):
        with self.lock:
            self.db.execute("VACUUM")


STORE = None  # wird in main() geöffnet


def migrate_legacy(store):
    """Alten Datei-Cache (tools/.cache, zehntausende Dateien) einmal in die Datenbank übernehmen:
    nur, was wirklich gebraucht wird - Kill-Talente/Gear, Talent-Zuordnung, Raider.IO-Run-Fakten,
    Ranglisten-Seiten. Blizzard-Profile werden neu abgefragt (schnell), riesige Rohantworten verworfen."""
    if not LEGACY_CACHE.exists():
        return
    files = [f for f in LEGACY_CACHE.iterdir() if f.is_file() and not f.name.startswith(DB_NAME)]
    if not files:
        return
    log(f"Alter Cache: {len(files)} Dateien werden in die Datenbank übernommen ...")

    def read(f):
        data = f.read_bytes()
        return (gzip.decompress(data) if f.name.endswith(".gz") else data).decode("utf-8")

    taken = dropped = 0
    now = time.time()
    for i, f in enumerate(files, 1):
        name = f.name[:-3] if f.name.endswith(".gz") else f.name
        try:
            mt = f.stat().st_mtime
            if name.startswith("wcl_kill_talents"):
                rows = []
                for k, v in json.loads(read(f)).items():
                    gear = v[3] if len(v) > 3 and all("slot" in g for g in v[3]) else None
                    rows.append((k, v[0], v[1], v[2],
                                 gzip.compress(json.dumps(gear).encode()) if gear is not None else None))
                store.kills_save(rows, -1)
                taken += 1
            elif name.startswith("wcl_talent_nodes"):
                store.put("keep|talent_nodes", read(f))
                taken += 1
            elif "run_details" in name:
                if now - mt < 31 * 86400:
                    m = re.search(r"id_(\d+)", name)
                    facts = run_facts(json.loads(read(f)))
                    if m and facts is not None:
                        store.put_json(f"run|{m.group(1)}", facts, mt)
                        taken += 1
            elif "profile_wow_character" in name or name.endswith(".tmp"):
                dropped += 1            # Blizzard-Profile: werden als kompakte Fakten neu geholt
            else:
                txt = read(f)
                # Ranglisten MIT Talenten/Gear stecken schon in "kills" -> Rohfassung verwerfen
                if name.startswith("wcl_") and '"gear"' in txt:
                    dropped += 1
                else:
                    store.put(name, txt, mt)
                    taken += 1
        except (OSError, ValueError, UnicodeDecodeError, EOFError, gzip.BadGzipFile):
            dropped += 1
        try:
            f.unlink()
        except OSError:
            pass
        if i % 5000 == 0:
            log(f"  {i}/{len(files)} ...")
    log(f"Alter Cache übernommen: {taken} Einträge, {dropped} verworfen - alte Dateien gelöscht")
    store.prune(365 * 86400)
    store.vacuum()


# --------------------------------------------------------------------------- helpers
def log(*a):
    print(*a, file=sys.stderr, flush=True)


def slugify(s: str) -> str:
    s = unicodedata.normalize("NFKD", s).encode("ascii", "ignore").decode()
    s = s.lower().replace("'", "").strip()
    return re.sub(r"[^a-z0-9]+", "-", s).strip("-")


def camel(s: str) -> str:
    """'Death Knight' -> 'DeathKnight' (Warcraft-Logs-Schreibweise)."""
    return re.sub(r"[^A-Za-z]", "", s.title())


class RateLimiter:
    def __init__(self, per_sec: float):
        self.interval = 1.0 / per_sec
        self.lock = threading.Lock()
        self.next = 0.0

    def wait(self):
        with self.lock:
            now = time.monotonic()
            if now < self.next:
                time.sleep(self.next - now)
            self.next = max(now, self.next) + self.interval


_errors_shown = set()


def _note_error(url, e):
    host = url.split("/")[2]
    if host not in _errors_shown:
        _errors_shown.add(host)
        log(f"  Verbindungsproblem zu {host}: {str(e)[:120]} - versuche erneut")


def cached_get(url, params=None, headers=None, limiter=None, ttl=None, as_text=False, store=True):
    """GET mit Cache in der Datenbank. store=False: nicht speichern (große Rohantworten, aus denen
    nur Fakten gemerkt werden)."""
    ttl = CACHE_TTL if ttl is None else ttl
    key = re.sub(r"[^A-Za-z0-9]+", "_", url + json.dumps(params or {}, sort_keys=True))[-180:]
    raw = STORE.get(key, ttl) if store else None
    if RIO_KEY and "raider.io/api/v1/" in url:  # nur die offizielle API kennt den Schlüssel
        # API-Schlüssel erst NACH dem Cache-Schlüssel anhängen - er landet so nie im Cache
        params = {**(params or {}), "access_key": RIO_KEY}
    if raw is not None:
        return raw if as_text else json.loads(raw)
    for attempt in range(5):
        if limiter:
            limiter.wait()
        try:
            r = session.get(url, params=params, headers=headers, timeout=30)
        except (requests.ConnectionError, requests.Timeout) as e:
            _note_error(url, e)
            time.sleep(1.5 * (attempt + 1))
            continue
        if r.status_code == 429:
            time.sleep(2 + attempt * 3)
            continue
        if r.status_code == 404:
            return None
        r.raise_for_status()
        if store:
            STORE.put(key, r.text)
        return r.text if as_text else r.json()
    raise requests.ConnectionError(f"{url}: nach 5 Versuchen keine Verbindung")


# --------------------------------------------------------------------------- Blizzard
class Blizzard:
    def __init__(self, region: str):
        cid, sec = os.environ.get("BLIZZARD_CLIENT_ID"), os.environ.get("BLIZZARD_CLIENT_SECRET")
        if not cid or not sec:
            sys.exit("BLIZZARD_CLIENT_ID / BLIZZARD_CLIENT_SECRET fehlen.")
        r = session.post("https://oauth.battle.net/token", data={"grant_type": "client_credentials"},
                         auth=(cid, sec), timeout=30)
        r.raise_for_status()
        self.token = r.json()["access_token"]
        self.region = region
        self.limiter = RateLimiter(25)  # Blizzard erlaubt 100/s und 36.000/h

    def get(self, region, path, namespace):
        url = f"https://{region}.api.blizzard.com{path}"
        # Profile (riesig) nicht roh speichern - Profiles merkt sich nur die ausgewerteten Fakten
        return cached_get(url, params={"namespace": f"{namespace}-{region}", "locale": "en_US"},
                          headers={"Authorization": f"Bearer {self.token}"}, limiter=self.limiter,
                          store=namespace != "profile")

    def specs(self):
        """Alle spielbaren Specs mit ID, Klassen- und Specname (englisch)."""
        idx = self.get(self.region, "/data/wow/playable-specialization/index", "static")
        out = []
        for s in idx["character_specializations"]:
            d = self.get(self.region, f"/data/wow/playable-specialization/{s['id']}", "static")
            if not d or "playable_class" not in d:
                continue
            href = ((d.get("spec_talent_tree") or {}).get("key") or {}).get("href", "")
            m = re.search(r"talent-tree/(\d+)/playable-specialization/(\d+)", href)
            out.append({
                "id": d["id"],
                "spec": d["name"],
                "class": d["playable_class"]["name"],
                "role": d.get("role", {}).get("type", ""),
                "tree": int(m.group(1)) if m else None,
            })
        return out

    def talent_map(self, spec):
        """Talentbaum des Specs von Blizzard: {talentID: (nodeID, Wahl 0/1/2)} und alle Knoten-IDs.
        Wahl = Position bei Wahltalenten (choice_of_tooltips), 0 = kein Wahltalent."""
        if not spec.get("tree"):
            return {}, set(), {}
        d = self.get(self.region, f"/data/wow/talent-tree/{spec['tree']}/playable-specialization/{spec['id']}",
                     "static") or {}
        nodes = list(d.get("class_talent_nodes") or []) + list(d.get("spec_talent_nodes") or [])
        hero_of = {}
        for h in d.get("hero_talent_trees") or []:
            for hn in h.get("hero_talent_nodes") or []:
                if hn.get("id"):
                    hero_of[hn["id"]] = h.get("name") or str(h.get("id"))
            nodes += list(h.get("hero_talent_nodes") or [])
        self._hero_of = hero_of
        tmap, node_ids = {}, set()
        for n in nodes:
            nid = n.get("id")
            if not nid:
                continue
            node_ids.add(nid)
            for rk in n.get("ranks") or []:
                tip = rk.get("tooltip")
                if tip and (tip.get("talent") or {}).get("id"):
                    tmap[tip["talent"]["id"]] = (nid, 0)
                for i, ch in enumerate(rk.get("choice_of_tooltips") or [], 1):
                    tid = (ch.get("talent") or {}).get("id")
                    if tid:
                        tmap[tid] = (nid, i)
        return tmap, node_ids, hero_of

    def character(self, region, realm, name, spec_id):
        """Liefert ({'stats':{...}, 'code':str, 'hero':str}, None) oder (None, Grund)."""
        realm, name = slugify(realm), name.lower()
        base = f"/profile/wow/character/{realm}/{requests.utils.quote(name)}"
        try:
            st = self.get(region, base + "/statistics", "profile")
            sp = self.get(region, base + "/specializations", "profile")
        except requests.HTTPError as e:
            return None, f"HTTP {e.response.status_code if e.response is not None else '?'}"
        if not st or not sp:
            return None, "Profil nicht gefunden (404)"
        active = (sp.get("active_specialization") or {}).get("id")
        if active != spec_id:
            return None, "spielt gerade anderen Spec"
        stats = {
            "crit": _rating(st, "melee_crit", "spell_crit", "ranged_crit"),
            "haste": _rating(st, "melee_haste", "spell_haste", "ranged_haste"),
            "mastery": _rating(st, "mastery"),
            "vers": _rating(st, "versatility"),
        }
        # Primärwert = höchster der drei (effektiver Wert aus dem Profil)
        prim = [(st.get(k) or {}).get("effective") for k in ("strength", "agility", "intellect")]
        prim = [v for v in prim if isinstance(v, (int, float))]
        if any(v is None for v in stats.values()):
            return None, "Werte fehlen im Profil"
        items, gear = [], []
        try:
            eq = self.get(region, base + "/equipment", "profile") or {}
            for it in eq.get("equipped_items") or []:
                slot = (it.get("slot") or {}).get("type")
                iid = (it.get("item") or {}).get("id")
                if not iid or slot in ("SHIRT", "TABARD"):
                    continue
                items.append(iid)
                ench = None
                for e in it.get("enchantments") or []:
                    if (e.get("enchantment_slot") or {}).get("type", "PERMANENT") == "PERMANENT" and e.get("enchantment_id"):
                        # Name: "Enchanted: Radiant Mastery" -> "Radiant Mastery" (Ersatz, falls kein Rezept-Item)
                        name = re.sub(r"^[^:]*:\s*", "", e.get("display_string") or "").strip()
                        ench = (e["enchantment_id"], (e.get("source_item") or {}).get("id") or 0, name)
                        break
                gems = [(sk.get("item") or {}).get("id") for sk in it.get("sockets") or []]
                crafted = bool(it.get("modified_crafting_stat"))
                # Verzierungen: Effekte hergestellter Items (Zauber-ID -> im Spiel auf Deutsch)
                emb = sorted({(sp.get("spell") or {}).get("id") for sp in it.get("spells") or []} - {None}) if crafted else []
                # Itemstufe und Werte wie bei den Top-Spielern: Bonus-IDs + gewählte Handwerks-Werte
                bonus = ":".join(str(b) for b in it.get("bonus_list") or [])
                cstats = ":".join(str(m.get("id")) for m in it.get("modified_crafting_stat") or [] if m.get("id"))
                gear.append({"slot": slot, "id": iid, "ench": ench, "gems": [g for g in gems if g],
                             "crafted": crafted, "emb": emb, "b": bonus, "m": cstats})
        except requests.RequestException:
            pass  # Ausrüstung ist optional
        code, hero = None, None
        for s in sp.get("specializations", []):
            if (s.get("specialization") or {}).get("id") != spec_id:
                continue
            for lo in s.get("loadouts", []):
                if lo.get("is_active"):
                    code = lo.get("talent_loadout_code")
                    hero = ((lo.get("selected_hero_talent_tree") or {}).get("name"))
        stats["primary"] = max(prim) if prim else None
        return {"stats": stats, "code": code, "hero": hero, "items": items, "gear": gear}, None


def _rating(st, *keys):
    for k in keys:
        v = st.get(k)
        if isinstance(v, dict):
            v = v.get("rating", v.get("rating_normalized"))
        if isinstance(v, (int, float)):
            return v
    return None


# --------------------------------------------------------------------------- Raider.IO
def find_loadout(obj, depth=0):
    """Sucht in einem Raider.IO-Rostereintrag nach dem Talent-Importstring des Runs."""
    if depth > 4:
        return None
    if isinstance(obj, dict):
        for k, v in obj.items():
            if k in ("loadout", "loadoutText", "loadout_text", "talentLoadoutText") and isinstance(v, str) and len(v) > 20:
                return v
        for v in obj.values():
            r = find_loadout(v, depth + 1)
            if r:
                return r
    elif isinstance(obj, list):
        for v in obj:
            r = find_loadout(v, depth + 1)
            if r:
                return r
    return None


def rio_season(expansion_id: int, slug: str):
    d = cached_get("https://raider.io/api/v1/mythic-plus/static-data", {"expansion_id": expansion_id})
    seasons = d.get("seasons", [])
    if slug != "auto":
        season = next((s for s in seasons if s["slug"] == slug), None) or {"slug": slug, "dungeons": []}
    else:
        now = dt.datetime.now(dt.timezone.utc).isoformat()
        live = [s for s in seasons if ((s.get("starts") or {}).get("eu") or "9") <= now]
        season = (live or seasons)[0]
    dungeons = [{"slug": x["slug"], "name": x["name"], "short": x.get("short_name", ""),
                 "id": x.get("challenge_mode_id") or x.get("id"), "zone": x.get("id")}
                for x in season.get("dungeons", [])]
    return season["slug"], dungeons


def rio_player_key(c):
    """(region, realm-slug, name) aus einem Raider.IO-Charakter, bevorzugt aus dem Profilpfad."""
    m = re.match(r"/characters/([a-z]+)/([^/]+)/([^/?#]+)", c.get("path") or "")
    if m:
        return (m.group(1).lower(), slugify(requests.utils.unquote(m.group(2))),
                requests.utils.unquote(m.group(3)).lower())
    reg = c.get("region") or {}
    realm = c.get("realm") or {}
    return ((reg.get("slug") or reg.get("short_name") or "").lower(),
            slugify(realm.get("slug") or realm.get("name") or ""), (c.get("name") or "").lower())


def rio_spec_ranking(season, spec, limiter, max_pages=40):
    """Raider.IO-Spec-Rangliste (wie auf der Website): die besten Spieler des Specs nach Score.
    Liefert [(key, aktueller Talentcode, {zoneId: keystoneRunId})] ohne China."""
    out, seen, best = [], set(), None
    for page in range(max_pages):
        try:
            d = cached_get("https://raider.io/api/mythic-plus/rankings/specs",
                           {"region": "world", "season": season, "class": slugify(spec["class"]),
                            "spec": slugify(spec["spec"]), "page": page}, limiter=limiter)
        except requests.RequestException as e:
            log(f"  Raider.IO Rangliste {spec['spec']} Seite {page}: {e}")
            break
        ranked = (((d or {}).get("rankings")) or {}).get("rankedCharacters") or []
        if not ranked:
            break
        for r in ranked:
            # Seltene Specs: nur Spieler bis MIN_SCORE_PCT der Bestwertung, damit die Liste nicht
            # zu weit nach unten rutscht - mindestens aber MIN_SAMPLE Spieler
            score = r.get("score")
            if isinstance(score, (int, float)):
                best = best or score
                if score < best * MIN_SCORE_PCT and len(out) >= MIN_SAMPLE:
                    log(f"  Raider.IO Rangliste {spec['spec']}: Schluss bei Wertung {score:.0f} "
                        f"(< {MIN_SCORE_PCT:.0%} von {best:.0f}) - {len(out)} Spieler")
                    return out
            c = r.get("character") or {}
            key = rio_player_key(c)
            if key[0] not in BLIZZ_REGIONS or not all(key) or key in seen:
                continue
            seen.add(key)
            runs = {x.get("zoneId"): x.get("keystoneRunId") for x in (r.get("runs") or []) if x.get("keystoneRunId")}
            out.append((key, c.get("talentLoadoutText") or find_loadout(c), runs))
        if len(out) >= TOP_N * 3:  # Puffer für Dungeon-Auffüllung
            break
    return out


_run_cache = {}


def run_facts(d):
    """Aus einer Run-Detail-Antwort nur das Nötige: {"region|realm|name": Talentcode}."""
    if not isinstance(d, dict):
        return None
    out = {}
    for m in d.get("roster") or []:
        key = rio_player_key(m.get("character") or {})
        code = find_loadout(m)
        if all(key) and code:
            out["|".join(key)] = code
    return out


def rio_run_loadout(season, run_id, key, limiter):
    """Talentcode, den ein Spieler in genau diesem Run gespielt hat."""
    if run_id not in _run_cache:
        facts = STORE.get_json(f"run|{run_id}", 30 * 86400)
        if facts is None:
            try:
                d = cached_get("https://raider.io/api/v1/mythic-plus/run-details",
                               {"season": season, "id": run_id}, limiter=limiter, store=False)
                facts = run_facts(d)
                if facts is not None:
                    STORE.put_json(f"run|{run_id}", facts)
            except requests.RequestException:
                facts = None
        _run_cache[run_id] = facts
    return (_run_cache[run_id] or {}).get("|".join(key))


def rio_collect(season, specs, dungeon, max_pages, limiter):
    max_pages = min(max_pages, 100)  # Raider.IO liefert höchstens 100 Seiten
    """Top-Runs durchgehen; pro Spec die ersten 50 eindeutigen Spieler mit ggf. Run-Talentcode."""
    by_key = {(camel(s["class"]), camel(s["spec"])): s["id"] for s in specs}
    found = collections.defaultdict(list)   # sid -> [(playerKey, codeOrNone)]
    seen = collections.defaultdict(set)
    for page in range(max_pages):
        try:
            d = cached_get("https://raider.io/api/v1/mythic-plus/runs",
                           {"season": season, "region": "world", "dungeon": dungeon, "page": page}, limiter=limiter)
        except requests.RequestException as e:
            log(f"  Raider.IO {dungeon} Seite {page}: {e}")
            break
        rankings = (d or {}).get("rankings") or []
        if not rankings:
            break
        for rk in rankings:
            for m in (rk.get("run") or {}).get("roster", []):
                c = m.get("character") or {}
                sid = by_key.get((camel((c.get("class") or {}).get("name", "")),
                                  camel((c.get("spec") or {}).get("name", ""))))
                if not sid or len(found[sid]) >= TOP_N:
                    continue
                key = rio_player_key(c)
                if key[0] not in BLIZZ_REGIONS:  # z. B. China: keine öffentliche Blizzard-API
                    continue
                if not all(key) or key in seen[sid]:
                    continue
                seen[sid].add(key)
                found[sid].append((key, find_loadout(m)))
        if all(len(found[s["id"]]) >= TOP_N for s in specs):
            break
    full = sum(len(found[s["id"]]) >= TOP_N for s in specs)
    if len(specs) <= 3:
        detail = ", ".join(f"{s['spec']} {len(found[s['id']])}" for s in specs)
        log(f"  Raider.IO {dungeon}: {detail} Spieler (Seiten: {page + 1})")
    else:
        log(f"  Raider.IO {dungeon}: {full}/{len(specs)} Specs mit {TOP_N} Spielern")
    return found


# --------------------------------------------------------------------------- Warcraft Logs
GEAR_KEYS = ("id", "slot", "itemLevel", "bonusIDs", "permanentEnchant", "setID")


def compact_gear(r):
    """Ausrüstung eines Kills aus der Rangliste - nur die nützlichen Felder, egal wie WCL sie verschachtelt.
    Wird pro Kill dauerhaft gespeichert, damit sie später ohne neue Abfrage auswertbar ist."""
    gear = r.get("gear") or (r.get("combatantInfo") or {}).get("gear")
    if not isinstance(gear, list):
        return None
    out = []
    for idx, g in enumerate(gear):
        if not isinstance(g, dict) or not g.get("id"):
            continue
        e = {k: g[k] for k in GEAR_KEYS if g.get(k) not in (None, "", [])}
        e.setdefault("slot", idx)  # WCL: Position in der Liste = Slot (0 = Kopf ... 17 = Wappenrock)
        gems = [x.get("id") for x in g.get("gems") or [] if isinstance(x, dict) and x.get("id")]
        if gems:
            e["gems"] = gems
        out.append(e)
    return out


class LimitReached(Exception):
    """Warcraft-Logs-Limit erreicht und es soll nicht gewartet werden (automatischer Lauf)."""


# Automatischer Lauf (GitHub Actions): bei WCL-Limit nicht warten, sondern aufhören -
# der nächste stündliche Lauf macht an derselben Stelle weiter
# Höchstlaufzeit (Minuten): danach sauber aufhören statt vom Workflow abgebrochen zu werden
START = time.time()
MAX_MINUTES = float(os.environ.get("METACOMPASS_MAX_MINUTES", "0") or 0)


def out_of_time(extra=0):
    return MAX_MINUTES > 0 and (time.time() - START + extra) > MAX_MINUTES * 60


AUTOMATIC = bool(os.environ.get("GITHUB_ACTIONS") or os.environ.get("METACOMPASS_AUTO")) \
    and not os.environ.get("METACOMPASS_WAIT")  # METACOMPASS_WAIT=1: auch automatisch am Limit warten


class WCL:
    def __init__(self, max_fights):
        cid, sec = os.environ.get("WCL_CLIENT_ID"), os.environ.get("WCL_CLIENT_SECRET")
        self.ok = bool(cid and sec)
        self.fights = {}           # (report, fight) -> {name_lower: nodesString}
        # (report, fight, name_lower) -> ("entries", Text) aus der Rangliste. Talente eines Kills ändern sich
        # nie -> dauerhaft gespeichert, so muss eine Rangliste nur für NEUE Kills mit Talenten geladen werden
        self.rank_talents, self.kill_seen, self.kill_gear, self.dirty = {}, {}, {}, set()
        for k, kind, txt, day, gear in STORE.kills_load():
            try:
                code, fight, name = k.split("|", 2)
                kk = (code, int(fight), name)
            except ValueError:
                continue
            self.rank_talents[kk] = (kind, txt)
            self.kill_seen[kk] = day
            if gear:
                self.kill_gear[kk] = json.loads(gzip.decompress(gear))
        nodes = STORE.get_json("keep|talent_nodes", 1e12) or {}
        self.id_node = {int(k): v for k, v in nodes.items()}  # Talent-ID (WCL) -> [nodeID, entryID]
        self.combat_info = True    # Talente direkt in der Rangliste anfragen
        self.last_error = ""
        self._diag_done = False
        self.fight_budget = max_fights
        self.calls = 0
        self.exhausted = False
        if not self.ok:
            return
        r = session.post("https://www.warcraftlogs.com/oauth/token",
                         data={"grant_type": "client_credentials"}, auth=(cid, sec), timeout=30)
        r.raise_for_status()
        self.token = r.json()["access_token"]
        self.limiter = RateLimiter(2)

    def q(self, query, variables, ttl=None, cache_only=False, valid=None, tag="", store=True):
        """GraphQL-Abfrage mit Festplatten-Cache.
        - Leere oder fehlerhafte Antworten werden NIE gespeichert (sonst fehlen Specs dauerhaft).
        - Bei erschöpftem Stundenlimit (HTTP 429 oder Limit-Fehler im GraphQL) wird gewartet.
        - valid(data) -> False: Antwort unbrauchbar, wird nicht gespeichert."""
        ttl = CACHE_TTL if ttl is None else ttl
        key = "wcl_" + (tag + "_" if tag else "") + hashlib.sha1(
            json.dumps([query, variables], sort_keys=True).encode()).hexdigest()
        raw = STORE.get(key, ttl) if store else None
        if raw is not None:
            cached = json.loads(raw)
            if cached and (valid is None or valid(cached)):
                return cached
        if cache_only:
            return None
        waited = 0

        def wait(reason):
            nonlocal waited
            if AUTOMATIC or out_of_time(60):
                raise LimitReached(reason)
            if waited == 0:
                log(f"  WCL {reason} - warte, bis Warcraft Logs wieder antwortet (max. ~1 Std.) ...")
            if waited >= 75 * 60:
                log("  WCL antwortet seit 75 Min. nicht - diese Abfrage wird übersprungen")
                return False
            time.sleep(60)
            waited += 60
            return True

        while True:
            self.limiter.wait()
            try:
                r = session.post("https://www.warcraftlogs.com/api/v2/client",
                                 json={"query": query, "variables": variables},
                                 headers={"Authorization": f"Bearer {self.token}"}, timeout=60)
            except (requests.ConnectionError, requests.Timeout):
                time.sleep(10)
                continue
            if r.status_code == 429 or r.status_code >= 500:
                if wait("Stundenlimit erreicht" if r.status_code == 429 else f"Serverfehler {r.status_code}"):
                    continue
                return {}
            r.raise_for_status()
            try:
                j = r.json()
            except ValueError:
                if wait("lieferte keine gültige Antwort"):
                    continue
                return {}
            errors = j.get("errors")
            data = j.get("data") or {}
            if errors:
                msg = json.dumps(errors, ensure_ascii=False)[:300]
                if re.search(r"rate|limit|points|throttl|too many", msg, re.I):
                    # Nur warten, wenn das Stundenbudget wirklich aufgebraucht ist - sonst ist es ein
                    # normaler Fehler, dessen Text zufällig "limit" o. ä. enthält
                    # "no database points remaining" ist ein eigenes Datenbank-Budget von Warcraft Logs,
                    # das rateLimitData nicht zeigt -> echtes Limit, warten
                    db_limit = re.search(r"database points", msg, re.I)
                    pts = self.points()
                    if db_limit:
                        if wait("Datenbank-Limit erreicht"):
                            continue
                        return {}
                    if pts and pts[0] < 0.95 * pts[1]:
                        log(f"  WCL-Fehler (kein Limit, {pts[0]:.0f}/{pts[1]} Pkt verbraucht): {msg[:200]}")
                        self.last_error = msg
                        return data
                    if wait(f"Limit erreicht ({pts[0]:.0f}/{pts[1]} Pkt)" if pts else "Limit erreicht"):
                        continue
                    return {}
                self.last_error = msg
                return data  # echter Fehler (z. B. unbekanntes Feld) - nicht speichern
            if waited:
                log("  WCL antwortet wieder, weiter geht's")
            self.calls += 1
            if self.calls % 50 == 0:
                self.check_budget()
            if store and data and (valid is None or valid(data)):
                STORE.put(key, json.dumps(data, separators=(",", ":")))
            return data

    def save_kills(self, keep_days=45):
        """Neue/geänderte Kills in die Datenbank; Kills, die 45 Tage in keiner Rangliste auftauchten, fallen raus."""
        today = int(time.time() // 86400)
        rows = []
        for k in self.dirty:
            if k not in self.rank_talents:
                continue
            kind, txt = self.rank_talents[k]
            gear = self.kill_gear.get(k)
            rows.append((f"{k[0]}|{k[1]}|{k[2]}", kind, txt, self.kill_seen.get(k, today),
                         gzip.compress(json.dumps(gear).encode()) if gear is not None else None))
        STORE.kills_save(rows, today - keep_days)
        self.dirty.clear()

    def points(self):
        """(verbraucht, Limit) dieser Stunde - für das Punkte-Log je Spec."""
        if not self.ok:
            return None
        try:
            self.limiter.wait()
            r = session.post("https://www.warcraftlogs.com/api/v2/client",
                             json={"query": "{rateLimitData{limitPerHour pointsSpentThisHour}}"},
                             headers={"Authorization": f"Bearer {self.token}"}, timeout=30)
            d = ((r.json().get("data") or {}).get("rateLimitData")) or {}
            return d["pointsSpentThisHour"], d["limitPerHour"]
        except (requests.RequestException, ValueError, KeyError, TypeError):
            return None

    @staticmethod
    def spent(before, after):
        """Punkte zwischen zwei Messungen; bei Stundenwechsel(n) nur grob (Untergrenze)."""
        if not before or not after:
            return None
        return after[0] - before[0] if after[0] >= before[0] else after[0]

    def check_budget(self):
        """Kampf-Talente nur bis 60 % des Stundenbudgets - der Rest bleibt für die Ranglisten.
        Nach dem stündlichen Reset werden wieder Kampf-Talente gelesen."""
        try:
            self.limiter.wait()
            r = session.post("https://www.warcraftlogs.com/api/v2/client",
                             json={"query": "{rateLimitData{limitPerHour pointsSpentThisHour}}"},
                             headers={"Authorization": f"Bearer {self.token}"}, timeout=30)
            d = ((r.json().get("data") or {}).get("rateLimitData")) or {}
        except (requests.RequestException, ValueError):
            return
        if not d:
            return
        low = d["pointsSpentThisHour"] > 0.6 * d["limitPerHour"]
        if low and not self.exhausted:
            log("  WCL-Punktebudget knapp - Boss-Talente vorerst aus der Blizzard-API (Ranglisten laufen weiter)")
        self.exhausted = low

    def current_raid_zone(self):
        """Neueste laufende Raid-Zone der aktuellen Erweiterung (ohne PTR/Beta/M+)."""
        d = self.q("{worldData{expansions{id name zones{id name frozen difficulties{id} encounters{id}}}}}", {})
        exps = sorted(((d.get("worldData") or {}).get("expansions")) or [], key=lambda e: e["id"], reverse=True)
        for exp in exps:
            zones = []
            for z in exp.get("zones") or []:
                name = z.get("name", "")
                diffs = {x["id"] for x in (z.get("difficulties") or [])}
                if z.get("frozen") or re.search(r"PTR|Beta|Mythic\+|Dungeon|Delve", name, re.I):
                    continue
                if 5 in diffs and len(z.get("encounters") or []) >= 3:
                    zones.append(z)
            if zones:
                z = max(zones, key=lambda z: z["id"])
                log(f"  WCL-Zone automatisch: {z['name']} (ID {z['id']})")
                return z["id"]
        return 0

    def encounters(self, zone_id):
        d = self.q("query($z:Int){worldData{zone(id:$z){name encounters{id name}}}}", {"z": zone_id})
        z = (d.get("worldData") or {}).get("zone") or {}
        return z.get("name", ""), z.get("encounters") or []

    def rankings(self, enc_id, spec, difficulty):
        """Top-Spieler eines Bosses (je Seite 100); weitere Seiten, bis TOP_N verwertbare Spieler da sind.
        Mit includeCombatantInfo liefert Warcraft Logs die Talente des Kills gleich mit - dann sind
        keine teuren Einzelabfragen pro Kampf nötig (gemerkt in self.rank_talents)."""
        def query(combat):
            return ("query($e:Int,$c:String,$s:String,$m:CharacterRankingMetricType,$d:Int,$p:Int)"
                    "{worldData{encounter(id:$e){characterRankings(className:$c,specName:$s,metric:$m,"
                    "difficulty:$d,page:$p,externalBuffs:Exclude"   # nur Kills ohne fremde Buffs (PI, Augmentation ...)
                    + (",includeCombatantInfo:true" if combat else "") + ")}}}")

        def valid(d):
            cr = (((d.get("worldData") or {}).get("encounter") or {}).get("characterRankings"))
            if isinstance(cr, str):
                try:
                    cr = json.loads(cr)
                except ValueError:
                    return False
            return isinstance(cr, dict) and isinstance(cr.get("rankings"), list) and len(cr["rankings"]) > 0

        def fetch(page, combat):
            vars_ = {"e": enc_id, "c": camel(spec["class"]), "s": camel(spec["spec"]),
                     "m": "hps" if spec["role"] == "HEALER" else "dps", "d": difficulty, "p": page}
            d = self.q(query(combat), vars_, valid=valid, store=not combat)  # mit Talenten: steckt in "kills"
            if combat and getattr(self, "last_error", "") and "includeCombatantInfo" in self.last_error:
                log("  WCL kennt includeCombatantInfo hier nicht - Talente weiter einzeln pro Kampf")
                self.combat_info, self.last_error = False, ""
                return None
            cr = (((d.get("worldData") or {}).get("encounter") or {}).get("characterRankings")) or {}
            if isinstance(cr, str):
                cr = json.loads(cr)
            return cr

        def ident(r):
            sv, rep = r.get("server") or {}, r.get("report") or {}
            key = ((sv.get("region") or "").lower(), slugify(sv.get("name", "")), r.get("name", "").lower())
            return key, rep.get("code"), rep.get("fightID")

        today = int(time.time() // 86400)
        out, seen = [], set()
        for page in range(1, 5):
            # günstig: Rangliste ohne Talente (reicht, um Änderungen zu erkennen)
            cr = fetch(page, False)
            rows = cr.get("rankings", [])
            if page == 1 and not rows:
                log(f"  WCL: keine Rangliste für {spec['spec']} (Boss {enc_id}, Schwierigkeit {difficulty})"
                    + (f" - {self.last_error[:120]}" if getattr(self, "last_error", "") else ""))
                self.last_error = ""
            take = []
            for r in rows:
                key, code, fight = ident(r)
                if all(key) and key[0] in BLIZZ_REGIONS and key not in seen and len(out) + len(take) < TOP_N:
                    seen.add(key)
                    take.append((key, code, fight))
            # teuer nur, wenn auf dieser Seite Kills ohne bekannte Talente stehen
            new = [t for t in take if (t[1], t[2], t[0][2]) not in self.rank_talents
                   or (t[1], t[2], t[0][2]) not in self.kill_gear]
            if new and self.combat_info:
                full = fetch(page, True)
                for r in (full or {}).get("rankings", []):
                    key, code, fight = ident(r)
                    nodes = self._ranking_talents(r)
                    if nodes and all(key):
                        self.rank_talents[(code, fight, key[2])] = nodes
                        gear = compact_gear(r)
                        if gear is not None:
                            self.kill_gear[(code, fight, key[2])] = gear
                        self.dirty.add((code, fight, key[2]))
            for key, code, fight in take:
                kk = (code, fight, key[2])
                if self.kill_seen.get(kk) != today:
                    self.kill_seen[kk] = today
                    self.dirty.add(kk)
            out += take
            if len(out) >= TOP_N or not cr.get("hasMorePages"):
                break
        return out

    def _ranking_talents(self, r):
        """Talente aus einem Ranglisten-Eintrag -> ("nodes"|"entries", Text) oder None.
        Das genaue Format ist nicht dokumentiert: einmal ins Log schreiben, dann vorsichtig lesen."""
        tal = r.get("talents") or (r.get("combatantInfo") or {}).get("talentTree") or r.get("talentTree")
        if not self._diag_done:
            self._diag_done = True
            sample = tal[:2] if isinstance(tal, list) else tal
            log(f"  [WCL-Format] Felder je Eintrag: {sorted(r.keys())}")
            log(f"  [WCL-Format] Talente (Beispiel): {json.dumps(sample, ensure_ascii=False)[:300]}")
            gear = r.get("gear")
            if isinstance(gear, list) and gear:
                log(f"  [WCL-Format] Gear: {len(gear)} Einträge, Beispiel: "
                    f"{json.dumps(gear[0], ensure_ascii=False)[:400]}")
        if not isinstance(tal, list):
            return None
        nodes, entries = [], []
        for t in tal:
            if not isinstance(t, dict):
                continue
            node = t.get("nodeID") or t.get("nodeId")
            entry = t.get("id") or t.get("entryID") or t.get("talentID")
            rank = t.get("rank") or t.get("points") or 1
            if node and entry:
                nodes.append((int(node), int(entry), int(rank)))
            elif entry:
                entries.append((int(entry), int(rank)))
        if nodes:
            return ("nodes", ";".join(f"{n}:{e}:{k}" for n, e, k in sorted(nodes)))
        if entries:
            # Rangliste liefert nur talentID + points: das Addon ordnet sie im Spiel den Knoten zu
            return ("entries", ";".join(f"{e}:{k}" for e, k in sorted(entries)))
        return None

    def fight_talents(self, code, fight, force=False):
        """Talentbaum aller Spieler eines Kampfes (CombatantInfo) - genau der Build, der dort gespielt wurde.
        Nebenbei wird die Zuordnung Talent-ID -> Knoten gelernt (für die Talente aus den Ranglisten)."""
        k = (code, fight)
        if k in self.fights:
            return self.fights[k]
        if not code or not fight:
            return None
        limited = not force and (self.exhausted or len(self.fights) >= self.fight_budget)
        q = ("query($c:String,$f:Int){reportData{report(code:$c){"
             "masterData{actors(type:\"Player\"){id name}}"
             "events(fightIDs:[$f],dataType:CombatantInfo,startTime:0,endTime:999999999999,limit:100){data}}}}")
        # Talente eines Kills ändern sich nie -> ein Jahr im Cache; bei knappem Budget nur aus dem Cache
        d = self.q(q, {"c": code, "f": fight}, ttl=365 * 86400, cache_only=limited, tag="fight")
        if d is None:
            return None
        rep = ((d.get("reportData") or {}).get("report")) or {}
        names = {a["id"]: a["name"].lower() for a in ((rep.get("masterData") or {}).get("actors") or [])}
        out = {}
        for ev in ((rep.get("events") or {}).get("data") or []):
            tree = ev.get("talentTree") or []
            nm = names.get(ev.get("sourceID"))
            if nm and tree:
                parts = sorted((int(t["nodeID"]), int(t["id"]), int(t.get("rank", 1))) for t in tree
                               if t.get("nodeID") and t.get("id"))
                out[nm] = ";".join(f"{n}:{e}:{r}" for n, e, r in parts)
                for n, e, _ in parts:
                    self.id_node[e] = [n, e]
        self.fights[k] = out
        if out:
            STORE.put("keep|talent_nodes", json.dumps(self.id_node))
        return out


# --------------------------------------------------------------------------- aggregation
def merge(*sources):
    """Spieler aus mehreren Quellen abwechselnd zusammenführen."""
    out, seen = [], set()
    lists = [list(s) for s in sources if s]
    i = 0
    while lists and len(out) < TOP_N * 2:
        progressed = False
        for lst in lists:
            if i < len(lst):
                progressed = True
                if lst[i] not in seen:
                    seen.add(lst[i])
                    out.append(lst[i])
        if not progressed:
            break
        i += 1
    return out


BLIZZ_REGIONS = {"us", "eu", "kr", "tw"}
STABLE_REASONS = {"spielt gerade anderen Spec", "Profil nicht gefunden (404)", "Werte fehlen im Profil"}


class Profiles:
    """Blizzard-Profile im Speicher halten (dieselben Spieler tauchen in vielen Listen auf)."""

    def __init__(self, blizz, region):
        self.blizz, self.region, self.mem = blizz, region, {}
        self.reasons = collections.Counter()
        self.counted = set()  # jeden Spieler pro Bericht nur einmal zählen

    def get(self, key, spec_id):
        k = (key, spec_id)
        if k not in self.mem:
            reg, realm, name = key
            reg = (reg or self.region).lower()
            if reg not in BLIZZ_REGIONS:
                # China (cn) hat keine öffentliche Blizzard-API -> Spieler überspringen
                self.mem[k] = None
                self.reasons[f"Region {reg} nicht abfragbar"] += 1
                return None
            fk = f"prof|{reg}|{realm}|{name}|{spec_id}"
            hit = STORE.get_json(fk, PROFILE_TTL)
            if hit is not None:
                res, why = hit.get("res"), hit.get("why")
                # JSON kennt keine Tupel: Verzauberung (id, Rezept, Name) wieder als Tupel
                for g in (res or {}).get("gear") or []:
                    if isinstance(g.get("ench"), list):
                        g["ench"] = tuple(g["ench"])
            else:
                try:
                    res, why = self.blizz.character(reg or self.region, realm, name, spec_id)
                    if res or why in STABLE_REASONS:  # vorübergehende Fehler nicht merken
                        STORE.put_json(fk, {"res": res, "why": why})  # nur kompakte Fakten
                except requests.RequestException as e:
                    res, why = None, f"Netzwerkfehler ({type(e).__name__})"
            self.mem[k] = res
            if (k, spec_id) not in self.counted:
                self.counted.add((k, spec_id))
                self.reasons["ok" if res else why] += 1
        return self.mem[k]

    def many(self, keys, spec_id):
        with ThreadPoolExecutor(10) as ex:  # Blizzard-Limiter (25/s) begrenzt weiterhin
            return list(ex.map(lambda k: self.get(k, spec_id), keys))

    def report(self, label=None):
        if self.reasons and label:
            log(f"    Blizzard-Profile {label}: " + ", ".join(f"{k}: {v}" for k, v in self.reasons.most_common()))
        self.reasons.clear()
        self.counted.clear()


# Raid: Ausrüstung beim Kill je Spieler (aus der Warcraft-Logs-Rangliste), Schlüssel = (Region, Realm, Name)
KILL_GEAR = {}
# Warcraft-Logs-Slot (0-basiert) -> Blizzard-Slot
WCL_SLOT = ["HEAD", "NECK", "SHOULDER", "SHIRT", "CHEST", "WAIST", "LEGS", "FEET", "WRIST", "HANDS",
            "FINGER_1", "FINGER_2", "TRINKET_1", "TRINKET_2", "BACK", "MAIN_HAND", "OFF_HAND", "TABARD"]
GEAR_MATCH = 0.75  # so viel des Kill-Gears muss das Profil noch tragen, sonst anderes Setup


def kill_ids(gear):
    return {_int(g["id"]) for g in gear if g.get("slot") not in (3, 17)}


def _int(x):
    """WCL liefert Zahlen teils als Text ("8017") - einheitlich als Zahl."""
    try:
        return int(x)
    except (TypeError, ValueError):
        return 0


def kill_row(gear, look):
    """Kill-Gear ins Format der Blizzard-Profile; Namen, Handwerks-Werte und Verzierungen aus den Profilen."""
    out = []
    for g in gear:
        slot = g.get("slot")
        name = WCL_SLOT[slot] if isinstance(slot, int) and 0 <= slot < len(WCL_SLOT) else None
        if not name or name in ("SHIRT", "TABARD"):
            continue
        iid = _int(g["id"])
        eid = _int(g.get("permanentEnchant"))
        ench = look["ench"].get(eid, (eid, 0, "")) if eid else None
        m = look["m"][iid].most_common(1)[0][0] if look["m"].get(iid) else ""
        out.append({"slot": name, "id": iid, "ench": ench, "gems": [_int(x) for x in g.get("gems") or [] if _int(x)],
                    "crafted": iid in look["crafted"], "emb": look["emb"].get(iid, []),
                    "b": ":".join(str(x) for x in g.get("bonusIDs") or []), "m": m})
    return out


def stats_block(prof, spec_id, players, use_kill=False):
    """Zielwerte (Median) aus den Blizzard-Profilen, Gear-Check aus dem Gear der Spieler.
    Raid (use_kill): Gear aus dem Kill selbst; Profile, deren Gear deutlich vom Kill abweicht
    (anderes Setup), zählen nicht für die Zielwerte."""
    profs = prof.many(players, spec_id)
    rows, gear_rows, dropped = [], [], 0
    look = {"ench": {}, "m": collections.defaultdict(collections.Counter), "emb": {}, "crafted": set()}
    for r in profs:
        for g in (r or {}).get("gear") or []:
            if g.get("ench"):
                look["ench"][g["ench"][0]] = tuple(g["ench"])
            if g.get("m"):
                look["m"][g["id"]][g["m"]] += 1
            if g.get("emb"):
                look["emb"][g["id"]] = g["emb"]
            if g.get("crafted"):
                look["crafted"].add(g["id"])
    for key, r in zip(players, profs):
        kg = KILL_GEAR.get(key) if use_kill else None
        if r and len(rows) < TOP_N:
            ids = kill_ids(kg) if kg else None
            if ids and len(ids & set(r.get("items") or [])) < GEAR_MATCH * len(ids):
                dropped += 1
            else:
                rows.append(r)
        if len(gear_rows) < TOP_N:
            kr = kill_row(kg, look) if kg else None
            if kr and len(kr) >= 8:   # Kill-Gear brauchbar (Slots erkannt) - sonst Profil
                gear_rows.append({"gear": kr, "items": list(kill_ids(kg))})
            elif r:
                gear_rows.append(r)
    if dropped:
        log(f"    Gear-Abgleich: {dropped} Profile mit anderem Setup als beim Kill nicht für die Zielwerte")
    if not rows:
        return None, []
    med = {k: int(statistics.median(r["stats"][k] for r in rows)) for k in ("crit", "haste", "mastery", "vers")}
    total = sum(med.values()) or 1
    prim = [r["stats"].get("primary") for r in rows if r["stats"].get("primary")]
    ratio = {k: round(v / total, 4) for k, v in med.items()}
    if prim:
        med["primary"] = int(statistics.median(prim))
    # Meta-Items: Anteil der Top-Spieler, die ein Item tragen (ab 8 %)
    grows = gear_rows or rows
    cnt = collections.Counter(i for r in grows for i in set(r.get("items") or []))
    items = {i: round(c / len(grows), 2) for i, c in cnt.items() if c / len(grows) >= 0.08}
    out = {"n": len(rows), "stats": med, "ratio": ratio, "items": items}
    out.update(gear_block(grows))
    return out, rows


SLOT_GROUP = {"FINGER_1": "FINGER", "FINGER_2": "FINGER", "TRINKET_1": "TRINKET", "TRINKET_2": "TRINKET"}


def gear_block(rows):
    """Meta-Ausrüstung: meistgetragene Items je Slot, Meta-Verzauberung je Slot, Meta-Edelsteine."""
    n = len(rows)
    items, crafted, enchants, gems = (collections.defaultdict(collections.Counter), set(),
                                      collections.defaultdict(collections.Counter), collections.Counter())
    embs = collections.defaultdict(collections.Counter)  # Slot-Gruppe -> Verzierung (Zauber-ID) -> Spieler
    variants = collections.defaultdict(collections.Counter)  # Item -> (Bonus-IDs, Handwerks-Werte) -> Anzahl
    for r in rows:
        seen_items, seen_ench, seen_gems, seen_emb = set(), set(), set(), set()
        for g in r.get("gear") or []:
            grp = SLOT_GROUP.get(g["slot"], g["slot"])
            if (grp, g["id"]) not in seen_items:
                seen_items.add((grp, g["id"]))
                items[grp][g["id"]] += 1
            if g["crafted"]:
                crafted.add(g["id"])
            if g.get("b") or g.get("m"):
                variants[g["id"]][(g.get("b") or "", g.get("m") or "")] += 1
            if g["ench"] and (grp, g["ench"]) not in seen_ench:
                seen_ench.add((grp, g["ench"]))
                enchants[grp][g["ench"]] += 1
            for e in g.get("emb") or []:
                if (grp, e) not in seen_emb:
                    seen_emb.add((grp, e))
                    embs[grp][e] += 1
            for gem in g["gems"]:
                if gem not in seen_gems:
                    seen_gems.add(gem)
                    gems[gem] += 1
    gear = {}
    for grp, cnt in items.items():
        top = 6 if grp in ("FINGER", "TRINKET") else 4  # 2 bzw. 1 Zeile + Alternativen im Hover
        lst = []
        for i, c in cnt.most_common(top):
            if c / n < 0.05:
                continue
            e = {"id": i, "s": round(c / n, 2), **({"c": True} if i in crafted else {})}
            if variants[i]:
                b, m = variants[i].most_common(1)[0][0]  # häufigste Variante (Itemstufe/Werte)
                if b:
                    e["b"] = b
                if m:
                    e["m"] = m
            lst.append(e)
        if lst:
            gear[grp] = lst
    ench = {}
    for grp, cnt in enchants.items():
        (eid, scroll, name), c = cnt.most_common(1)[0]
        if c / n >= 0.2:
            ench[grp] = {"id": eid, "item": scroll, "s": round(c / n, 2), **({"name": name} if name else {})}
    gem_list = [{"id": g, "s": round(c / n, 2)} for g, c in gems.most_common(3) if c / n >= 0.1]
    emb = {grp: [{"id": e, "s": round(c / n, 2)} for e, c in cnt.most_common(3) if c / n >= 0.1]
           for grp, cnt in embs.items()}
    out = {"gear": gear, "ench": ench, "gems": gem_list}
    emb = {k: v for k, v in emb.items() if v}
    if emb:
        out["emb"] = emb
    return out if gear else {}


# Talentcode ohne Spiel lesen: Bitstrom wie Blizzards ExportUtil (6 Bit je Zeichen, niedrigstes Bit zuerst)
_B64 = {c: i for i, c in enumerate("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")}


def parse_code(code):
    """-> {Knotenposition: (Rang, Wahl)} der gewählten Talente, oder None."""
    bits = []
    for ch in code.strip():
        v = _B64.get(ch)
        if v is not None:
            bits += [(v >> b) & 1 for b in range(6)]
    pos = 0

    def take(n):
        nonlocal pos
        if pos + n > len(bits):
            raise EOFError
        v = 0
        for k in range(n):
            v |= bits[pos] << k
            pos += 1
        return v

    try:
        version = take(8)
        take(16)
        take(128)
        out, i = {}, 0
        while pos < len(bits):
            if take(1):
                purchased = take(1) if version >= 2 else 1
                rank, choice = -1, 0
                if purchased:
                    if take(1):
                        rank = take(6)
                    if take(1):
                        choice = take(2) + 1
                if purchased:
                    out[i] = (rank, choice)
            i += 1
    except EOFError:
        pass
    return out if out else None


def _features(kind, val):
    if kind == "code":
        f = parse_code(val)
        return frozenset(f.items()) if f else None
    if kind == "entries":
        parts = [p.split(":") for p in val.split(";") if p]
        return frozenset((int(e), int(k)) for e, k in parts) or None
    parts = [p.split(":") for p in val.split(";") if p]
    return frozenset((int(n), (int(r), int(e))) for n, e, r in parts) or None


HERO_SPLIT = 12  # so viele abweichende Talente trennen zwei Heldentalentbäume


def hero_of_nodes(features, hero_nodes):
    """Heldentalentbaum eines Builds: der Baum, aus dem die meisten gewählten Knoten stammen."""
    cnt = collections.Counter(hero_nodes[n] for n, _ in features if n in hero_nodes)
    return cnt.most_common(1)[0][0] if cnt else None


def top_builds(entries, hero_fn=None):
    """Mehrheits-Build je Heldentalentbaum.
    Statt exakt gleicher Codes zu zählen (ein anderes Talent = neuer Build), werden die Spieler nach
    Heldentalentbaum gruppiert. Je Gruppe wird der echte Spieler-Build gewählt, der der Mehrheit am
    nächsten liegt. share = Anteil der Gruppe, agree = wie viele seiner Talente die Gruppe im Schnitt teilt."""
    entries = [e for e in entries if e and e[1]]
    if not entries:
        return [], 0
    kind = collections.Counter(k for k, _ in entries).most_common(1)[0][0]
    rows = []
    for k, v in entries:
        if k == kind:
            f = _features(k, v)
            if f:
                rows.append((v, f))
    n = len(rows)
    if not n:
        return [], 0

    def dist(a, b):
        return len(a ^ b)

    def medoid(group):
        # Kandidaten auf 60 begrenzen (gleichmäßig verteilt) - gleiches Ergebnis, ein Bruchteil der Rechenzeit
        cand = group if len(group) <= 60 else group[::max(1, len(group) // 60)]
        return min(cand, key=lambda x: sum(dist(x[1], y[1]) for y in group))

    heroes = [hero_fn(f) for _, f in rows] if (hero_fn and kind == "nodes") else None
    if heroes and all(heroes):
        # exakt: Gruppen = Heldentalentbäume laut Blizzard-Talentbaum
        by = collections.defaultdict(list)
        for r, h in zip(rows, heroes):
            by[h].append(r)
        groups = list(by.values())
    else:
        # ohne Knoten-IDs (z. B. M+-Codes): Heldentalentbäume unterscheiden sich in >= 12 Talenten
        m1 = medoid(rows)
        far = max(rows, key=lambda x: dist(x[1], m1[1]))
        meds = [m1, far] if dist(far[1], m1[1]) >= HERO_SPLIT else [m1]
        groups = [rows]
        for _ in range(4):
            groups = [[] for _ in meds]
            for r in rows:
                groups[min(range(len(meds)), key=lambda i: dist(r[1], meds[i][1]))].append(r)
            groups = [g for g in groups if g]
            meds = [medoid(g) for g in groups]

    out = []
    for g in groups:
        votes = collections.Counter(item for _, f in g for item in f)
        majority = frozenset(item for item, c in votes.items() if c * 2 > len(g))
        rep = min(g, key=lambda x: dist(x[1], majority))
        agree = statistics.mean(len(f & rep[1]) / max(1, len(rep[1])) for _, f in g)
        out.append({kind: rep[0], "share": round(len(g) / n, 3), "agree": round(agree, 3), "n": len(g)})
    out.sort(key=lambda b: -b["share"])
    return out[:3], n


def sub_block(label_id, name, entries, extra=None, hero_fn=None):
    builds, n = top_builds(entries, hero_fn=hero_fn)
    if not builds:
        return None
    b = {"id": label_id, "name": name, "n": n, "builds": builds}
    if extra:
        b.update(extra)
    return b


# --------------------------------------------------------------------------- Lua output
def lua(v, ind=0):
    pad = "  " * ind

    def key(k):
        return f"[{k}]" if isinstance(k, int) else (k if re.fullmatch(r"[A-Za-z_]\w*", k) else f"[{json.dumps(k)}]")

    if isinstance(v, (dict, list)):
        if not v:
            return "{}"
        parts = [f"{key(k)} = {lua(x, ind + 1)}" for k, x in v.items()] if isinstance(v, dict) \
            else [lua(x, ind + 1) for x in v]
        inline = "{ " + ", ".join(parts) + " }"
        if len(inline) <= 100 and "\n" not in inline:  # kurze Tabellen in eine Zeile
            return inline
        return "{\n" + "\n".join(f"{pad}  {p}," for p in parts) + f"\n{pad}}}"
    if isinstance(v, bool):
        return "true" if v else "false"
    if v is None:
        return "nil"
    if isinstance(v, (int, float)):
        return repr(v)
    return json.dumps(str(v), ensure_ascii=False)


# --------------------------------------------------------------------------- main
# Datenformat des Skripts: bei neuen Feldern hochzählen -> betroffene Specs werden beim nächsten Lauf
# automatisch neu berechnet (kein --force nötig)
DATA_FORMAT = 7
# M+-Stand: wird diese Zahl erhöht, läuft M+ beim nächsten Lauf sofort (statt erst nach 20 Std.)
MPLUS_REV = 2


def fingerprint(*parts):
    """Kurzer Fingerabdruck der Ranglisten: gleiche Spieler/Kills = gleicher Abdruck (Reihenfolge egal)."""
    items = sorted(json.dumps(p, sort_keys=True, default=str) for part in parts for p in part)
    return hashlib.sha1("\n".join(items).encode()).hexdigest()[:16]


def build_mplus(a, specs, prof, season, dungeons, on_spec=None, unchanged=None):
    limiter = RateLimiter(10 if RIO_KEY else 4)  # mit API-Schlüssel erlaubt Raider.IO deutlich mehr
    if RIO_KEY:
        log("Raider.IO mit API-Schlüssel (schneller)")
    per = {d["slug"]: rio_collect(season, specs, d["slug"], a.rio_dungeon_pages, limiter) for d in dungeons}
    out = {}
    for s in specs:
        sid = s["id"]
        details_left = a.rio_details_max  # Budget je Spec, damit späte Specs nicht leer ausgehen
        ranked = rio_spec_ranking(season, s, limiter)
        log(f"  Raider.IO Rangliste {s['spec']}: {len(ranked)} Spieler (ohne CN)")
        if not ranked:
            # Rangliste nicht abrufbar (Fehler/Störung): alten Stand behalten statt mit halben Daten zu überschreiben
            log(f"  M+  {s['class']:>13} {s['spec']:<14} Rangliste fehlt - alter Stand bleibt")
            continue
        fp = fingerprint([k for k, _, _ in ranked[:TOP_N * 2]],
                         *[[k for k, _ in per[d["slug"]].get(sid, [])] for d in dungeons])
        if unchanged and unchanged(sid, fp):
            log(f"  M+  {s['class']:>13} {s['spec']:<14} unverändert - übernommen")
            continue

        def code_of(key, run_code):
            if run_code:
                return ("code", run_code)
            p = prof.get(key, sid)
            return ("code", p["code"]) if p and p.get("code") else None

        dun_blocks, pooled = [], []
        for d in dungeons:
            found = list(per[d["slug"]].get(sid, []))
            have = {k for k, _ in found}
            # Seltene Specs: mit den Runs der Ranglisten-Spieler in diesem Dungeon auffüllen
            for key, _, runs in ranked:
                if len(found) >= TOP_N or details_left <= 0:
                    break
                run_id = runs.get(d.get("zone"))
                if key in have or not run_id:
                    continue
                if run_id not in _run_cache:
                    details_left -= 1
                code = rio_run_loadout(season, run_id, key, limiter)
                if code:
                    found.append((key, code))
                    have.add(key)
            entries = [code_of(k, c) for k, c in found[:TOP_N]]
            pooled += entries
            blk = sub_block(d["id"], d["name"], entries, {"short": d["short"]})
            if blk:
                dun_blocks.append(blk)
            log(f"    {d['short'] or d['name']}: {len(found[:TOP_N])} Runs")

        players = [k for k, _, _ in ranked]
        st, rows = stats_block(prof, sid, players)
        prof.report(f"M+ {s['spec']} ({len(players)} Spieler)")
        if not st:
            log(f"  M+  {s['class']} {s['spec']}: keine verwertbaren Profile")
            continue
        if len([e for e in pooled if e]) < 10:  # zu wenig Run-Daten -> aktuelle Builds der Rangliste
            pooled = [("code", c) for _, c, _ in ranked[:TOP_N] if c]
        st["builds"], _ = top_builds(pooled)
        out[sid] = {"all": st, "dungeons": dun_blocks}
        if on_spec:
            on_spec(sid, out[sid], fp)  # Zwischenstand sofort speichern
        log(f"  M+  {s['class']:>13} {s['spec']:<14} n={st['n']:>2}  Dungeons={len(dun_blocks)}")
    return out


def ensure_talent_mapping(wcl, spec, ranks_all):
    """Sorgt dafür, dass JEDE Talent-ID aus den Ranglisten dieses Specs einem Knoten zugeordnet ist.
    Fehlt etwas, werden gezielt Kämpfe abgefragt, deren Spieler genau diese Talente gewählt haben.
    Rückgabe: Anteil zugeordneter IDs (1.0 = alles)."""
    need, holders = set(), {}
    for ranks in ranks_all:
        for key, rep, fight in ranks:
            t = wcl.rank_talents.get((rep, fight, key[2]))
            if t and t[0] == "entries":
                for x in t[1].split(";"):
                    if x:
                        i = int(x.split(":")[0])
                        need.add(i)
                        holders.setdefault(i, []).append((rep, fight))
    if not need:
        return 1.0
    asked = set()
    for _ in range(25):  # höchstens 25 gezielte Kämpfe pro Spec
        missing = [i for i in need if i not in wcl.id_node]
        if not missing:
            break
        # Kampf wählen, der die meisten fehlenden Talente abdeckt
        score = collections.Counter(f for i in missing for f in holders[i] if f not in asked)
        if not score:
            break
        fight = score.most_common(1)[0][0]
        asked.add(fight)
        wcl.fight_talents(*fight, force=True)
    have = sum(1 for i in need if i in wcl.id_node) / len(need)
    log(f"  Talent-Zuordnung {spec['spec']}: {have:.1%} von {len(need)} Talent-IDs"
        + (f" ({len(asked)} Kämpfe nachgeladen)" if asked else ""))
    return have


def map_entries(wcl, e):
    """("entries", "id:punkte;...") -> ("nodes", "nodeID:entryID:rank;...") - nur wenn ALLE IDs zugeordnet sind,
    sonst None (ein unvollständiger Build verfälscht den Median nicht)."""
    if not e or e[0] != "entries":
        return e
    # Mehrstufige Knoten (z. B. Apex-Talente unten im Spec-Baum) liefert Warcraft Logs als mehrere
    # Talent-IDs mit je 1 Punkt -> Punkte je Knoten zusammenzählen, sonst stünde dort nur 1 Rang
    ranks, entry = {}, {}
    for x in e[1].split(";"):
        if not x:
            continue
        i, pts = (int(v) for v in x.split(":"))
        m = wcl.id_node.get(i)
        if not m:
            return None
        n, en = m[0], m[1]
        ranks[n] = ranks.get(n, 0) + pts
        entry[n] = min(entry.get(n, en), en)  # erste Stufe als Eintrag
    return ("nodes", ";".join(f"{n}:{entry[n]}:{ranks[n]}" for n in sorted(ranks)))


def pts_text(wcl, before):
    """ '  WCL 640 Pkt' - verbrauchte Warcraft-Logs-Punkte dieser Spec (bei Stundenwechsel Untergrenze)."""
    after = wcl.points()
    n = WCL.spent(before, after)
    if n is None:
        return ""
    return f"  WCL {n:.0f} Pkt" + (" (+Stundenwechsel)" if after[0] < before[0] else "")


def build_raid(a, specs, prof, wcl, encounters, difficulty, on_spec=None, unchanged=None, players_out=None):
    out = {}
    for s in specs:
        sid = s["id"]
        boss_blocks, pooled, lists = [], [], []
        pts0 = wcl.points()
        # erst alle Ranglisten (günstig), dann prüfen, ob sich überhaupt etwas geändert hat
        all_ranks = [(e, wcl.rankings(e["id"], s, difficulty)) for e in reversed(encounters)]
        if players_out is not None:  # für den gemeinsamen Mythisch+HC-Pool der Zielwerte
            players_out[sid] = merge(*[[k for k, _, _ in r] for _, r in all_ranks])
        # Gear beim Kill je Spieler (letzter Boss zuerst = aktuellstes Gear)
        for _, ranks in all_ranks:
            for key, rep, fight in ranks:
                g = wcl.kill_gear.get((rep, fight, key[2]))
                if g and key not in KILL_GEAR:
                    KILL_GEAR[key] = g
        fp = fingerprint(*[[(k, rep, fight) for k, rep, fight in r] for _, r in all_ranks])
        if unchanged and unchanged(sid, fp):
            log(f"  Raid[{difficulty}] {s['class']:>13} {s['spec']:<14} unverändert - übernommen"
                + pts_text(wcl, pts0))
            wcl.save_kills()
            continue
        ensure_talent_mapping(wcl, s, [r for _, r in all_ranks])
        _, _, hero_nodes = prof.blizz.talent_map(s)
        hero_fn = (lambda f: hero_of_nodes(f, hero_nodes)) if hero_nodes else None
        for e, ranks in all_ranks:  # letzter Boss zuerst: dort spielen die besten Raider
            lists.append([k for k, _, _ in ranks])
            entries = []
            for key, rep, fight in ranks:
                direct = wcl.rank_talents.get((rep, fight, key[2]))   # direkt aus der Rangliste
                if direct:
                    entries.append(map_entries(wcl, direct))           # None, falls nicht vollständig zuordenbar
                    continue
                t = wcl.fight_talents(rep, fight)                     # sonst einzeln pro Kampf
                nodes = t.get(key[2]) if t else None
                if nodes:
                    entries.append(("nodes", nodes))
                else:
                    p = prof.get(key, sid)
                    entries.append(("code", p["code"]) if p and p.get("code") else None)
            pooled += entries
            blk = sub_block(e["id"], e["name"], entries, hero_fn=hero_fn)
            if blk:
                boss_blocks.append(blk)
        boss_blocks.reverse()  # wieder in Raid-Reihenfolge
        players = merge(*lists)
        st, rows = stats_block(prof, sid, players, use_kill=True)
        prof.report(f"Raid[{difficulty}] {s['spec']} ({len(players)} Spieler)")
        if not st:
            log(f"  Raid[{difficulty}] {s['class']} {s['spec']}: keine verwertbaren Profile")
            continue
        if len([e for e in pooled if e]) < 10:
            pooled = [("code", r["code"]) for r in rows if r.get("code")]
        st["builds"], _ = top_builds(pooled, hero_fn=hero_fn)
        out[sid] = {"all": st, "bosses": boss_blocks}
        if on_spec:
            on_spec(sid, out[sid], fp)  # Zwischenstand sofort speichern
        wcl.save_kills()
        log(f"  Raid[{difficulty}] {s['class']:>13} {s['spec']:<14} n={st['n']:>2}  Bosse={len(boss_blocks)}"
            + pts_text(wcl, pts0))
    return out


def build_raid_pool(specs, prof, myth_players, hc_players, on_spec=None):
    """Raid-Zielwerte und Gear-Check aus EINEM Pool: zuerst alle mythischen Spieler, aufgefüllt mit
    den besten HC-Spielern bis TOP_N. Nach einem Content-Update z. B. 3 x Mythisch + 97 x HC -
    mit jedem neuen Kill verschiebt es sich automatisch Richtung Mythisch."""
    for s in specs:
        sid = s["id"]
        myth = myth_players.get(sid) or []
        seen = set(myth)
        pool = myth + [p for p in (hc_players.get(sid) or []) if p not in seen]
        if not pool:
            continue
        st, rows = stats_block(prof, sid, pool, use_kill=True)
        prof.report()  # Zähler leeren (Pool-Profile sind schon bei Mythisch/HC gezählt)
        if not st:
            continue
        # wie viele der verwendeten Profile aus Mythisch stammen
        key_of = {id(r): p for p, r in zip(pool, prof.many(pool, sid)) if r}
        st["mythic"] = sum(1 for r in rows if key_of.get(id(r)) in seen)
        if on_spec:
            on_spec(sid, {"all": st})
        log(f"  Raid-Pool    {s['class']:>13} {s['spec']:<14} n={st['n']:>3}  "
            f"davon Mythisch {st['mythic']}, HC {st['n'] - st['mythic']}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--region", default="eu", help="Region für Blizzard-Static-Daten (eu/us)")
    ap.add_argument("--expansion", type=int, default=11, help="Raider.IO expansion_id (Midnight = 11)")
    ap.add_argument("--season", default="auto", help="Raider.IO Season-Slug oder 'auto'")
    ap.add_argument("--rio-dungeon-pages", type=int, default=30, help="max. Seiten Top-Runs je Dungeon (max. 100)")
    ap.add_argument("--rio-details-max", type=int, default=1000,
                    help="max. neue Run-Details je Spec zum Auffüllen der Dungeons (8 x 100 = 800 reichen)")
    ap.add_argument("--wcl-zone", default="auto", help="Warcraft-Logs-Zone-ID des Raids oder 'auto'")
    ap.add_argument("--wcl-max-fights", type=int, default=2500, help="max. Kämpfe, aus denen Talente gelesen werden")
    ap.add_argument("--top", type=int, default=100,
                    help="Top-Spieler je Spec für Werte, Gear-Check und Talente (Standard 100)")
    ap.add_argument("--min-score", type=float, default=85,
                    help="M+: nur Spieler ab diesem Prozentsatz der Bestwertung des Specs (Standard 85)")
    ap.add_argument("--cache-hours", type=float, default=12,
                    help="wie lange Ranglisten/Profile im Cache gelten (lokal z. B. 72)")
    ap.add_argument("--profile-hours", type=float, default=72,
                    help="wie lange Blizzard-Profile im Cache gelten (Standard 72)")
    ap.add_argument("--refresh-days", type=int, default=7,
                    help="unveränderte Specs spätestens nach so vielen Tagen trotzdem neu berechnen")
    ap.add_argument("--force", action="store_true", help="alle Specs neu berechnen, auch unveränderte")
    ap.add_argument("--only", default="", help="nur diese Spec-IDs, kommagetrennt (zum Testen)")
    ap.add_argument("--parts", default="auto",
                    help="auto (Standard): M+ höchstens alle 20 Std., Raid immer; oder mplus / raid / mplus,raid; "
                         "write = nichts abfragen, nur die Dateien aus dem Zwischenstand neu schreiben")
    ap.add_argument("--raid-class", default="auto",
                    help="auto (Standard): Klassen der Reihe nach ab der gemerkten Stelle - automatisch "
                         "(GitHub) bis zum WCL-Limit, lokal alle mit Warten; oder Klassennamen, "
                         "kommagetrennt (z. B. Warlock,Warrior) - ändert die Rotation nicht")
    ap.add_argument("--out", default=str(Path(__file__).resolve().parent.parent / "Data" / "Specs.lua"))
    ap.add_argument("--state", default=str(Path(__file__).resolve().parent.parent / "Data" / "specs.json"),
                    help="Zwischenstand (alle Ergebnisse), wird nach jedem Spec aktualisiert")
    a = ap.parse_args()
    global CACHE_TTL, PROFILE_TTL, TOP_N, MIN_SCORE_PCT
    TOP_N = a.top
    MIN_SCORE_PCT = a.min_score / 100
    CACHE_TTL = int(a.cache_hours * 3600)
    PROFILE_TTL = int(a.profile_hours * 3600)
    if a.force:
        a.refresh_days = 0
    global STORE
    short = max(CACHE_TTL, PROFILE_TTL)
    STORE = Store(CACHE_DIR / DB_NAME)
    migrate_legacy(STORE)
    n = STORE.prune(short)
    if n:
        log(f"Cache aufgeräumt: {n} abgelaufene Einträge gelöscht")
        if n > 5000:
            STORE.vacuum()
    db = CACHE_DIR / DB_NAME
    log(f"Cache: {db} ({db.stat().st_size / 1e6:.0f} MB)")

    blizz = Blizzard(a.region)
    global SCROLL_RESOLVER
    SCROLL_RESOLVER = make_scroll_resolver(blizz)
    prof = Profiles(blizz, a.region)
    # nach Klasse und Spec sortiert: Death Knight Blood, Death Knight Frost, ... Warrior Protection
    specs = sorted(blizz.specs(), key=lambda s: (s["class"], s["spec"]))
    CLASS_OF.update({s["id"]: class_token(s["class"]) for s in specs})  # für die Klassen-Dateien
    if a.only:
        ids = {int(x) for x in a.only.split(",")}
        specs = [s for s in specs if s["id"] in ids]
    parts = {x.strip().lower() for x in a.parts.split(",") if x.strip()}
    if parts == {"write"}:
        # nichts abfragen, nur Specs.lua + Klassen-Dateien aus dem Zwischenstand neu schreiben
        state = load_state(a.state)
        write_outputs(state, a.out, a.state)
        log(f"Fertig (nur geschrieben): {a.out}")
        return

    season, dungeons = rio_season(a.expansion, a.season)
    log(f"Raider.IO Season {season}: {', '.join(d['short'] or d['name'] for d in dungeons)}")


    # Zwischenstand: Data/specs.json hält alle Ergebnisse. Nach jedem fertigen Spec wird sie
    # aktualisiert und Specs.lua daraus neu geschrieben. Noch nicht bearbeitete Specs behalten
    # ihre alten Daten - ein Abbruch oder --only verliert also nichts.
    state = load_state(a.state)
    state["season"] = season

    fps = state.setdefault("fp", {})
    today = dt.date.today()

    def saver(part, sub=None):
        def save(sid, value, fp=None):
            e = state["specs"].setdefault(sid, {})
            if sub:
                e.setdefault(part, {})[sub] = value
            else:
                e[part] = value
            if fp:
                fps[f"{sid}:{part}:{sub or ''}"] = {"h": fp, "d": today.isoformat(), "v": DATA_FORMAT}
            write_outputs(state, a.out, a.state)
        return save

    def checker(part, sub=None):
        """True = gleiche Ranglisten wie beim letzten Mal und jünger als --refresh-days -> übernehmen."""
        def unchanged(sid, fp):
            old = fps.get(f"{sid}:{part}:{sub or ''}")
            e = state["specs"].get(sid, {})
            have = (e.get(part) or {}).get(sub) if sub else e.get(part)
            if not old or not have or old.get("h") != fp or old.get("v") != DATA_FORMAT:
                return False
            age = (today - dt.date.fromisoformat(old["d"])).days
            return age < a.refresh_days
        return unchanged

    if "auto" in parts:
        # M+ einmal am Tag reicht; Raid läuft in jedem Lauf weiter (Klasse für Klasse)
        last = STORE.get_json("keep|mplus_at", 1e12) or {}
        due = time.time() - last.get("t", 0) > 20 * 3600 or last.get("rev") != MPLUS_REV
        parts = {"raid"} | ({"mplus"} if due else set())
    log(f"{len(specs)} Specs, diesmal: {', '.join(sorted(parts))}" + (" (automatisch)" if AUTOMATIC else ""))
    if "mplus" in parts:
        log("Mythic+ ...")
        build_mplus(a, specs, prof, season, dungeons, on_spec=saver("mplus"), unchanged=checker("mplus"))
        STORE.put_json("keep|mplus_at", {"t": time.time(), "rev": MPLUS_REV})  # im Cache, damit specs.json nur bei echten Änderungen wechselt
        write_outputs(state, a.out, a.state)

    if "raid" not in parts:
        write_outputs(state, a.out, a.state)
        log(f"Fertig: {a.out}")
        return

    wcl = WCL(a.wcl_max_fights)
    zone = 0
    try:
        if wcl.ok:
            zone = wcl.current_raid_zone() if str(a.wcl_zone) in ("auto", "", "0") else int(a.wcl_zone)
        raid_name, encounters = wcl.encounters(zone) if (wcl.ok and zone) else (None, [])
    except LimitReached:
        log("WCL-Limit erreicht - Raid folgt im nächsten Lauf")
        zone = 0
    if wcl.ok and zone:
        state["raid"] = raid_name
        log(f"Raid {raid_name}: {len(encounters)} Bosse")
        # Klasse für Klasse (alphabetisch): Mythisch, HC und Pool je Klasse am Stück
        classes = sorted({s["class"] for s in specs})
        auto = a.raid_class.lower() == "auto"
        if auto:
            # Rotation ab der gemerkten Stelle einmal rundherum. Automatisch (GitHub): bis das
            # WCL-Limit erreicht ist, der nächste Lauf macht dort weiter. Lokal: alle, mit Warten.
            start = (STORE.get_json("keep|rotation", 1e12) or {}).get("next", 0) % len(classes)
            todo = classes[start:] + classes[:start]
        else:
            want = {x.strip().lower() for x in a.raid_class.split(",") if x.strip()}
            todo = [c for c in classes if c.lower() in want]
            if not todo:
                sys.exit(f"Unbekannte Klasse '{a.raid_class}'. Möglich: {', '.join(classes)}")
        for cls in todo:
            if out_of_time():
                log(f"Laufzeit erreicht - {cls} folgt im nächsten Lauf")
                break
            cs = [s for s in specs if s["class"] == cls]
            log(f"Raid: {cls} ({classes.index(cls) + 1}/{len(classes)})")
            myth_players, hc_players = {}, {}
            try:
                build_raid(a, cs, prof, wcl, encounters, 5, on_spec=saver("raid", "mythic"),
                           unchanged=checker("raid", "mythic"), players_out=myth_players)
                build_raid(a, cs, prof, wcl, encounters, 4, on_spec=saver("raid", "heroic"),
                           unchanged=checker("raid", "heroic"), players_out=hc_players)
            except LimitReached:
                wcl.save_kills()
                log(f"  {'Laufzeit' if out_of_time(60) else 'WCL-Limit'} erreicht - {cls} wird im nächsten Lauf "
                    f"fortgesetzt (Fertiges ist gespeichert)")
                break
            build_raid_pool(cs, prof, myth_players, hc_players, on_spec=saver("raid", "pool"))
            if auto:
                STORE.put_json("keep|rotation", {"next": (classes.index(cls) + 1) % len(classes), "last": cls})
        log(f"  WCL-Kämpfe mit Talentdaten: {len(wcl.fights)}")
    else:
        log("Warcraft Logs übersprungen (WCL_CLIENT_ID/WCL_CLIENT_SECRET fehlen oder keine Raid-Zone gefunden)")

    write_outputs(state, a.out, a.state)
    log(f"Fertig: {a.out}")


def _intkeys(v):
    """JSON kennt nur Text-Schlüssel - Zahlen-Schlüssel (Spec-IDs, Item-IDs) zurückverwandeln."""
    if isinstance(v, dict):
        return {(int(k) if isinstance(k, str) and k.isdigit() else k): _intkeys(x) for k, x in v.items()}
    if isinstance(v, list):
        return [_intkeys(x) for x in v]
    return v


def load_state(path):
    try:
        st = _intkeys(json.loads(Path(path).read_text("utf-8")))
        log(f"Zwischenstand geladen: {len(st.get('specs', {}))} Specs")
    except (OSError, ValueError):
        st = {}
    st.setdefault("specs", {})
    st.setdefault("season", "")
    st.setdefault("raid", "")
    return st


# Spec-ID -> Klassen-Kürzel wie im Spiel (UnitClass: "DEATHKNIGHT" ...). Wird beim Lauf aus der
# Blizzard-API ergänzt; diese Liste ist nur die Rückfallebene (z. B. für --parts write).
CLASS_OF = {
    250: "DEATHKNIGHT", 251: "DEATHKNIGHT", 252: "DEATHKNIGHT",
    577: "DEMONHUNTER", 581: "DEMONHUNTER", 1480: "DEMONHUNTER",
    102: "DRUID", 103: "DRUID", 104: "DRUID", 105: "DRUID",
    1467: "EVOKER", 1468: "EVOKER", 1473: "EVOKER",
    253: "HUNTER", 254: "HUNTER", 255: "HUNTER",
    62: "MAGE", 63: "MAGE", 64: "MAGE",
    268: "MONK", 269: "MONK", 270: "MONK",
    65: "PALADIN", 66: "PALADIN", 70: "PALADIN",
    256: "PRIEST", 257: "PRIEST", 258: "PRIEST",
    259: "ROGUE", 260: "ROGUE", 261: "ROGUE",
    262: "SHAMAN", 263: "SHAMAN", 264: "SHAMAN",
    265: "WARLOCK", 266: "WARLOCK", 267: "WARLOCK",
    71: "WARRIOR", 72: "WARRIOR", 73: "WARRIOR",
}
CLASS_NAME = {"DEATHKNIGHT": "Death Knight", "DEMONHUNTER": "Demon Hunter"}


def class_token(name):
    """'Death Knight' -> 'DEATHKNIGHT' (wie UnitClass im Spiel)."""
    return camel(name).upper()


HEADER = ("-- Automatisch erzeugt von tools/build_data.py - nicht von Hand bearbeiten.\n"
          "-- Quellen: Raider.IO, Warcraft Logs, Blizzard Profile API\n")


def _write(path, text):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(text, "utf-8")
    tmp.replace(path)  # erst komplett schreiben, dann ersetzen: bei Abbruch nie halbe Datei


# --------------------------------------------------------------------------- Verzauberungs-Schriftrollen
# Die Blizzard-Profile nennen bei vielen Verzauberungen keine Schriftrolle (item = 0), nur den Namen,
# z. B. "Enchant Helm - Empowered Rune of Avoidance |A:...Quality-12-Tier2...|a". Die Einkaufsliste im
# Spiel braucht aber die Item-ID der Schriftrolle -> über die Blizzard-Itemsuche nachschlagen.
SCROLL_RESOLVER = None   # wird in main() gesetzt (braucht den Blizzard-Zugang)


def _scroll_name(name):
    """-> (reiner Name, Qualitätsstufe oder None)."""
    tier = re.search(r"Tier(\d+)", name or "")
    clean = re.sub(r"\|A:[^|]*\|a", "", name or "")
    clean = re.sub(r"\|c[nN]?[^:|]*:", "", clean).replace("|r", "")
    clean = re.sub(r"\|c[0-9a-fA-F]{8}", "", clean)
    return clean.strip(), (int(tier.group(1)) if tier else None)


def _norm(s):
    """Namen vergleichbar machen: Apostroph-Varianten gleich, Groß/klein egal."""
    return (s or "").replace("\u2019", "'").replace("`", "'").strip().lower()


STOP_WORDS = {"of", "the", "and", "a", "an", "to", "enchant"}

# Feste Zuordnung Verzauberung -> kaufbares Item, wenn Blizzards Itemsuche das Item nicht kennt
# (Name in Kleinbuchstaben, wie er in den Daten steht)
MANUAL_SCROLLS = {
    "rite of the hash'ey": 273072,
}


def make_scroll_resolver(blizz):
    found = {}

    def resolve(name):
        base, tier = _scroll_name(name)
        if not base:
            return 0
        if _norm(base) in MANUAL_SCROLLS:
            return MANUAL_SCROLLS[_norm(base)]
        # Jeder Name wird gesucht - nicht nur "Enchant ...", auch z. B. Waffen-Riten wie "Rite of the Hash'ey".
        # Gibt es kein Item mit genau diesem Namen (z. B. Todesritter-Runen), bleibt es bei 0.
        # Ob ein gefundenes Item handelbar ist, prüft die Einkaufsliste im Spiel.
        key = f"keep|scroll2|{base}|{tier}"   # scroll2: alte Einträge (auch gespeicherte Fehlschläge) ignorieren
        if key in found:
            return found[key]
        hit = STORE.get_json(key, 30 * 86400)
        if hit:
            found[key] = hit
            return hit
        ids, seen_names = [], []

        def search(term):
            # neueste Items zuerst; bis zu 5 Seiten, bis der genaue Name dabei ist
            out = []
            for page in range(1, 6):
                d = cached_get(f"https://{blizz.region}.api.blizzard.com/data/wow/search/item",
                               params={"namespace": f"static-{blizz.region}", "name.en_US": term,
                                       "orderby": "id:desc", "_pageSize": 100, "_page": page},
                               headers={"Authorization": f"Bearer {blizz.token}"}, limiter=blizz.limiter)
                results = (d or {}).get("results") or []
                for r in results:
                    data = r.get("data") or {}
                    nm = (data.get("name") or {})
                    nm = nm.get("en_US") if isinstance(nm, dict) else nm
                    out.append((data.get("id"), (nm or "").strip()))
                if any(_norm(n) == _norm(base) for _, n in out) or page >= (d or {}).get("pageCount", 1):
                    break
            return out

        try:
            # 1. ganzer Name, 2. nur der Teil nach "Enchant Helm - " (falls die Suche Bindestriche nicht mag)
            # Die Suche verknüpft Wörter mit "oder": "of the" passt auf Tausende Items. Deshalb zusätzlich
            # nur mit den markantesten Wörtern suchen (längste zuerst, ohne Füllwörter).
            words = sorted({w for w in re.findall(r"[\w'\u2019]+", base.split(" - ", 1)[-1])
                            if len(w) >= 4 and w.lower() not in STOP_WORDS}, key=len, reverse=True)
            terms = [base] + ([base.split(" - ", 1)[1]] if " - " in base else []) + words[:2]
            for term in terms:
                res = search(term)
                if not seen_names:
                    seen_names += [n for _, n in res[:5]]
                ids = sorted({i for i, n in res if i and _norm(n) == _norm(base)})
                if ids:
                    break
        except requests.RequestException as e:
            log(f"  Schriftrolle '{base}': Suche fehlgeschlagen ({e})")
            return 0
        ids.sort()
        # gleiche Schriftrolle in mehreren Qualitätsstufen = aufeinanderfolgende IDs (Stufe 1, 2, ...)
        item = 0
        if ids:
            item = ids[min(tier, len(ids)) - 1] if tier else ids[-1]
        if item:
            STORE.put_json(key, item)   # Treffer bleiben 30 Tage gemerkt, Fehlschläge nicht
        found[key] = item
        if not item:
            log(f"  Schriftrolle '{base}': nicht gefunden - Blizzard lieferte: "
                + (", ".join(seen_names[:6]) if seen_names else "keine Treffer"))
        return item
    return resolve


def fill_scrolls(state):
    """Fehlende Schriftrollen-IDs (item = 0) in allen Meta-Verzauberungen nachtragen."""
    if not SCROLL_RESOLVER:
        return
    done = 0
    for spec in state.get("specs", {}).values():
        blocks = [(spec.get("mplus") or {}).get("all")]
        for k in ("pool", "mythic", "heroic"):
            blocks.append(((spec.get("raid") or {}).get(k) or {}).get("all"))
        for b in blocks:
            for e in ((b or {}).get("ench") or {}).values():
                if not e.get("item") and e.get("name"):
                    item = SCROLL_RESOLVER(e["name"])
                    if item:
                        e["item"] = item
                        done += 1
    log(f"Schriftrollen nachgetragen: {done}")


def write_outputs(state, lua_path, json_path):
    """Data/specs.json (Zwischenstand), Data/Specs.lua (nur Kopf) und je Klasse eine Datei
    Classes/<KLASSE>.lua im Haupt-Addon. Jede Klassen-Datei bricht bei fremden Klassen in der ersten
    Zeile ab - im Speicher landet so nur die eigene Klasse, alles bleibt in EINEM Addon-Ordner."""
    fill_scrolls(state)
    state["generated"] = dt.date.today().isoformat()
    _write(json_path, json.dumps(state, ensure_ascii=False, separators=(",", ":")))
    root = Path(lua_path).resolve().parent.parent
    head = {"generated": state["generated"], "top": TOP_N, "season": state.get("season", ""),
            "raid": state.get("raid", ""), "specs": {}}
    _write(lua_path, HEADER + "-- Die Spec-Daten liegen je Klasse in Classes/<KLASSE>.lua\n"
           + "MetaCompassData = " + lua(head) + "\n")
    by_class = collections.defaultdict(dict)
    for sid, v in state["specs"].items():
        tok = CLASS_OF.get(int(sid))
        if tok:
            by_class[tok][int(sid)] = v
        else:
            log(f"  Spec {sid}: Klasse unbekannt - nicht geschrieben")
    classes = root / "Classes"
    # alte Form (eigene Addon-Ordner Classes/MetaCompass_<KLASSE>/) aufräumen
    for old in classes.glob("MetaCompass_*"):
        if old.is_dir():
            for f in old.iterdir():
                f.unlink()
            old.rmdir()
    for tok, specs in sorted(by_class.items()):
        body = "".join(f"S[{sid}] = {lua(specs[sid])}\n" for sid in sorted(specs))
        _write(classes / f"{tok}.lua", HEADER
               + f"if select(2, UnitClass(\"player\")) ~= \"{tok}\" then return end -- nur die eigene Klasse laden\n"
               + "local S = MetaCompassData and MetaCompassData.specs\n"
               + "if not S then return end\n" + body)


if __name__ == "__main__":
    main()
