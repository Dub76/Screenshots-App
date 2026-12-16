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
- **Bildschirmvideo** (⌘5 oder Menüleiste): Bereich aufziehen oder Leertaste drücken und ein Fenster anklicken, dann läuft die Aufnahme mit sichtbaren Mausklicks, ohne Ton oder mit „Video mit Mikrofon“ (Menüleiste oder Menü „Aufnahme“) mit Ton vom Mikrofon. Systemton nimmt `screencapture` nicht auf. Stopp über das kleine Fenster neben dem Bereich oder „Videoaufnahme beenden“ in der Menüleiste. Das Video landet als `.mov` im Speicherordner; „Als GIF exportieren“ legt daneben ein GIF ab (10 Bilder/s, höchstens 800 px breit).
- Globale, einstellbare Tastenkürzel für Bereich (Standard ⌥⇧4), Fenster und „Text aus Bereich kopieren“ (beide anfangs leer, Einstellungen → Tastenkürzel) und Menü in der Menüleiste
- **Vorschau** nach jeder Aufnahme, auch für ⌘⇧3/4/5: kopieren, bearbeiten, löschen oder herausziehen; wahlweise öffnet sich gleich der Editor
- Automatisch in die Zwischenablage (abschaltbar), auf Wunsch gleich mit Rahmen (Einstellung „Rahmen beim Kopieren“: Verlauf, Abstand, runde Ecken, Schatten; gilt auch für Kopieren in Galerie und Vorschau)
- **Anheften:** Screenshot als schwebendes Fenster immer im Vordergrund, auf allen Spaces (aus Vorschau, Galerie, Editor oder ⇧⌘P für die letzte Aufnahme). Verschieben durch Ziehen, Größe an den Rändern; Rechtsklick für Deckkraft, Originalgröße, Durchklicken und Kopieren; Esc oder Doppelklick löst es. Durchklicken beenden und alle lösen geht über das Menüleisten-Symbol.

### 🗂️ Galerie
- Gruppen nach Tag, sortiert nach Datum, Name oder Größe
- **Filter** nach Art (Bereich, Fenster, Bildschirm, Scroll-Screenshot, Video, bearbeitet) und nach **Favoriten** (Rechtsklick „Als Favorit markieren“ setzt das Finder-Tag „Favorit“)
- Mehrfachauswahl, Drag & Drop, ganz per Tastatur und VoiceOver bedienbar
- Papierkorb mit Rückgängig
- **Suche nach Name und nach Text im Bild:** Die App erkennt den Text aller Screenshots im Hintergrund (Cache unter `~/Library/Caches/local.screenshots`)
- Videos mit Dauer im Vorschaubild; Doppelklick spielt sie ab
- **Aufräumen:** Screenshots und Bildschirmvideos nach 7 bis 90 Tagen automatisch in den Papierkorb, Favoriten bleiben

### ✏️ Editor
- Eigenes Fenster, die Galerie bleibt daneben sichtbar
- Pfeil, Linie, Rechteck, Ellipse, Stift, Textmarker, Text, Nummer, Lupe, Blur, Verpixeln, Schwärzen, Spotlight, Zuschneiden
- Spotlight dunkelt alles außerhalb des Rahmens ab; die Pipette kopiert die Farbe unter dem Zeiger als Hex-Wert und übernimmt sie als Zeichenfarbe
- Markierungen bleiben bearbeitbar, auch nach dem Sichern: Die App legt sie in einer versteckten Begleitdatei neben das Bild (`.Name.png.marks.json`). Beim nächsten Öffnen im Editor lassen sie sich wieder verschieben, ändern oder löschen. Wird das Bild später in einer anderen App geändert, öffnet es ohne die alten Markierungen. Blur, Verpixeln, Schwärzen, Lupe und Zuschneiden übernehmen nur die Markierungen fest ins Bild, die sie berühren, abschneiden oder die unter solchen liegen (ein Spotlight dann mit); Drehen, Spiegeln, Verkleinern und Rahmen übernehmen alle. Text wird direkt im Bild getippt
- Menü **Bild:** drehen, spiegeln, verkleinern (75, 50, 25 %) und **Rahmen** mit Farbverlauf, runden Ecken und Schatten, fertig zum Teilen
- Blur, Verpixeln und Schwärzen gehen in die Pixel: Verdecktes ist danach wirklich weg
- Rückgängig und Wiederholen, Rückfrage vor dem Verwerfen ungesicherter Änderungen

