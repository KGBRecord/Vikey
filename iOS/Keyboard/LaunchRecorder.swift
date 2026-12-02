import Foundation

/// The keyboard's side of the launch log (Shared/LaunchLog.swift): the C, O and X lines, then, once the keyboard is
/// up, the move into the app group's launch-log folder. All file work runs on one utility queue, after the moment it
/// records.
///
/// No lock: iOS kills a keyboard it suspends while it holds a file lock in the app group (0xdead10cc), the kind of
/// stop this log is for. Instead no file is ever written by two processes:
/// - each process writes only its own file, `launch-log.txt.<time>-<pid>.live` (LaunchMark.m starts it);
/// - only its process turns it into a batch (`launch-log.txt.<time>-<pid>-<n>.moving`), by renaming it on this queue
///   after its own writes; a process that is gone writes nothing, so anyone may take its file;
/// - each batch becomes its own file in the folder, written whole (atomically) and named after the batch, then the
///   batch is deleted. A move cut off anywhere leaves the batch, and sending it again rewrites the same file.
enum LaunchRecorder {
    private static let queue = DispatchQueue(label: "vikey.launchlog", qos: .utility)
    private static var openings = 0
    /// Off under XCTest: the keyboard tests open hundreds of keyboards, and the simulator lets them write the app group.
    private static let on = NSClassFromString("XCTestCase") == nil
    /// This process's own file, which LaunchMark.m started.
    static let liveURL: URL? = VKLaunchLogPath().map { URL(fileURLWithPath: String(cString: $0)) }
    static let sharedFolder: URL? = LaunchLog.folder

    /// Vikey's controller is loading (loadView).
    static func loading() {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        add("C", "\(sinceLaunch()) v=\(v)(\(b)) ios=\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")
    }

    /// The keyboard is up (viewDidAppear). Then the lines move to the app group.
    static func shown(fullAccess: Bool) {
        openings += 1
        add("O", "\(sinceLaunch()) n=\(openings) fa=\(fullAccess ? 1 : 0) mem=\(Int(Footprint.read()?.now ?? 0))MB")
        if on, let liveURL { queue.async { _ = move(live: liveURL, to: sharedFolder) } }
    }

    /// The keyboard is going away (viewWillDisappear). The close moves too: a process iOS ends later, unseen, has
    /// then closed normally in the app's copy.
    static func closed() {
        let m = Footprint.read()
        add("X", "n=\(openings) mem=\(Int(m?.now ?? 0))MB peak=\(Int(m?.peak ?? 0))MB")
        if on, let liveURL { queue.async { _ = move(live: liveURL, to: sharedFolder) } }
    }

