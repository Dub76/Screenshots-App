import AppKit

/// How many commits `main` on GitHub is ahead of the built commit, from the compare API's answer
/// (`GET /repos/<owner>/<repo>/compare/<built>...main`). 0 when the build is current or newer, nil if unreadable.
func commitsBehind(compareJSON data: Data) -> Int? {
    guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let status = o["status"] as? String, let ahead = o["ahead_by"] as? Int else { return nil }
    return status == "ahead" || status == "diverged" ? ahead : 0
}

/// Checks GitHub for newer commits on `main` than the one this app was built from, and installs them
/// by pulling and rebuilding the local repository. build.sh writes the commit, repository and folder into Info.plist.
@MainActor final class Updater: ObservableObject {
    /// New commits on `main`; 0 = up to date or not checked yet.
    @Published private(set) var available = 0
    @Published private(set) var installing = false

    private let info = Bundle.main.infoDictionary ?? [:]
    private var commit: String? { info["GitCommit"] as? String }
    private var repo: String? { info["GitHubRepo"] as? String }       // "owner/name"
    private var folder: String? { info["SourceFolder"] as? String }   // local clone build.sh ran in
    var enabled: Bool { commit != nil && repo != nil && folder != nil }
    private var timer: Timer?

    init() {
        guard enabled else { return }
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
            if manual { alert(n > 0 ? "Update verfügbar" : "Screenshots ist aktuell",
                              n > 0 ? "\(n) neue Änderung(en) auf GitHub." : "Gebaut aus \(commit.prefix(7)), dem neuesten Stand von main.") }
        } catch {
            NSLog("Update check failed: \(error)")
            if manual { alert("Update-Prüfung fehlgeschlagen", error.localizedDescription) }
        }
    }

    /// `git pull --ff-only` and `./build.sh` in the local clone, then restarts the new build.
    func install() {
        guard let folder, !installing else { return }
        installing = true
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.currentDirectoryURL = URL(fileURLWithPath: folder)
        // Only main: pulling into another branch would merge into work in progress.
        p.arguments = ["-c", """
            set -e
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

    private func alert(_ title: String, _ text: String) {
        NSApp.activate()
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }
}