### 🔍 Texterkennung (OCR)
- Mit Apple Vision, komplett auf dem Gerät
- **Text aus Bereich kopieren** (Menüleiste, Menü „Aufnahme“ oder eigenes globales Tastenkürzel): Bereich aufziehen, der Text liegt in der Zwischenablage, ohne dass ein Bild gespeichert wird
- Liest Spalten, Tabellen (als Tab-getrennte Zeilen), Seitenleisten und lange Scroll-Screenshots in der richtigen Reihenfolge
- Lässt die Symbolleiste von Fenster-Screenshots weg und liest QR-Codes und Barcodes mit

### ⚙️ Außerdem
- Start bei der Anmeldung, wählbarer Speicherordner
- **Updates:** einmal täglich, mit Änderungsliste vor dem Installieren (DMG über Sparkle, selbst gebaut aus dem Klon)

## Installation

Voraussetzung: macOS 14 oder neuer, Apple Silicon oder Intel.

1. Auf der [Release-Seite](https://github.com/Dub76/Screenshots-App/releases/latest) `Screenshots-<Version>.dmg` laden.
2. Das DMG öffnen und **Screenshots** auf **Programme** ziehen.
3. Screenshots aus „Programme“ öffnen.

### Erster Start: „Dennoch öffnen“

Die App ist mit einem eigenen Zertifikat signiert, aber nicht von Apple notarisiert (das bräuchte ein kostenpflichtiges Entwicklerkonto). macOS blockiert sie deshalb beim ersten Öffnen mit dem Hinweis, dass die App nicht geprüft werden kann. Ein Rechtsklick auf „Öffnen“ hilft seit macOS 15 nicht mehr. So geht es:

1. Den Hinweis mit **Fertig** schließen.
2. **Systemeinstellungen** → **Datenschutz & Sicherheit** öffnen und ganz nach unten zum Bereich **Sicherheit** scrollen.
3. Bei „Screenshots wurde blockiert …“ auf **Dennoch öffnen** klicken. Der Knopf erscheint nur etwa eine Stunde nach dem Startversuch; sonst die App noch einmal öffnen.
4. Mit dem Anmeldepasswort bestätigen; fragt macOS danach noch einmal, **Öffnen** bzw. **Dennoch öffnen** wählen.

Alternativ im Terminal, nachdem die App in Programme liegt: `xattr -dr com.apple.quarantine /Applications/Screenshots.app` entfernt die Quarantäne-Markierung, die der Browser beim Laden setzt; danach öffnet die App ohne Rückfrage.

Danach startet die App wie jede andere. Das ist nur beim ersten Start nötig: Updates installiert die App selbst, und dabei entfernt Sparkle die Quarantäne-Markierung des neuen Programms. Aus dem Klon gebaute Updates (`git pull`, `./build.sh`) bekommen gar keine.

> [!TIP]
> Wer prüfen will, dass das DMG unverändert ist: die `.sha256` aus dem Release daneben legen und im Terminal `shasum -a 256 -c Screenshots-<Version>.dmg.sha256` ausführen. Erwartet wird `OK`.

### Berechtigungen geben

- **Bildschirmaufnahme:** Bei der ersten Aufnahme fragt macOS. Freigeben unter Systemeinstellungen → Datenschutz & Sicherheit → Bildschirmaufnahme (ab macOS 15: „Bildschirm- & Systemaudioaufnahme“), dann Screenshots neu starten.
- **Bedienungshilfen:** nur für den automatisch scrollenden Scroll-Screenshot, gleicher Ort unter „Bedienungshilfen“.

Was die App beim ersten Start sonst fragt, steht unter [Datenschutz und Berechtigungen](#datenschutz-und-berechtigungen).

### Updates

Die App sucht einmal täglich nach einer neuen Version und fragt vor dem Installieren; von Hand über **Nach Updates suchen** im Menü in der Menüleiste oder im App-Menü „Screenshots“. Die Freigaben bleiben bei Updates erhalten.

### Deinstallieren

Screenshots aus „Programme“ in den Papierkorb legen. Einstellungen liegen in `~/Library/Preferences/io.github.dub76.screenshots.plist`, der Text-Cache in `~/Library/Caches/local.screenshots`. Die Freigaben unter Datenschutz & Sicherheit lassen sich dort mit „−“ entfernen. Die macOS-Screenshot-Einstellungen stellt die Bildschirmfoto-App (⌘⇧5) → Optionen zurück.

## Tastenkürzel

| Aufnahme | | Editor-Werkzeuge | |
|---|---|---|---|
| ⌥⇧4 (einstellbar) | Bereich, global | <kbd>V</kbd> | Auswahl |
| ⌘1 | Bereich | <kbd>A</kbd> / <kbd>U</kbd> / <kbd>R</kbd> / <kbd>O</kbd> | Pfeil / Linie / Rechteck / Ellipse |
| ⌘2 | Fenster | <kbd>P</kbd> / <kbd>H</kbd> | Stift / Textmarker |
| ⌘3 | Bildschirm | <kbd>T</kbd> / <kbd>N</kbd> | Text / Nummer |
| ⌘4 | Scroll-Screenshot | <kbd>L</kbd> / <kbd>I</kbd> | Lupe / Pipette |
| ⇧⌘1 | Letzten Bereich erneut | <kbd>S</kbd> / <kbd>B</kbd> / <kbd>X</kbd> / <kbd>F</kbd> | Schwärzen / Blur / Verpixeln / Spotlight |
| ⌘5 | Bildschirmvideo | <kbd>C</kbd> | Zuschneiden |

In der Galerie: Pfeiltasten wählen, ⇧ + Pfeil erweitert die Auswahl, ⏎ öffnet den Editor. Im Editor: ⌘Z / ⇧⌘Z, ⌘S sichert eine Kopie, Esc schließt.

## Datenschutz und Berechtigungen

Bilder und erkannter Text bleiben auf dem Mac. Die App verbindet sich nur für die Update-Prüfung mit GitHub.

| Berechtigung | Wofür |
|---|---|
| Bildschirmaufnahme | alle Aufnahmen |
| Mikrofon | nur Bildschirmvideos mit „Video mit Mikrofon“ |
| Bedienungshilfen | nur der automatisch scrollende Scroll-Screenshot |

Beim ersten Start fragt die App, ob sie zwei Dinge außerhalb der App ändern darf (beide vorab eingeschaltet, nichts passiert ohne „Weiter“):

- die macOS-Screenshots (⌘⇧3/4/5) so umstellen, dass sie als Datei im gewählten Ordner landen und ohne die schwebende Mini-Vorschau von macOS erscheinen; die App zeigt stattdessen ihre eigene Vorschau. Zurückstellen: Bildschirmfoto-App (⌘⇧5) → Optionen.
- beim Anmelden starten. Abschaltbar im Menü in der Menüleiste.

## Entwicklung

### Aus dem Quellcode bauen

Voraussetzungen: macOS 14 oder neuer und Xcode bzw. die Command Line Tools (für `swiftc` und, falls sich das Icon ändert, `actool`).

```bash
git clone https://github.com/Dub76/Screenshots-App.git
cd Screenshots-App
./build.sh
open /Applications/Screenshots.app
```

`build.sh` baut die App nach `/Applications/Screenshots.app` (Programme; ältere Builds in `~/Applications` entfernt es). Die Version kommt aus dem neuesten Tag (`v1.2.0` → 1.2.0), die Build-Nummer ist die Anzahl der Commits.

Signiert wird mit dem eigenen Zertifikat „Screenshots Signing“, sonst mit dem ersten „Apple Development“-Zertifikat im Schlüsselbund, sonst ad hoc. Ad hoc fragt macOS nach jedem Build erneut nach der Freigabe „Bildschirmaufnahme“. Das eigene Zertifikat legt `tools/make_signing_cert.sh` einmalig an: selbst signiert, 10 Jahre gültig, mit Sicherung (`.p12`) unter `~/Documents/Screenshots-Signing` und deren Passwort im Schlüsselbund. Die Sicherung gehört zusätzlich in einen Passwort-Manager. Ohne dieses Zertifikat müssen alle Nutzer die Freigaben nach dem nächsten Update neu erteilen.

`SPARKLE=1 APP=<Pfad> ./build.sh` baut die App für ein DMG: Sie aktualisiert sich dann nicht aus dem Klon, sondern über [Sparkle](https://sparkle-project.org) und den Appcast der GitHub-Releases (`releases/latest/download/appcast.xml`). Sparkle lädt `tools/fetch_sparkle.sh` in einer festen Version nach `vendor/` (nicht im Repo) und prüft die Prüfsumme. Updates signiert ein EdDSA-Schlüssel; der private liegt im Schlüsselbund (Konto `screenshots-app`), eine Sicherung gehört wie das Zertifikat in den Passwort-Manager. Der normale Build und die Tests brauchen Sparkle nicht.

Aus einem Klon gebaut, aktualisiert sich die App nicht über Sparkle, sondern aus dem Klon: Der Update-Check vergleicht einmal täglich mit den Commits auf `main` und macht nach Bestätigung `git pull --ff-only` und `./build.sh`. Steht der Klon auf einem anderen Branch (etwa nach dem Test eines Pull Requests), bietet die App an, zuerst zurück zu `main` zu wechseln; der Branch bleibt erhalten. Mit nicht gesicherten Änderungen oder ohne Branch wechselt sie nicht.

### Release veröffentlichen

Ein Versions-Tag baut das Release auf GitHub Actions (`.github/workflows/release.yml`): Es ruft `release.sh` auf einem macOS-Runner auf und lädt DMG, `.sha256` und `appcast.xml` als **Entwurf** hoch. Erst „Publish release“ auf der Release-Seite macht es zum „Latest“ und damit zum Update für alle.

```bash
git switch main && git pull
git tag v1.2.0
git push origin v1.2.0   # startet den Workflow „Release“
```

Dafür braucht das Repo einmalig drei Secrets (Settings › Secrets and variables › Actions). Auf dem Mac im Klon setzen, so gehen die Schlüssel nur an GitHub:

```bash
base64 -i ~/Documents/Screenshots-Signing/"Screenshots Signing.p12" | gh secret set SIGNING_P12
security find-generic-password -s "Screenshots Signing p12" -w | gh secret set SIGNING_P12_PASSWORD
tools/fetch_sparkle.sh && d=$(mktemp -d) && vendor/Sparkle/bin/generate_keys --account screenshots-app -x "$d/key" \
  && gh secret set SPARKLE_ED_KEY < "$d/key"; rm -rf "$d"
```

Ohne Actions geht es weiter von Hand: `release.sh` baut auf dem Mac ein Release aus einem sauberen Stand mit Versions-Tag. Es verlangt das Zertifikat „Screenshots Signing“, damit Nutzer ihre Freigaben über Updates behalten. Der Workflow läuft beim Tag trotzdem an und legt einen zweiten Entwurf an, falls das Release noch fehlt; sonst bricht er beim Hochladen ab. Einen überzähligen Entwurf einfach löschen.

```bash
git tag v1.1.0
./release.sh            # baut nach dist/1.1.0/
git push origin v1.1.0
gh release create v1.1.0 dist/1.1.0/Screenshots-1.1.0.dmg dist/1.1.0/Screenshots-1.1.0.dmg.sha256 dist/1.1.0/appcast.xml --title "Screenshots 1.1.0" --notes-file dist/1.1.0/Screenshots-1.1.0.html
```

In `dist/<Version>/` liegen das Universal-DMG (Apple Silicon und Intel, mit Verknüpfung „Programme“), seine `.sha256`, der Änderungstext (Commit-Titel seit dem letzten Tag) und `appcast.xml`. Den Appcast signiert `generate_appcast` mit dem EdDSA-Schlüssel aus dem Schlüsselbund (auf Actions aus dem Secret). Weil die App `releases/latest/download/appcast.xml` abfragt, sieht sie ein Update, sobald das Release als „Latest“ markiert ist; ein Entwurf oder eine Vorabversion (Pre-release) bleibt für Nutzer unsichtbar.

### Tests

```bash
swiftc -swift-version 5 test/main.swift editor.swift gallery_model.swift stitch.swift update.swift pin.swift video.swift -o /tmp/screenshots-test && /tmp/screenshots-test
```

Gibt `OK` aus. Die Tests prüfen unter anderem Blur, Verpixeln, Schwärzen, Lupe, Linie, Spotlight, Pipette, gesicherte Markierungen, Galerie-Filter, Sortierung, Tastaturnavigation, Zusammensetzen von Scroll-Screenshots, GIF-Export, Aufräumen und die OCR samt Lesereihenfolge an gerenderten Bildern und einem echten Safari-Screenshot (`test/fixtures`). Die CI führt sie bei jedem Pull Request aus.

Das Icon entsteht aus `Icon/AppIcon.icon`; `tools/make_icon.sh` erzeugt daraus `Resources/`.

## Lizenz

MIT, siehe [LICENSE](LICENSE).
