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


def main():
    tag = sys.argv[1]
    today = dt.date.today().isoformat()
    last = git("describe", "--tags", "--abbrev=0", "--match", "v*", f"{tag}^")
    files = git("diff", "--name-only", last, tag).splitlines() if last else []
    data = any(f.startswith(DATA_DIRS) for f in files) or not last
    code = any(not f.startswith(NOT_CODE) for f in files)

    text = LOG.read_text("utf-8") if LOG.exists() else "# Changelog\n\n## Unreleased\n"
    m = re.search(r"^## Unreleased[^\n]*\n(.*?)(?=^## |\Z)", text, re.S | re.M)
    body = m.group(1).strip() if m else ""
    en, de = split_lang(body)
    ce, cd = commit_notes(last, tag)
    en, de = en + [x for x in ce if x not in en], de + [x for x in cd if x not in de]

    if not en and code:
        en = ["- Small improvements and fixes"]
        de = ["- Kleine Verbesserungen und Fehlerbehebungen"]
    if data:
        en.append(f"- Data update: stat targets, talent builds and gear of the top 100 players ({today})")
        de.append(f"- Datenupdate: Zielwerte, Talentbuilds und Ausrüstung der Top 100 ({today})")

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
