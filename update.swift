import AppKit
import UserNotifications
#if SPARKLE
import Sparkle
#endif

/// How many commits `main` on GitHub is ahead of the built commit, from the compare API's answer
/// (`GET /repos/<owner>/<repo>/compare/<built>...main`). 0 when the build is current or newer, nil if unreadable.
func commitsBehind(compareJSON data: Data) -> Int? {
    guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let status = o["status"] as? String, let ahead = o["ahead_by"] as? Int else { return nil }
    return status == "ahead" || status == "diverged" ? ahead : 0
}

/// What the new commits on `main` change, newest first, from the same compare answer: each commit's first line.
/// A pull request's merge commit stands for its title (the message's second line), and repeated lines appear once,
/// since a pull request's title is often its commit's first line too.
func newChanges(compareJSON data: Data) -> [String] {
    guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let commits = o["commits"] as? [[String: Any]] else { return [] }
    var seen = Set<String>()
    return commits.reversed().compactMap { c -> String? in
        guard let message = (c["commit"] as? [String: Any])?["message"] as? String else { return nil }
        let lines = message.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard var line = lines.first else { return nil }
        if line.hasPrefix("Merge pull request "), lines.count > 1 { line = lines[1] }
        return seen.insert(line).inserted ? line : nil
    }
}

/// The text of the install question: the changes as a list, at most `limit` lines.
func changeList(_ changes: [String], limit: Int = 12) -> String {
    var lines = changes.prefix(limit).map { "• \($0)" }
    if changes.count > limit { lines.append("… und \(changes.count - limit) weitere") }
    return lines.joined(separator: "\n")
}

/// Where the local clone stands before an update, from `git rev-parse --abbrev-ref HEAD` and
/// `git status --porcelain --untracked-files=no`. Only a clean other branch may be left for `main`:
/// uncommitted changes would be carried along or block the switch, and commits on a detached HEAD
/// belong to no branch and would get lost. Untracked files stay put on a switch, so they do not count.
enum CloneState: Equatable { case onMain, branch(String), dirty(String), detached }

func cloneState(head: String, status: String) -> CloneState {
    let b = head.trimmingCharacters(in: .whitespacesAndNewlines)
    if b == "main" { return .onMain }
    if b == "HEAD" { return .detached }
    return status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .branch(b) : .dirty(b)
}

/// Bundle identifier of builds before 2026-12: its settings move once to the new identifier.
let legacyBundleID = "local.screenshots"

/// Copies the settings of an earlier bundle identifier into `domain`, but only while `domain` has none of its own,
/// so it runs once and never overwrites newer settings. True if it copied.
@discardableResult
func adoptDefaults(from old: String, into domain: String, _ d: UserDefaults = .standard) -> Bool {
    guard old != domain, let settings = d.persistentDomain(forName: old), !settings.isEmpty,
          d.persistentDomain(forName: domain)?.isEmpty ?? true else { return false }
    d.setPersistentDomain(settings, forName: domain)
    return true
}

/// Checks GitHub for newer commits on `main` than the one this app was built from, and installs them
/// by pulling and rebuilding the local repository. build.sh writes the commit, repository and folder into Info.plist.
/// A new update is announced once in a notification; clicking it asks to install.
@MainActor final class Updater: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    /// New commits on `main`; 0 = up to date or not checked yet.
    @Published private(set) var available = 0
    /// Their first lines, newest first (newChanges).
    @Published private(set) var changes: [String] = []
    @Published private(set) var installing = false

    private let info = Bundle.main.infoDictionary ?? [:]
    private var commit: String? { info["GitCommit"] as? String }
    private var repo: String? { info["GitHubRepo"] as? String }       // "owner/name"
    private var folder: String? { info["SourceFolder"] as? String }   // local clone build.sh ran in
    var enabled: Bool { commit != nil && repo != nil && folder != nil }
    private var timer: Timer?

#if SPARKLE
    /// DMG build (SPARKLE=1 ./build.sh): Sparkle checks the appcast in Info.plist daily, asks and installs.
    private let sparkle = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    let usesSparkle = true
    func checkWithSparkle() { sparkle.checkForUpdates(nil) }
#else
    let usesSparkle = false
    func checkWithSparkle() {}
