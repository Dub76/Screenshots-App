# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

# Screenshots-App

Native macOS-App (SwiftUI/AppKit) zum Aufnehmen, Verwalten und Bearbeiten von Screenshots. Kein Xcode-Projekt, keine Abhängigkeiten, nur `swiftc`. Details in `README.md`.

## Befehle

- Bauen und installieren: `./build.sh` (baut nach `/Applications/Screenshots.app`, signiert mit dem eigenen Zertifikat "Screenshots Signing" aus `tools/make_signing_cert.sh`, sonst "Apple Development", sonst ad hoc)
- Starten: `open /Applications/Screenshots.app`
- DMG-Build mit Sparkle-Updates: `SPARKLE=1 APP=/tmp/Screenshots.app ./build.sh` (lädt Sparkle per `tools/fetch_sparkle.sh` nach `vendor/`, kompiliert mit `-D SPARKLE`, schreibt `SUFeedURL`/`SUPublicEDKey` statt `GitCommit`/`SourceFolder`)
- Release bauen (auf dem Mac, sauberer Stand mit Tag `vX.Y.Z`): `./release.sh` → `dist/<Version>/` mit Universal-DMG, `.sha256`, `appcast.xml`. Veröffentlichen (Tag pushen, GitHub-Release) nur mit Markus' Freigabe.
- Tests (müssen `OK` ausgeben):
  `swiftc -swift-version 5 test/main.swift editor.swift gallery_model.swift stitch.swift update.swift pin.swift video.swift -o /tmp/screenshots-test && /tmp/screenshots-test`
- Test-Hooks der laufenden App (Startargumente, ausgewertet in `Store.init` in `store.swift`):
  - `open -a Screenshots --args -captureOnLaunch YES`: Vollbild-Aufnahme beim Start
  - `open -a Screenshots --args -scrollTestRect 100,100,400,300` (optional `-scrollTestAuto YES`): 2 s Scroll-Aufnahme in diesem Bereich

## Tests

- `test/main.swift` ist ein Skript aus Top-Level-`assert`s, kein XCTest. Einzelne Tests lassen sich nicht auswählen; zum Eingrenzen vorübergehend Teile auskommentieren.
- Ohne `-O` bauen, sonst fallen die `assert`s weg. Ein Fehler zeigt sich am Exit-Code (Vision schreibt eigene Meldungen nach stdout).
- Die App-Dateien (`main.swift` mit `@main`, `store.swift`, `gallery.swift`, `preview.swift`, `settings.swift`) und `scroll_capture.swift` sind nicht im Test-Build. Testbare Logik gehört deshalb als freie Funktion in `editor.swift`, `gallery_model.swift`, `stitch.swift` oder `update.swift`.
- OCR-Tests laufen gegen gerenderte Bilder und den echten Safari-Screenshot `test/fixtures/safari-tabellen.png`.

## Architektur

