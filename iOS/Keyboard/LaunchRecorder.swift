import Foundation

/// The keyboard's side of the launch log (Shared/LaunchLog.swift): the C, O and X lines, then, once the keyboard is
/// up, the move into the app group's launch-log folder. All file work runs on one utility queue, after the moment it records.
enum LaunchRecorder {
    private static let queue = DispatchQueue(label: "vikey.launchlog", qos: .utility)
    private static var openings = 0
    /// Off under XCTest: the keyboard tests open hundreds of keyboards, and the simulator lets them write the app group.
    private static let on = NSClassFromString("XCTestCase") == nil
    /// The keyboard's own copy, where LaunchMark.m writes its first line (from $HOME, as it does).
    static let ownURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory())
        .appendingPathComponent("Library/Caches/" + LaunchLog.fileName)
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
        if on { queue.async { _ = move(from: ownURL, to: sharedFolder) } }
    }

    /// The keyboard is going away (viewWillDisappear).
    static func closed() {
        let m = Footprint.read()
        add("X", "n=\(openings) mem=\(Int(m?.now ?? 0))MB peak=\(Int(m?.peak ?? 0))MB")
    }

    /// Moves the keyboard's lines into the app group's launch-log folder. No lock: iOS kills a keyboard it suspends
    /// while it holds a file lock in the app group (0xdead10cc), the kind of stop this log is for. Instead:
    /// - the lines are taken by renaming the keyboard's file to a batch (`<file>.<time>-<pid>-<n>.moving`); a process
    ///   starting meanwhile writes a new file, taken next time;
    /// - each batch becomes its own file in the folder, written whole (atomically) and named after the batch, then the
    ///   batch is deleted. A move cut off anywhere leaves the batch, and sending it again rewrites the same file: no
    ///   line is lost or doubled. Nothing in the folder is ever appended to or rewritten in place.
    /// Without Full Access the app group is read-only: batches wait (the newest ~64 KB) for an opening with it.
    /// False when nothing moved.
    @discardableResult static func move(from own: URL, to folder: URL?) -> Bool {
        let fm = FileManager.default
        let ownDir = own.deletingLastPathComponent(), prefix = own.lastPathComponent + "."
        if let size = (try? fm.attributesOfItem(atPath: own.path)[.size] as? Int) ?? nil, size > 0 {
            batches += 1
            let name = "\(prefix)\(batchStamp.string(from: Date()))-\(getpid())-\(String(format: "%05d", batches)).moving"
            _ = rename(own.path, ownDir.appendingPathComponent(name).path)
        }
        let waiting = ((try? fm.contentsOfDirectory(atPath: ownDir.path)) ?? [])
            .filter { $0.hasPrefix(prefix) && $0.hasSuffix(".moving") }.sorted()   // oldest first
        guard !waiting.isEmpty else { return false }
        var sent = false
        if let folder, (try? fm.createDirectory(at: folder, withIntermediateDirectories: true)) != nil {
            for b in waiting {
                let batch = ownDir.appendingPathComponent(b)
                guard let data = try? Data(contentsOf: batch) else { continue }
                let name = "launch-" + b.dropFirst(prefix.count).dropLast(".moving".count) + ".txt"
                guard (try? data.write(to: folder.appendingPathComponent(name), options: .atomic)) != nil else { break }
                unlink(batch.path)
                sent = true
            }
            let files = LaunchLog.files(in: folder)
            for f in files.dropLast(keptFiles) { unlink(folder.appendingPathComponent(f).path) }
        }
        if !sent {   // keep the newest ~64 KB of waiting batches
            var total = 0
            for b in waiting.reversed() {
                let path = ownDir.appendingPathComponent(b).path
                total += ((try? fm.attributesOfItem(atPath: path)[.size] as? Int) ?? nil) ?? 0
                if total > 64_000 { unlink(path) }
            }
        }
        return sent
    }

    private static var batches = 0   // this process's, for unique batch names (moves run on the queue)

    /// How many moved batches the folder keeps (one per opening, a few hundred bytes each).
    static let keptFiles = 300

    /// Appends with one O_APPEND write (LaunchMark.m writes the same way).
    private static func append(_ data: Data, to url: URL) -> Bool {
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } == data.count
    }

    private static let batchStamp: DateFormatter = {   // sorts by name in time order
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss.SSS"
        return f
    }()

    private static func add(_ kind: String, _ text: String) {
        guard on else { return }
        let now = Date(), pid = getpid()
        queue.async {
            let line = "\(stamp.string(from: now)) \(kind) pid=\(pid) \(text)\n"
            _ = append(Data(line.utf8), to: ownURL)
        }
    }

    private static func sinceLaunch() -> String {
        var t = timespec()
        clock_gettime(CLOCK_MONOTONIC, &t)
        let now: Double = Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
        let ms: Double = (now - VKLaunchUptime()) * 1000
        return "+\(Int(ms))ms"
    }

    private static let stamp: DateFormatter = {   // used on the queue only
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()
}
