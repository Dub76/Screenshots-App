<div align="center">

<img src="docs/icon.png" width="128" height="128" alt="App-Icon von Screenshots">

# Screenshots

**Aufnehmen, sammeln, beschriften, durchsuchen: Screenshots auf dem Mac, an einem Ort.**

[![Release](https://img.shields.io/github/v/release/Dub76/Screenshots-App?label=Version)](https://github.com/Dub76/Screenshots-App/releases/latest)
[![CI](https://github.com/Dub76/Screenshots-App/actions/workflows/ci.yml/badge.svg)](https://github.com/Dub76/Screenshots-App/actions/workflows/ci.yml)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple)
![Swift 5](https://img.shields.io/badge/Swift-5-F05138?logo=swift&logoColor=white)
[![Lizenz: MIT](https://img.shields.io/badge/Lizenz-MIT-blue)](LICENSE)

[Funktionen](#funktionen) · [Installation](#installation) · [Tastenkürzel](#tastenkürzel) · [Datenschutz](#datenschutz-und-berechtigungen) · [Entwicklung](#entwicklung)

</div>

---

Eine native macOS-App mit SwiftUI und AppKit, ohne Xcode-Projekt und ohne Abhängigkeiten. Sie nimmt auf, zeigt jede Aufnahme sofort in einer Vorschau, sammelt alles in einer durchsuchbaren Galerie und hat einen Editor zum Markieren, Schwärzen und Zuschneiden. Die Texterkennung läuft komplett auf dem Gerät.

## Funktionen

### 📸 Aufnehmen
- Bereich, Fenster, ganzer Bildschirm, mit Selbstauslöser (3, 5 oder 10 s)
- **Letzten Bereich erneut aufnehmen** (⇧⌘1): derselbe Ausschnitt wie bei der letzten Bereichsaufnahme, auch nach ⌘⇧4
- **Scroll-Screenshot:** lange Seiten als ein Bild, automatisch oder selbst scrollend
- Globales, einstellbares Tastenkürzel (Standard ⌥⇧4) und Menü in der Menüleiste
- **Vorschau** nach jeder Aufnahme, auch für ⌘⇧3/4/5: kopieren, bearbeiten, löschen oder herausziehen; wahlweise öffnet sich gleich der Editor
- Automatisch in die Zwischenablage (abschaltbar)

### 🗂️ Galerie
- Gruppen nach Tag, sortiert nach Datum, Name oder Größe
- Mehrfachauswahl, Drag & Drop, ganz per Tastatur und VoiceOver bedienbar
- Papierkorb mit Rückgängig
- **Suche nach Name und nach Text im Bild:** Die App erkennt den Text aller Screenshots im Hintergrund (Cache unter `~/Library/Caches/local.screenshots`)
- **Aufräumen:** Screenshots nach 7 bis 90 Tagen automatisch in den Papierkorb

### ✏️ Editor
- Eigenes Fenster, die Galerie bleibt daneben sichtbar
- Pfeil, Linie, Rechteck, Ellipse, Stift, Textmarker, Text, Nummer, Lupe, Blur, Verpixeln, Schwärzen, Spotlight, Zuschneiden
- Spotlight dunkelt alles außerhalb des Rahmens ab; die Pipette kopiert die Farbe unter dem Zeiger als Hex-Wert und übernimmt sie als Zeichenfarbe
- Markierungen bleiben bearbeitbar; Text wird direkt im Bild getippt
- Menü **Bild:** drehen, spiegeln, verkleinern (75, 50, 25 %) und **Rahmen** mit Farbverlauf, runden Ecken und Schatten, fertig zum Teilen
- Blur, Verpixeln und Schwärzen gehen in die Pixel: Verdecktes ist danach wirklich weg
- Rückgängig und Wiederholen, Rückfrage vor dem Verwerfen ungesicherter Änderungen

### 🔍 Texterkennung (OCR)
- Mit Apple Vision, komplett auf dem Gerät
- Liest Spalten, Tabellen (als Tab-getrennte Zeilen), Seitenleisten und lange Scroll-Screenshots in der richtigen Reihenfolge
- Lässt die Symbolleiste von Fenster-Screenshots weg und liest QR-Codes und Barcodes mit

### ⚙️ Außerdem
- Start bei der Anmeldung, wählbarer Speicherordner
- **Update-Check:** einmal täglich gegen die Commits auf `main` bei GitHub; ein neues Update meldet eine Mitteilung. „Update installieren“ im Menü (oder ein Klick auf die Mitteilung) zeigt zuerst die Liste der neuen Änderungen und macht nach Bestätigung `git pull --ff-only` und `./build.sh` im Ordner, aus dem die App gebaut wurde, und startet sie neu (nur wenn das Repo auf `main` steht)

## Installation

Voraussetzungen: macOS 14 oder neuer und Xcode (für `swiftc` und, falls sich das Icon ändert, `actool`).

```bash
git clone https://github.com/Dub76/Screenshots-App.git
cd Screenshots-App
./build.sh
open /Applications/Screenshots.app
```

`build.sh` baut die App nach `/Applications/Screenshots.app` (Programme; ältere Builds in `~/Applications` entfernt es). Die Version kommt aus dem neuesten Tag (`v1.2.0` → 1.2.0), die Build-Nummer ist die Anzahl der Commits.

Signiert wird mit dem eigenen Zertifikat „Screenshots Signing“, sonst mit dem ersten „Apple Development“-Zertifikat im Schlüsselbund, sonst ad hoc. Ad hoc fragt macOS nach jedem Build erneut nach der Freigabe „Bildschirmaufnahme“. Das eigene Zertifikat legt `tools/make_signing_cert.sh` einmalig an: selbst signiert, 10 Jahre gültig, mit Sicherung (`.p12`) unter `~/Documents/Screenshots-Signing` und deren Passwort im Schlüsselbund. Die Sicherung gehört zusätzlich in einen Passwort-Manager. Ohne dieses Zertifikat müssen alle Nutzer die Freigaben nach dem nächsten Update neu erteilen.

`SPARKLE=1 APP=<Pfad> ./build.sh` baut die App für ein DMG: Sie aktualisiert sich dann nicht aus dem Klon, sondern über [Sparkle](https://sparkle-project.org) und den Appcast der GitHub-Releases (`releases/latest/download/appcast.xml`). Sparkle lädt `tools/fetch_sparkle.sh` in einer festen Version nach `vendor/` (nicht im Repo) und prüft die Prüfsumme. Updates signiert ein EdDSA-Schlüssel; der private liegt im Schlüsselbund (Konto `screenshots-app`), eine Sicherung gehört wie das Zertifikat in den Passwort-Manager. Der normale Build und die Tests brauchen Sparkle nicht.

### Release veröffentlichen

`release.sh` baut auf dem Mac ein Release aus einem sauberen Stand mit Versions-Tag. Es verlangt das Zertifikat „Screenshots Signing“, damit Nutzer ihre Freigaben über Updates behalten.

```bash
git switch main && git pull
git tag v1.1.0
./release.sh            # baut nach dist/1.1.0/
git push origin v1.1.0
gh release create v1.1.0 dist/1.1.0/Screenshots-1.1.0.dmg dist/1.1.0/Screenshots-1.1.0.dmg.sha256 dist/1.1.0/appcast.xml --title "Screenshots 1.1.0" --notes-file dist/1.1.0/Screenshots-1.1.0.html
```

In `dist/<Version>/` liegen das Universal-DMG (Apple Silicon und Intel, mit Verknüpfung „Programme“), seine `.sha256`, der Änderungstext (Commit-Titel seit dem letzten Tag) und `appcast.xml`. Den Appcast signiert `generate_appcast` mit dem EdDSA-Schlüssel aus dem Schlüsselbund. Weil die App `releases/latest/download/appcast.xml` abfragt, sieht sie ein Update, sobald das Release als „Latest“ markiert ist; eine Vorabversion (Pre-release) bleibt für Nutzer unsichtbar.

> [!NOTE]
> Releases enthalten nur den Quellcode, keine fertige App. Aus einem Klon gebaut, hält sich die App über den Update-Check selbst aktuell.

## Tastenkürzel

| Aufnahme | | Editor-Werkzeuge | |
|---|---|---|---|
| ⌥⇧4 (einstellbar) | Bereich, global | <kbd>V</kbd> | Auswahl |
| ⌘1 | Bereich | <kbd>A</kbd> / <kbd>U</kbd> / <kbd>R</kbd> / <kbd>O</kbd> | Pfeil / Linie / Rechteck / Ellipse |
| ⌘2 | Fenster | <kbd>P</kbd> / <kbd>H</kbd> | Stift / Textmarker |
| ⌘3 | Bildschirm | <kbd>T</kbd> / <kbd>N</kbd> | Text / Nummer |
| ⌘4 | Scroll-Screenshot | <kbd>L</kbd> / <kbd>I</kbd> | Lupe / Pipette |
| ⇧⌘1 | Letzten Bereich erneut | <kbd>S</kbd> / <kbd>B</kbd> / <kbd>X</kbd> / <kbd>F</kbd> | Schwärzen / Blur / Verpixeln / Spotlight |
| | | <kbd>C</kbd> | Zuschneiden |

In der Galerie: Pfeiltasten wählen, ⇧ + Pfeil erweitert die Auswahl, ⏎ öffnet den Editor. Im Editor: ⌘Z / ⇧⌘Z, ⌘S sichert eine Kopie, Esc schließt.

## Datenschutz und Berechtigungen

Bilder und erkannter Text bleiben auf dem Mac. Die App verbindet sich nur für den Update-Check mit GitHub.

| Berechtigung | Wofür |
|---|---|
| Bildschirmaufnahme | alle Aufnahmen |
| Bedienungshilfen | nur der automatisch scrollende Scroll-Screenshot |

Beim ersten Start fragt die App, ob sie zwei Dinge außerhalb der App ändern darf (beide vorab eingeschaltet, nichts passiert ohne „Weiter“):

- die macOS-Screenshots (⌘⇧3/4/5) so umstellen, dass sie als Datei im gewählten Ordner landen und ohne die schwebende Mini-Vorschau von macOS erscheinen; die App zeigt stattdessen ihre eigene Vorschau. Zurückstellen: Bildschirmfoto-App (⌘⇧5) → Optionen.
- beim Anmelden starten. Abschaltbar im Menü in der Menüleiste.

## Entwicklung

```bash
swiftc -swift-version 5 test/main.swift editor.swift gallery_model.swift stitch.swift update.swift -o /tmp/screenshots-test && /tmp/screenshots-test
```

Gibt `OK` aus. Die Tests prüfen unter anderem Blur, Verpixeln, Schwärzen, Lupe, Linie, Spotlight, Pipette, Sortierung, Tastaturnavigation, Zusammensetzen von Scroll-Screenshots, Aufräumen und die OCR samt Lesereihenfolge an gerenderten Bildern und einem echten Safari-Screenshot (`test/fixtures`). Die CI führt sie bei jedem Pull Request aus.

Das Icon entsteht aus `Icon/AppIcon.icon`; `tools/make_icon.sh` erzeugt daraus `Resources/`.

## Lizenz

MIT, siehe [LICENSE](LICENSE).
