#!/usr/bin/env python3
"""
MetaCompass - Changelog für einen Release
Erzeugt CHANGELOG-release.md (das zeigt CurseForge als Changelog der Datei an):
  - die Commit-Nachrichten seit dem letzten Release, die beim Hochladen eingetragen wurden
    ("Englisch || Deutsch"; GitHubs Standardtexte wie "Add files via upload" werden übersprungen)
  - die Einträge aus dem Abschnitt "## Unreleased" in CHANGELOG.md (Englisch + Deutsch)
  - automatisch eine Zeile "Datenupdate", wenn sich seit dem letzten Release Daten geändert haben
Danach wird "## Unreleased" in CHANGELOG.md zur neuen Version umbenannt (der Workflow committet das).

Aufruf: python3 tools/changelog.py v1.14
"""
import datetime as dt
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LOG = ROOT / "CHANGELOG.md"
OUT = ROOT / "CHANGELOG-release.md"
DATA_DIRS = ("Data/", "Classes/")
NOT_CODE = DATA_DIRS + ("CHANGELOG", ".github/", "tools/", "README", "VERSION", ".pkgmeta")


def git(*args):
    return subprocess.run(["git", *args], cwd=ROOT, capture_output=True, text=True).stdout.strip()


def split_lang(body):
    """Abschnitt -> (englische Punkte, deutsche Punkte)."""
    en, de, cur = [], [], None
    for line in body.splitlines():
        low = line.strip().lower()
        if low.startswith("### english"):
            cur = en
        elif low.startswith("### deutsch"):
            cur = de
        elif line.strip() and cur is not None:
            cur.append(line.rstrip())
    return en, de


# GitHubs Standardtexte und Bot-Commits zählen nicht als Changelog-Eintrag
SKIP = re.compile(r"^(Add files via upload|Update [^ ]+|Create [^ ]+|Delete [^ ]+|Rename .*|Merge .*|"
                  r"Daten \d{4}-.*|Changelog v.*|Initial commit)$", re.I)
BOTS = ("metacompass-bot", "github-actions")


def commit_notes(last, tag):
    """Commit-Nachrichten seit dem letzten Release -> (englisch, deutsch)."""
    if not last:
        return [], []
    en, de, seen = [], [], set()
    raw = git("log", "--reverse", "--format=%an%x1f%s", f"{last}..{tag}")
    for line in raw.splitlines():
        author, _, msg = line.partition("\x1f")
        msg = msg.strip()
        if not msg or SKIP.match(msg) or any(b in author.lower() for b in BOTS) or msg.lower() in seen:
            continue
        seen.add(msg.lower())
        e, _, d = msg.partition("||")
        e, d = e.strip(), (d.strip() or e.strip())
        en.append("- " + e)
        de.append("- " + d)
    return en, de


# Spec-ID -> Klasse (wie in build_data.py) und Klassennamen für den Changelog
CLASS_OF = {
    250: "DEATHKNIGHT", 251: "DEATHKNIGHT", 252: "DEATHKNIGHT", 577: "DEMONHUNTER", 581: "DEMONHUNTER",
    1480: "DEMONHUNTER", 102: "DRUID", 103: "DRUID", 104: "DRUID", 105: "DRUID", 1467: "EVOKER",
    1468: "EVOKER", 1473: "EVOKER", 253: "HUNTER", 254: "HUNTER", 255: "HUNTER", 62: "MAGE", 63: "MAGE",
    64: "MAGE", 268: "MONK", 269: "MONK", 270: "MONK", 65: "PALADIN", 66: "PALADIN", 70: "PALADIN",
    256: "PRIEST", 257: "PRIEST", 258: "PRIEST", 259: "ROGUE", 260: "ROGUE", 261: "ROGUE", 262: "SHAMAN",
    263: "SHAMAN", 264: "SHAMAN", 265: "WARLOCK", 266: "WARLOCK", 267: "WARLOCK", 71: "WARRIOR",
    72: "WARRIOR", 73: "WARRIOR",
}
NAMES = {  # (Englisch, Deutsch)
    "DEATHKNIGHT": ("Death Knight", "Todesritter"), "DEMONHUNTER": ("Demon Hunter", "Dämonenjäger"),
    "DRUID": ("Druid", "Druide"), "EVOKER": ("Evoker", "Rufer"), "HUNTER": ("Hunter", "Jäger"),
    "MAGE": ("Mage", "Magier"), "MONK": ("Monk", "Mönch"), "PALADIN": ("Paladin", "Paladin"),
    "PRIEST": ("Priest", "Priester"), "ROGUE": ("Rogue", "Schurke"), "SHAMAN": ("Shaman", "Schamane"),
    "WARLOCK": ("Warlock", "Hexenmeister"), "WARRIOR": ("Warrior", "Krieger"),
}


