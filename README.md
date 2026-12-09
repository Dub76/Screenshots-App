# Screenshots

Eine native macOS-App zum Aufnehmen, Verwalten, Bearbeiten und Durchsuchen von Screenshots.
SwiftUI und AppKit, ohne Xcode-Projekt und ohne Abhängigkeiten.

## Funktionen

- **Aufnahme:** Bereich, Fenster, ganzer Bildschirm, Selbstauslöser, Scroll-Screenshot (manuell oder automatisch scrollend)
- **Menüleiste** mit globalem, einstellbarem Tastenkürzel (Standard ⌥⇧4)
- **Vorschau** nach jeder Aufnahme, auch für ⌘⇧3/4/5: kopieren, bearbeiten, löschen, herausziehen; wahlweise öffnet sich stattdessen gleich der Editor
- **Automatisch in die Zwischenablage** (abschaltbar)
- **Galerie:** Gruppen nach Tag, Sortierung nach Datum, Name, Größe; Mehrfachauswahl (auch per Tastatur), Drag & Drop, Papierkorb mit Rückgängig; Suche nach Name und nach Text im Bild (Texterkennung im Hintergrund, Ergebnis im Cache unter `~/Library/Caches/local.screenshots`)
- **Editor** in eigenem Fenster: Pfeil, Rechteck, Ellipse, Stift, Textmarker, Text, Nummer, Lupe, Blur, Verpixeln, Schwärzen, Zuschneiden; Markierungen bleiben bearbeitbar; Text wird direkt im Bild getippt; Rückgängig und Wiederholen; Werkzeuge per Taste: V Auswahl, A Pfeil, R Rechteck, O Ellipse, P Stift, H Textmarker, T Text, N Nummer, L Lupe, B Blur, X Verpixeln, S Schwärzen, C Zuschneiden; Rückfrage beim Beenden mit ungesicherten Änderungen
- **Texterkennung (OCR)** mit Apple Vision, komplett auf dem Gerät: liest Spalten, Tabellen (als Tab-getrennte Zeilen), Seitenleisten und lange Scroll-Screenshots in der richtigen Reihenfolge und lässt die Symbolleiste von Fenster-Screenshots weg; liest dabei auch QR-Codes und Barcodes mit
- **Aufräumen:** Screenshots nach 7–90 Tagen automatisch in den Papierkorb
- Start bei der Anmeldung, wählbarer Speicherordner
- **Update-Check:** einmal täglich gegen die Commits auf `main` bei GitHub; „Update installieren“ im Menü macht `git pull --ff-only` und `./build.sh` im Ordner, aus dem die App gebaut wurde, und startet sie neu (nur wenn das Repo auf `main` steht)

## Voraussetzungen

- macOS 14 oder neuer
- Xcode (für `swiftc` und, falls sich das Icon ändert, `actool`)

## Bauen

```bash
./build.sh
open ~/Applications/Screenshots.app
```

`build.sh` baut die App nach `~/Applications/Screenshots.app` und signiert sie mit dem ersten
„Apple Development“-Zertifikat im Schlüsselbund. Ohne Zertifikat wird ad hoc signiert; dann fragt
macOS nach jedem Build erneut nach der Freigabe „Bildschirmaufnahme“.

## Berechtigungen

- **Bildschirmaufnahme:** für alle Aufnahmen
- **Bedienungshilfen:** nur für den automatisch scrollenden Scroll-Screenshot

## Hinweis zu den macOS-Einstellungen

Beim ersten Start fragt die App, ob sie zwei Dinge außerhalb der App ändern darf (beide vorab
eingeschaltet, nichts passiert ohne „Weiter“):

- die macOS-Screenshots (⌘⇧3/4/5) so umstellen, dass sie als Datei im gewählten Ordner landen und
  ohne die schwebende Mini-Vorschau von macOS erscheinen; die App zeigt stattdessen ihre eigene
  Vorschau. Zurückstellen: Bildschirmfoto-App (⌘⇧5) → Optionen.
- beim Anmelden starten. Abschaltbar im Menü in der Menüleiste.

## Tests

```bash
swiftc -swift-version 5 test/main.swift editor.swift gallery_model.swift stitch.swift update.swift -o /tmp/screenshots-test && /tmp/screenshots-test
```

Gibt `OK` aus. Die Tests prüfen unter anderem Blur, Verpixeln, Schwärzen, Lupe, Sortierung,
Zusammensetzen von Scroll-Screenshots, Aufräumen und die OCR samt Lesereihenfolge an gerenderten
Bildern und einem echten Safari-Screenshot (`test/fixtures`).

## Lizenz

MIT, siehe [LICENSE](LICENSE).
