# MetaCompass – Daten-Generator

Ein WoW-Addon kann nicht ins Internet. Dieses Skript erzeugt deshalb `Data/Specs.lua`, die mit dem
Addon ausgeliefert wird (Daten-Update = Addon-Update, automatisch über GitHub Actions).

## Was passiert

1. **Top-Spieler je Spec** (ohne China, dort gibt es keine öffentliche Blizzard-API)
   - M+: Raider.IO-Spec-Rangliste der aktuellen Season
   - Raid: Warcraft-Logs-Rangliste je Boss, Mythisch und HC getrennt (Raid-Zone wird automatisch erkannt)
2. **Blizzard Profile API je Spieler**: Sekundärwerte (Rating), aktiver Talentcode und Ausrüstung.
   Wer inzwischen einen anderen Spec spielt, fliegt raus.
3. **Auswertung (Top 50)**
   - Zielwerte: Median je Sekundärwert
   - Builds: Mehrheits-Build je Heldentalentbaum - der echte Spieler-Build, dessen Talente die meisten
     anderen auch nehmen (ein einzelnes abweichendes Talent ergibt keinen neuen Build)
   - Meta-Items: Anteil der Top 50, die ein Item tragen (ab 8 %)

### Aufteilung der Builds
- **M+:** Gesamt + jeder Dungeon. Die Talente kommen aus genau dem jeweiligen Run (Raider.IO).
- **Raid:** Mythisch und HC, jeweils Gesamt + jeder Boss. Die Talente kommen direkt aus der
  Warcraft-Logs-Rangliste (Talente des jeweiligen Kills). Die Zuordnung Talent-ID -> Knoten lernt das
  Skript aus den Kampfdaten und lädt gezielt Kämpfe nach, bis jede ID zugeordnet ist
  (`tools/.cache/wcl_talent_nodes.json`, wächst dauerhaft). Builds mit nicht zuordenbaren Talenten
  fließen nicht ein. Die Trennung nach Heldentalentbaum ist exakt (Blizzard-Talentbaum).
- **Warcraft-Logs-Punkte sparen:** Ranglisten werden zuerst ohne Talente geladen (günstig). Nur Seiten
  mit neuen Kills werden mit Talenten nachgeladen; die Talente bekannter Kills liegen dauerhaft in
  `wcl_kill_talents.json` im Cache (Kills, die 45 Tage nicht mehr in den Ranglisten stehen, fallen
  raus). Im Log steht je Spec der Verbrauch, z. B. `WCL 640 Pkt`.
- **Neues Datenformat:** Ändert sich das Skript (`DATA_FORMAT`), rechnet es Specs im alten Format
  beim nächsten Lauf von selbst neu - `--force` ist dafür nicht nötig.

### Nur bei Änderungen neu berechnen
Pro Spec werden zuerst nur die Ranglisten geholt (wenige Abfragen). Sind es dieselben Top-Spieler
(Raid: dieselben Kills) wie beim letzten Mal, wird der Spec unverändert übernommen - ohne Profil-,
Run- oder Kampf-Abfragen. Spätestens nach 7 Tagen wird er trotzdem neu berechnet, weil Spieler ihre
Ausrüstung auch ohne Rangänderung verbessern. Der Abgleich steht in `Data/specs.json`.

### Neue Season / neuer Raid
Season (Raider.IO) und Raid-Zone (Warcraft Logs) werden automatisch erkannt. Raid-Zielwerte und
Gear-Check kommen aus einem gemeinsamen Pool: zuerst alle mythischen Spieler, aufgefüllt mit den besten
HC-Spielern bis zur Top-Zahl. Kurz nach einem Content-Update z. B. 3 x Mythisch + 97 x HC - mit jedem
neuen Kill verschiebt es sich automatisch Richtung Mythisch. Die Talent-Builds bleiben je Schwierigkeit
getrennt.

## Einrichten