def data_lines(last, tag, today):
    """Datenzeile: welche Klassen in M+ und im Raid neue Daten haben."""
    def load(ref):
        try:
            return json.loads(git("show", f"{ref}:Data/specs.json") or "{}").get("specs", {})
        except ValueError:
            return {}
    old, new = (load(last) if last else {}), load(tag)
    changed = {"mplus": set(), "raid": set()}
    for sid, spec in new.items():
        tok = CLASS_OF.get(int(sid))
        for part in changed:
            if tok and json.dumps(spec.get(part), sort_keys=True) != json.dumps((old.get(sid) or {}).get(part),
                                                                               sort_keys=True):
                changed[part].add(tok)
    def names(toks, lang):
        if len(toks) >= len(NAMES):
            return "all classes" if lang == 0 else "alle Klassen"
        return ", ".join(sorted(NAMES[t][lang] for t in toks))
    en, de = [], []
    if changed["mplus"]:
        en.append("Mythic+ – " + names(changed["mplus"], 0))
        de.append("Mythisch+ – " + names(changed["mplus"], 1))
    if changed["raid"]:
        en.append("Raid – " + names(changed["raid"], 0))
        de.append("Schlachtzug – " + names(changed["raid"], 1))
    if not en:  # Daten geändert, aber keine Spec (z. B. nur Formatierung)
        return (f"- Data update: stat targets, talent builds and gear of the top 100 players ({today})",
                f"- Datenupdate: Zielwerte, Talentbuilds und Ausrüstung der Top 100 ({today})")
    return (f"- Data update ({today}): new stat targets, builds and gear for " + "; ".join(en),
            f"- Datenupdate ({today}): neue Zielwerte, Builds und Ausrüstung für " + "; ".join(de))


def main():
    tag = sys.argv[1]
    today = dt.date.today().isoformat()
    # Der Tag wird erst nach dem Changelog gesetzt - bis dahin ist der neue Stand HEAD
    ref = tag if git("rev-parse", "-q", "--verify", f"refs/tags/{tag}") else "HEAD"
    last = git("describe", "--tags", "--abbrev=0", "--match", "v*", f"{ref}^" if ref != "HEAD" else "HEAD")
    tag_ref = ref
    files = git("diff", "--name-only", last, tag_ref).splitlines() if last else []
    data = any(f.startswith(DATA_DIRS) for f in files) or not last
    code = any(not f.startswith(NOT_CODE) for f in files)

    text = LOG.read_text("utf-8") if LOG.exists() else "# Changelog\n\n## Unreleased\n"
    m = re.search(r"^## Unreleased[^\n]*\n(.*?)(?=^## |\Z)", text, re.S | re.M)
    body = m.group(1).strip() if m else ""
    en, de = split_lang(body)
    ce, cd = commit_notes(last, tag_ref)
    en, de = en + [x for x in ce if x not in en], de + [x for x in cd if x not in de]

    if not en and code:
        en = ["- Small improvements and fixes"]
        de = ["- Kleine Verbesserungen und Fehlerbehebungen"]
    if data:
        line_en, line_de = data_lines(last, tag_ref, today)
        en.append(line_en)
        de.append(line_de)

    if not en:  # nie einen leeren Changelog veröffentlichen
        en = ["- Maintenance update"]
        de = ["- Wartungsupdate"]

    OUT.write_text(f"# MetaCompass {tag}\n\n### English\n" + "\n".join(en)
                   + "\n\n### Deutsch\n" + "\n".join(de or en) + "\n", "utf-8")

    # Version in CHANGELOG.md festhalten (alle Einträge dieser Version) und "Unreleased" leeren
    section = (f"## {tag} ({today})\n\n### English\n" + "\n".join(en)
               + "\n\n### Deutsch\n" + "\n".join(de or en) + "\n\n")
    if m:
        text = text[:m.start()] + "## Unreleased\n\n" + section + text[m.end():].lstrip("\n")
    else:
        text = text.rstrip("\n") + "\n\n## Unreleased\n\n" + section
    LOG.write_text(text, "utf-8")
    print("CHANGELOG.md aktualisiert")
    print(OUT.read_text("utf-8"))


if __name__ == "__main__":
    main()
