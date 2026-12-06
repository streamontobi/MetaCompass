# MetaCompass

Meta-Zielwerte, Talentbuilds und Gear-Check der Top 100 je Spec (Raider.IO, Warcraft Logs, Blizzard)
plus zielwertbasierte Upgrade-Pfeile im Tooltip und auf Item-Icons.

## Automatik auf GitHub

- `.github/workflows/data.yml` – **stündlich**: Raid Klasse für Klasse weiter (bis zum Warcraft-Logs-Limit,
  der nächste Lauf macht dort weiter), einmal am Tag zusätzlich M+. Neue Daten werden nur committet.
- `.github/workflows/release.yml` – **täglich 05:37 UTC** (06:37 Winter / 07:37 Sommer): ist seit dem
  letzten Release etwas neu, wird getaggt (`v0.15.4-20261207`) und per BigWigs-Packager auf CurseForge
  hochgeladen. Spieler bekommen genau ein Update am Tag.

### Einstellungen im Repo (Settings → Secrets and variables → Actions)

- **Secrets:** `BLIZZARD_CLIENT_ID`, `BLIZZARD_CLIENT_SECRET`, `WCL_CLIENT_ID`, `WCL_CLIENT_SECRET`, `CF_API_KEY`
- **Variablen (optional):** `RUNNER` = `self-hosted` (eigener Server), `WCL_ZONE` (nur falls die
  automatische Raid-Erkennung danebenliegt)
- Startbestand: Release mit dem Tag `cache-seed` und der Datei `metacompass.db` – der erste Lauf holt ihn sich.

### Eigene Code-Releases

`VERSION` hochsetzen, committen, dann `git tag v0.16.0 && git push --tags`.