    /// Moves this process's lines (`live`, written only by this process, on this queue), the files of keyboard
    /// processes that are gone and build 70's single file into the folder, oldest first. Without Full Access the app
    /// group is read-only: batches wait (the newest ~64 KB) for an opening with it. False when nothing moved.
    /// Lines written before `clearedAt` (the app's last clear) are dropped, not sent. (Read here, off the main thread,
    /// not through VKSettings.defaults, which counts the keyboard's reads.)
    @discardableResult static func move(live: URL, to folder: URL?, isAlive: (Int32) -> Bool = LaunchRecorder.isAlive,
                                        clearedAt: Double = UserDefaults(suiteName: VKSettings.group)?.double(forKey: VKSettings.Key.launchLogCleared) ?? 0) -> Bool {
        let fm = FileManager.default
        let dir = live.deletingLastPathComponent(), prefix = LaunchLog.fileName + "."
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        // older lines first: build 70's file, then processes that are gone, then this one
        if names.contains(LaunchLog.fileName) { take(dir.appendingPathComponent(LaunchLog.fileName), in: dir) }
        for n in names.sorted() where n.hasPrefix(prefix) && n.hasSuffix(".live") && n != live.lastPathComponent {
            if let pid = Int32(n.dropLast(".live".count).split(separator: "-").last ?? ""), !isAlive(pid) {
                take(dir.appendingPathComponent(n), in: dir)
            }
        }
        take(live, in: dir)
        let waiting = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasPrefix(prefix) && $0.hasSuffix(".moving") }.sorted()
        guard !waiting.isEmpty else { return false }
        var sent = false
        if let folder, (try? fm.createDirectory(at: folder, withIntermediateDirectories: true)) != nil {
            for b in waiting {
                let batch = dir.appendingPathComponent(b)
                guard let all = try? Data(contentsOf: batch) else { continue }
                let data = lines(of: all, since: clearedAt)
                if data.isEmpty { unlink(batch.path); continue }   // all from before the app's last clear
                let name = "launch-" + b.dropFirst(prefix.count).dropLast(".moving".count) + ".txt"
                guard (try? data.write(to: folder.appendingPathComponent(name), options: .atomic)) != nil else { break }
                unlink(batch.path)
                sent = true
            }
            for f in LaunchLog.files(in: folder).dropLast(keptFiles) { unlink(folder.appendingPathComponent(f).path) }
        }
        if !sent {   // keep the newest ~64 KB of waiting batches
            var total = 0
            for b in waiting.reversed() {
                let path = dir.appendingPathComponent(b).path
                total += ((try? fm.attributesOfItem(atPath: path)[.size] as? Int) ?? nil) ?? 0
                if total > 64_000 { unlink(path) }
            }
        }
        return sent
    }

    /// The lines written at or after `cutoff` (seconds since 1970), by each line's own time. Sending a batch again
    /// filters it the same way, so it rewrites the same file.
    static func lines(of data: Data, since cutoff: Double) -> Data {
        guard cutoff > 0, let text = String(data: data, encoding: .utf8) else { return data }
        let kept = text.split(separator: "\n").filter { line in
            guard let t = stamp.date(from: String(line.prefix(19))) else { return true }
            return t.timeIntervalSince1970 >= cutoff
        }
        return kept.isEmpty ? Data() : Data((kept.joined(separator: "\n") + "\n").utf8)
    }

    /// How many moved batches the folder keeps (two per opening, about a hundred bytes each).
    static let keptFiles = 600

    /// A process that no longer exists can't write to its file. One that can't be signalled (EPERM) counts as alive.
    static func isAlive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 || errno != ESRCH }

    private static var batches = 0   // for unique batch names (moves run on the queue)

    /// Renames a file that nothing writes to anymore into the next batch, unless it's empty.
    private static func take(_ file: URL, in dir: URL) {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? nil else { return }
        guard size > 0 else { unlink(file.path); return }
        batches += 1
        let name = "\(LaunchLog.fileName).\(batchStamp.string(from: Date()))-\(getpid())-\(String(format: "%05d", batches)).moving"
        _ = rename(file.path, dir.appendingPathComponent(name).path)
    }

    /// Appends with one O_APPEND write (LaunchMark.m writes the same way).
    private static func append(_ data: Data, to url: URL) -> Bool {
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } == data.count
    }

    private static let batchStamp: DateFormatter = {   // sorts by name in time order (UTC: no daylight saving)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd-HHmmss.SSS"
        return f
    }()

    private static func add(_ kind: String, _ text: String) {
        guard on, let liveURL else { return }
        let now = Date(), pid = getpid()
        queue.async {
            let line = "\(stamp.string(from: now)) \(kind) pid=\(pid) \(text)\n"
            _ = append(Data(line.utf8), to: liveURL)
        }
    }

    private static func sinceLaunch() -> String {
        var t = timespec()
        clock_gettime(CLOCK_MONOTONIC, &t)
        let now: Double = Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
        let ms: Double = (now - VKLaunchUptime()) * 1000
        return "+\(Int(ms))ms"
    }

    private static let stamp: DateFormatter = {   // used on the queue only (and by the tests)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()
}
