import Foundation

/// The keyboard's side of the launch log (Shared/LaunchLog.swift): the C, O and X lines, then, once the keyboard is
/// up, the move into the app group. All file work runs on one utility queue, after the moment it records.
enum LaunchRecorder {
    private static let queue = DispatchQueue(label: "vikey.launchlog", qos: .utility)
    private static var openings = 0
    /// Off under XCTest: the keyboard tests open hundreds of keyboards, and the simulator lets them write the app group.
    private static let on = NSClassFromString("XCTestCase") == nil
    /// The keyboard's own copy, where LaunchMark.m writes its first line (from $HOME, as it does).
    static let ownURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory())
        .appendingPathComponent("Library/Caches/" + LaunchLog.fileName)
    static let sharedURL: URL? = LaunchLog.sharedURL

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
        if on { queue.async { _ = move(from: ownURL, to: sharedURL) } }
    }

    /// The keyboard is going away (viewWillDisappear).
    static func closed() {
        let m = Footprint.read()
        add("X", "n=\(openings) mem=\(Int(m?.now ?? 0))MB peak=\(Int(m?.peak ?? 0))MB")
    }

    /// Moves the keyboard's lines to the end of the shared log. Without Full Access the app group is read-only: the
    /// lines stay (the newest 32 KB of them) until an opening with Full Access. False when nothing moved.
    /// No lock: a keyboard suspended while holding a file lock in the app group is killed (0xdead10cc), which is the
    /// kind of stop this log is for. Instead every write is one O_APPEND write (another process's lines can't land
    /// inside it), the lines are taken by renaming the file (a process starting meanwhile writes a new one, kept for
    /// next time), and the trim replaces the file atomically.
    @discardableResult static func move(from own: URL, to shared: URL?) -> Bool {
        guard FileManager.default.fileExists(atPath: own.path) else { return false }
        let fd = shared.map { open($0.path, O_WRONLY | O_APPEND | O_CREAT, 0o600) } ?? -1
        guard let shared, fd >= 0 else {
            if let data = try? Data(contentsOf: own), data.count > 64_000 {
                try? keepTail(of: data, bytes: 32_000).write(to: own, options: .atomic)
            }
            return false
        }
        defer { close(fd) }
        let taken = own.deletingLastPathComponent().appendingPathComponent("\(LaunchLog.fileName).\(getpid()).moving")
        guard rename(own.path, taken.path) == 0 else { return false }
        defer { unlink(taken.path) }
        guard let data = try? Data(contentsOf: taken), !data.isEmpty else { return false }
        guard write(data, to: fd) else {
            _ = append(data, to: own)   // put them back for the next opening
            return false
        }
        if let size = (try? FileManager.default.attributesOfItem(atPath: shared.path)[.size] as? Int) ?? nil, size > 200_000,
           let all = try? Data(contentsOf: shared) {
            try? keepTail(of: all, bytes: 100_000).write(to: shared, options: .atomic)
        }
        return true
    }

    /// Appends with one O_APPEND write.
    private static func append(_ data: Data, to url: URL) -> Bool {
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return write(data, to: fd)
    }

    private static func write(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) } == data.count
    }

    /// The last `bytes` of a log, from the start of a line.
    private static func keepTail(of data: Data, bytes: Int) -> Data {
        let tail = data.suffix(bytes)
        guard let nl = tail.firstIndex(of: UInt8(ascii: "\n")) else { return tail }
        return tail[tail.index(after: nl)...]
    }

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
