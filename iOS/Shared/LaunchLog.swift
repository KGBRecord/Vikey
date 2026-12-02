import Foundation

/// The keyboard's launch log (D71): when each keyboard process started (S, Keyboard/LaunchMark.m), and when Vikey's
/// controller loaded (C), showed (O) and closed (X). iOS sometimes kills a new keyboard process inside its own launch
/// code, before any Vikey code runs (D70): that process's lines stop at its S line. No typed text, only times,
/// counts and memory. The keyboard writes into its own Caches (allowed without Full Access) and, with Full Access,
/// moves the lines into the app group, where the app's hidden menu reads and shares them.
///
///     2026-12-02 19:43:01 S pid=812 boot=86400s
///     2026-12-02 19:43:01 C pid=812 +180ms v=1.0.6(70) ios=27.2.1
///     2026-12-02 19:43:02 O pid=812 +420ms n=1 fa=1 mem=31MB
///     2026-12-02 19:43:09 X pid=812 n=1 mem=34MB peak=38MB
enum LaunchLog {
    static let fileName = "launch-log.txt"   // the same name as VK_LAUNCH_FILE in Keyboard/LaunchMark.h

    /// The app group's launch-log folder: one file per move from the keyboard (Keyboard/LaunchRecorder.swift), named so
    /// that sorting by name sorts by time.
    static var folder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: VKSettings.group)?
            .appendingPathComponent("launch-log", isDirectory: true)
    }

    static func files(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasPrefix("launch-") && $0.hasSuffix(".txt") }.sorted()
    }

    /// The whole log, oldest first. Build 70 kept it in one file next to the folder: that comes first.
    static func read(_ folder: URL? = folder) -> String {
        guard let folder else { return "" }
        let old = try? String(contentsOf: legacyFile(of: folder), encoding: .utf8)
        return (old ?? "") + files(in: folder).compactMap { try? String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8) }.joined()
    }

    /// Also tells the keyboard to drop the batches it still holds from before now (waiting without Full Access).
    static func clear() {
        VKSettings.defaults.set(Date().timeIntervalSince1970, forKey: VKSettings.Key.launchLogCleared)
        guard let folder else { return }
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(at: legacyFile(of: folder))
    }

    private static func legacyFile(of folder: URL) -> URL { folder.deletingLastPathComponent().appendingPathComponent(fileName) }

    /// How the keyboard processes in a log ended. One still running isn't judged.
    struct Summary: Equatable {
        var openings = 0
        /// Processes that stopped at S (iOS's launch), at C (while Vikey loaded) and at O (while the keyboard was up):
        /// the time of each one's last line. It stopped after that; the log can't tell how long after.
        var diedAtLaunch: [String] = [], diedLoading: [String] = [], diedShown: [String] = []
        var failures: Int { diedAtLaunch.count + diedLoading.count + diedShown.count }
    }

    static func summary(_ text: String, isRunning: (Int32) -> Bool = LaunchLog.isRunning) -> Summary {
        var s = Summary()
        var blocks: [(time: String, pid: Int32, last: Character)] = []
        var latest: [Int32: Int] = [:]   // pid → its process's block (a pid comes back after a reboot)
        // in the order written: each process's lines come from its own file, in its order (not sorted by the local
        // times, which a daylight-saving change can turn back)
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ")
            guard parts.count >= 4, parts[2].count == 1, let kind = parts[2].first, parts[3].hasPrefix("pid="),
                  let pid = Int32(parts[3].dropFirst(4)) else { continue }
            if kind == "O" { s.openings += 1 }
            if kind == "S" {
                latest[pid] = blocks.count
                blocks.append(("\(parts[0]) \(parts[1])", pid, kind))
            } else if let i = latest[pid] {   // by pid: two keyboard processes' lines can interleave
                blocks[i].last = kind
                blocks[i].time = "\(parts[0]) \(parts[1])"
            } else {   // its start went out with the folder's oldest files: it begins here
                latest[pid] = blocks.count
                blocks.append(("\(parts[0]) \(parts[1])", pid, kind))
            }
        }
        for (i, b) in blocks.enumerated() {
            if latest[b.pid] == i && isRunning(b.pid) { continue }   // still running: not judged
            switch b.last {
            case "S": s.diedAtLaunch.append(b.time)
            case "C": s.diedLoading.append(b.time)
            case "O": s.diedShown.append(b.time)
            default: break
            }
        }
        return s
    }

    /// Whether a process exists (one that can't be signalled, EPERM, does): a keyboard process still running.
    static func isRunning(_ pid: Int32) -> Bool { pid > 0 && (kill(pid, 0) == 0 || errno != ESRCH) }
}