- `main.swift`: App-Einstieg (`ScreenshotsApp`, `AppDelegate`), Menüleiste (`MenuContent`), Menübefehle (`AppCommands`), globale Tastenkürzel (`GlobalShortcut`) über Carbon `RegisterEventHotKey` (`HotKey`, braucht keine Bedienungshilfen).
- `store.swift`: `Store` (zentraler `ObservableObject`: Speicherordner, Einstellungen in `UserDefaults`, Ordner-Überwachung per `DispatchSource`, Aufräumen, Aufnahme, Dateiaktionen) und die Systemordner-Helfer.
- `gallery.swift`: Galerie (`ContentView`, `Cell`, `Thumb`) und das Editorfenster (`EditorWindow`).
- `preview.swift`: schwebende Vorschau nach einer Aufnahme (`PreviewPanel`, `CapturePreview`).
- `settings.swift`: Einstellungen (`SettingsView`, Tastennamen `keyNames`) und der Erststart-Dialog (`FirstRunView`).
- `pin.swift`: Anheften. `Pins.shared` (`ObservableObject`, das Menüleisten-Menü zeigt daraus „Durchklicken beenden“/„Angeheftete lösen“) hält die `PinPanel`s (`NSPanel`, `.floating`, alle Spaces). Ohne `Store`, damit der Editor es im Test-Build nutzen kann.
- `video.swift`: Bildschirmvideo. `Recorder.shared` wählt den Bereich per `screencapture -i -o -x` (Rect aus dem Tag, `selectionRect`), nimmt mit `screencapture -v -k -R…` auf (Ton nur mit `-g`, Schalter `videoAudio`; braucht `NSMicrophoneUsageDescription` in `build.sh`) und stoppt per SIGINT (`interrupt()`; die Datei bleibt erhalten). GIF-Export (`makeGIF`, `GIFWriter`), `isVideo`, `durationLabel`, `panelOrigin`. Ohne `Store`, im Test-Build.
- Aufnahmen laufen über `/usr/sbin/screencapture` als Prozess. Die App schreibt außerdem per `defaults` in `com.apple.screencapture`, damit die macOS-Screenshots (⌘⇧3/4/5) im selben Ordner landen; die Galerie erkennt neue Dateien über die Ordner-Überwachung, nicht über einen eigenen Aufnahmeweg.
- Screenshots erkennt die App am Datei-Tag, das macOS beim Aufnehmen setzt (`isScreenCapture`, `captureTag`); bearbeitete Kopien haben es nicht. Fenster-Aufnahmen und Skalierung leiten sich ebenfalls aus diesen Tags ab.
- `editor.swift`: Werkzeuge (`Tool`), Markierungen (`Mark`) als bearbeitbare Daten, die erst beim Rendern (`Picture`, `ImageRenderer`) ins Bild gehen; Blur/Verpixeln/Schwärzen (`obscured`), Lupe; OCR mit Vision inklusive eigener Lesereihenfolge (`readingOrder`: Spalten, Tabellen als Tab-getrennte Zeilen) und Wegschneiden der Fenster-Symbolleiste (`toolbarHeight`).
- `scroll_capture.swift` + `stitch.swift`: Scroll-Screenshot nimmt wiederholt Einzelbilder auf und setzt sie über Zeilensignaturen (`rowSignatures`, `scrollOffset`) zusammen. Automatisches Scrollen braucht Bedienungshilfen.
- `gallery_model.swift`: reine Logik der Galerie (Sortieren, Tagesgruppen, abgelaufene Screenshots).
- `update.swift`: `Updater` prüft täglich die GitHub-Commits gegen `GitCommit` aus `Info.plist`, meldet ein neues Update einmal per Mitteilung (`UserNotifications`) und zeigt vor dem Installieren die Änderungsliste (`newChanges`); `build.sh` schreibt dafür `GitCommit`, `GitHubRepo` und `SourceFolder` hinein. Im DMG-Build (`#if SPARKLE`) übernimmt Sparkle (`SPUStandardUpdaterController` in `Updater`), `Updater.enabled` ist dann false.

## Regeln

- Neue `.swift`-Dateien in `build.sh`, in den Test-Befehl (`README.md`, hier) und in `.github/workflows/ci.yml` eintragen (Quellen stehen in allen drei Stellen).
- Zielplattform: macOS 14 oder neuer, Swift 5 Sprachmodus.
- Die App aktualisiert sich selbst per `git pull --ff-only` und `./build.sh` im Quellordner (`update.swift`). Den Installationspfad in `build.sh` nicht ändern, ohne `README.md` mitzuziehen.
- Bundle-ID ist `io.github.dub76.screenshots` (bis 2026-12 `local.screenshots`; `adoptDefaults` übernimmt deren Einstellungen einmal). Nicht mehr ändern: Freigaben und Einstellungen hängen daran.
- Vor einem Neubau die laufende App beenden. Bildschirmaufnahme-Freigabe bleibt nur bei stabiler Signatur erhalten.
- Icon: Quelle ist `Icon/AppIcon.icon`, `tools/make_icon.sh` erzeugt `Resources/`. `build.sh` ruft es nur auf, wenn sich das Icon geändert hat.
- UI-Texte und README sind deutsch.