#endif

    override init() {
        super.init()
        guard enabled else { return }
        UNUserNotificationCenter.current().delegate = self
        // Runs all day from the menu bar: look at most once a day, silently.
        checkIfDue()
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
    }

    private func checkIfDue() {
        let last = UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date ?? .distantPast
        if Date.now.timeIntervalSince(last) > 86_400 { Task { await check(manual: false) } }
    }

    /// manual: reports the result (also "up to date" and errors) in an alert.
    func check(manual: Bool) async {
        guard let commit, let repo,
              let url = URL(string: "https://api.github.com/repos/\(repo)/compare/\(commit)...main") else { return }
        var req = URLRequest(url: url)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            // 404: the built commit was never pushed, so GitHub cannot compare it.
            guard code == 200, let n = commitsBehind(compareJSON: data) else {
                throw NSError(domain: "Update", code: code, userInfo: [NSLocalizedDescriptionKey:
                    code == 404 ? "Der gebaute Stand \(commit.prefix(7)) ist nicht auf GitHub." : "GitHub antwortet mit HTTP \(code)."])
            }
            UserDefaults.standard.set(Date.now, forKey: "lastUpdateCheck")
            available = n
            changes = n > 0 ? newChanges(compareJSON: data) : []
            if manual {
                if n > 0 { confirmInstall() }
                else { alert("Screenshots ist aktuell", "Gebaut aus \(commit.prefix(7)), dem neuesten Stand von main.") }
            } else if n > 0 {
                notifyOnce(commit: commit, count: n)
            }
        } catch {
            NSLog("Update check failed: \(error)")
            if manual { alert("Update-Prüfung fehlgeschlagen", error.localizedDescription) }
        }
    }

    /// Shows the new changes and installs them if the user agrees.
    func confirmInstall() {
        guard available > 0, !installing else { return }
        NSApp.activate()
        let a = NSAlert()
        a.messageText = available == 1 ? "1 neue Änderung installieren?" : "\(available) neue Änderungen installieren?"
        a.informativeText = (changes.isEmpty ? "" : changeList(changes) + "\n\n")
            + "Screenshots wird dabei neu gebaut und danach neu gestartet."
        a.addButton(withTitle: "Installieren")
        a.addButton(withTitle: "Später")
        if a.runModal() == .alertFirstButtonReturn { install() }
    }

    /// One notification per state of main: again only when more commits arrive or after an update.
    private func notifyOnce(commit: String, count: Int) {
        let key = "\(commit) \(count)"
        guard UserDefaults.standard.string(forKey: "notifiedUpdate") != key else { return }
        let content = UNMutableNotificationContent()
        content.title = "Update für Screenshots verfügbar"
        content.body = count == 1 ? (changes.first ?? "1 neue Änderung")
            : "\(count) neue Änderungen" + (changes.first.map { ", zuletzt: \($0)" } ?? "")
        let center = UNUserNotificationCenter.current()
        Task {
            guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
            try? await center.add(UNNotificationRequest(identifier: "update", content: content, trigger: nil))
            UserDefaults.standard.set(key, forKey: "notifiedUpdate")
        }
    }

    // Show the banner also while the app is in front, and ask to install when it is clicked.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .list] }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await confirmInstall()
    }

    /// `git pull --ff-only` and `./build.sh` in the local clone, then restarts the new build.
    /// If the clone is on another branch (after testing a pull request), offers to switch back to `main` first.
    func install() {
        guard let folder, !installing else { return }
        var switchToMain = false
        if let head = git(["rev-parse", "--abbrev-ref", "HEAD"], in: folder),
           let status = git(["status", "--porcelain", "--untracked-files=no"], in: folder) {
            switch cloneState(head: head, status: status) {
            case .onMain: break
            case .dirty(let b):
                alert("Update nicht möglich", "Das Repository steht auf „\(b)“ und hat nicht gesicherte Änderungen. "
                    + "Screenshots wechselt deshalb nicht zu main. Die Änderungen sichern oder verwerfen und dann erneut aktualisieren.")
                return
            case .detached:
                alert("Update nicht möglich", "Das Repository steht auf keinem Branch (losgelöster HEAD). "
                    + "Screenshots wechselt deshalb nicht zu main. Im Terminal mit „git switch main“ zurückwechseln.")
                return
            case .branch(let b):
                NSApp.activate()
                let a = NSAlert()
                a.messageText = "Zurück zu main wechseln?"
                a.informativeText = "Das Repository steht auf „\(b)“. Updates kommen von main. "
                    + "Der Branch „\(b)“ bleibt erhalten."
                a.addButton(withTitle: "Zu main wechseln und aktualisieren")
                a.addButton(withTitle: "Abbrechen")
                guard a.runModal() == .alertFirstButtonReturn else { return }
                switchToMain = true
            }
        }
        installing = true
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.currentDirectoryURL = URL(fileURLWithPath: folder)
        // Only main: pulling into another branch would merge into work in progress.
        p.arguments = ["-c", """
            set -e
            \(switchToMain ? "git switch main" : "")
            [[ "$(git symbolic-ref --short HEAD)" == main ]] || { echo "Das Repository ist nicht auf main, sondern auf $(git symbolic-ref --short HEAD)." >&2; exit 1; }
            git pull --ff-only
            ./build.sh
            """]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.terminationHandler = { proc in
            let log = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let ok = proc.terminationStatus == 0
            DispatchQueue.main.async {
                self.installing = false
                guard ok else {
                    NSLog("Update failed: \(log)")
                    self.alert("Update fehlgeschlagen", String(log.suffix(800)))
                    return
                }
                // Start the new build once this process has quit.
                let relaunch = Process()
                relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
                relaunch.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
                try? relaunch.run()
                NSApp.terminate(nil)
            }
        }
        do { try p.run() } catch { installing = false; alert("Update fehlgeschlagen", error.localizedDescription) }
    }

    /// Output of a quick git command in the clone, nil if it fails.
    private func git(_ args: [String], in folder: String) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = args
        p.currentDirectoryURL = URL(fileURLWithPath: folder)
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? String(data: data, encoding: .utf8) : nil
    }

    private func alert(_ title: String, _ text: String) {
        NSApp.activate()
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }
}