```powershell
pip install requests
$env:BLIZZARD_CLIENT_ID="..."      # https://develop.battle.net/access/clients
$env:BLIZZARD_CLIENT_SECRET="..."
$env:WCL_CLIENT_ID="..."           # https://www.warcraftlogs.com/api/clients (für Raid)
$env:WCL_CLIENT_SECRET="..."
python build_data.py
```

| Schalter | Zweck |
|---|---|
| `--min-score 85` | M+: nur Spieler ab diesem Prozentsatz der Bestwertung ihres Specs (mind. 20 Spieler) |
| `--top 100` | Top-Spieler je Spec für Werte, Gear-Check und Talente |
| `--only 65,66,70` | nur bestimmte Spec-IDs (zum Testen) |
| `--season <slug>` | Raider.IO-Season fest vorgeben statt automatisch |
| `--wcl-zone 53` | Raid-Zone fest vorgeben statt automatisch |
| `--rio-dungeon-pages 40` | mehr Top-Runs je Dungeon |
| `--rio-details-max 800` | mehr Run-Details je Spec zum Auffüllen der Dungeons |
| `--wcl-max-fights 4000` | mehr WCL-Kämpfe auslesen (kostet API-Punkte) |
| `--cache-hours 72` | Ranglisten länger aus dem Cache nehmen (lokal, Standard 12) |
| `--profile-hours 72` | wie lange Blizzard-Profile im Cache gelten (Standard 72) |
| `--refresh-days 7` | unveränderte Specs spätestens nach so vielen Tagen neu berechnen |
| `--force` | alle Specs neu berechnen, auch unveränderte |

Nach jedem fertigen Spec wird gespeichert: `Data/specs.json` hält alle Ergebnisse, `Data/Specs.lua`
wird daraus neu geschrieben. Bei einem Abbruch bleibt alles bis zum letzten fertigen Spec erhalten,
und `--only` ersetzt nur die angegebenen Specs. Abfragen liegen 12 h in `tools/.cache`
(Run-Details 30 Tage), ein Neustart ist daher schnell wieder auf Stand. Ein kompletter Lauf dauert grob 1–1,5 Stunden.

Die Spec-Rangliste von Raider.IO ist eine interne Schnittstelle der Website und keine offizielle API.

## Cache und Größe

- Der gesamte Cache ist **eine Datei**: `tools/.cache/metacompass.db` (SQLite, Inhalte komprimiert).
  Eigener Ort: Umgebungsvariable `METACOMPASS_CACHE`.
- Gespeichert werden nur **Fakten**, keine Rohantworten: je Blizzard-Profil Werte/Code/Heldentalentbaum/Gear,
  je Raider.IO-Run die Talentcodes der Spieler, je Warcraft-Logs-Kill Talente + Gear (dauerhaft).
  Dazu die kleinen Ranglisten-Seiten für den Änderungs-Check.
- Abgelaufenes löscht das Skript bei jedem Start (Ranglisten/Profile nach Ablauf + 1 Tag,
  Run-Fakten nach 31 Tagen, Kampfdaten nach 1 Jahr, Kills 45 Tage nach dem letzten Auftauchen).
- Ein alter Datei-Cache (zehntausende Dateien in `tools/.cache`) wird beim ersten Start einmal übernommen
  und gelöscht. Blizzard-Profile werden dabei nicht übernommen, sondern schnell neu geholt.

## Reihenfolge und Automatik

Ohne Optionen entscheidet das Skript selbst:
- **M+** wird höchstens alle 20 Stunden aktualisiert (in jedem anderen Lauf übersprungen).
- **Raid** läuft Klasse für Klasse alphabetisch (Death Knight → Warrior), ab der Klasse, bei der der
  letzte Lauf aufgehört hat. Im Log: `Raid: Paladin (7/13)`.
- **Automatisch (GitHub Actions):** Erreicht Warcraft Logs sein Limit, wartet das Skript nicht, sondern
  speichert und hört auf. Der nächste stündliche Lauf macht genau dort weiter.
- **Lokal:** alle Klassen am Stück, bei Limit wird gewartet.

Zum Testen: `--parts mplus|raid`, `--raid-class Paladin`.
