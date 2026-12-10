#!/usr/bin/env python3
"""
MetaCompass - Changelog für einen Release
Erzeugt CHANGELOG-release.md (das zeigt CurseForge als Changelog der Datei an):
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

    if not en and code:
        en = ["- Small improvements and fixes"]
        de = ["- Kleine Verbesserungen und Fehlerbehebungen"]
    if data:
        en.append(f"- Data update: stat targets, talent builds and gear of the top 100 players ({today})")
        de.append(f"- Datenupdate: Zielwerte, Talentbuilds und Ausrüstung der Top 100 ({today})")

    OUT.write_text(f"# MetaCompass {tag}\n\n### English\n" + "\n".join(en)
                   + "\n\n### Deutsch\n" + "\n".join(de or en) + "\n", "utf-8")

    # Einträge sind veröffentlicht: "Unreleased" wird zur Version, darüber ein neuer leerer Abschnitt
    if m and body:
        new = f"## Unreleased\n\n## {tag} ({today})\n\n{body}\n\n"
        LOG.write_text(text[:m.start()] + new + text[m.end():].lstrip("\n"), "utf-8")
        print("CHANGELOG.md aktualisiert")
    print(OUT.read_text("utf-8"))


if __name__ == "__main__":
    main()
