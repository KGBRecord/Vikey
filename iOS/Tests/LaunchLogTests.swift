import XCTest

/// The launch log (D71, Shared/LaunchLog.swift + Keyboard/LaunchMark.m + Keyboard/LaunchRecorder.swift): a keyboard
/// process that iOS stops inside its own launch code must show up as one that stopped at its S line.
final class LaunchLogTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("launchlog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    func testSummaryTellsHowEachProcessEnded() {
        let log = """
        2026-12-02 19:40:00 S pid=10 boot=900s
        2026-12-02 19:40:00 C pid=10 +150ms v=1.0.6(70) ios=27.2.1
        2026-12-02 19:40:01 O pid=10 +400ms n=1 fa=1 mem=30MB
        2026-12-02 19:40:09 X pid=10 n=1 mem=33MB peak=36MB
        2026-12-02 19:41:00 S pid=11 boot=960s
        2026-12-02 19:42:00 S pid=12 boot=1020s
        2026-12-02 19:42:00 C pid=12 +170ms v=1.0.6(70) ios=27.2.1
        2026-12-02 19:43:00 S pid=13 boot=1080s
        2026-12-02 19:43:00 C pid=13 +160ms v=1.0.6(70) ios=27.2.1
        2026-12-02 19:43:01 O pid=13 +390ms n=1 fa=1 mem=30MB
        2026-12-02 19:44:00 S pid=14 boot=1140s
        2026-12-02 19:44:00 C pid=14 +150ms v=1.0.6(70) ios=27.2.1
        2026-12-02 19:44:01 O pid=14 +380ms n=1 fa=1 mem=29MB
        """
        let s = LaunchLog.summary(log)
        XCTAssertEqual(s.openings, 3)
        XCTAssertEqual(s.diedAtLaunch, ["2026-12-02 19:41:00"])
        XCTAssertEqual(s.diedLoading, ["2026-12-02 19:42:00"])
        XCTAssertEqual(s.diedShown, ["2026-12-02 19:43:00"])   // pid 14 is the last one: it may still be running
        XCTAssertEqual(s.failures, 3)
        XCTAssertEqual(LaunchLog.summary(""), LaunchLog.Summary())
    }

    /// Two keyboard processes can overlap: each line counts for its own pid, not for the last start.
    func testInterleavedProcessesKeepTheirOwnLines() {
        let log = """
        2026-12-02 19:40:00 S pid=10 boot=900s
        2026-12-02 19:40:00 S pid=11 boot=900s
        2026-12-02 19:40:00 C pid=10 +150ms v=1.0.6(70) ios=27.2.1
        2026-12-02 19:40:01 O pid=10 +400ms n=1 fa=1 mem=30MB
        2026-12-02 19:40:02 X pid=10 n=1 mem=33MB peak=36MB
        2026-12-02 19:40:03 C pid=11 +150ms v=1.0.6(70) ios=27.2.1
        2026-12-02 19:40:03 O pid=11 +400ms n=1 fa=1 mem=30MB
        2026-12-02 19:41:00 S pid=12 boot=960s
        """
        let s = LaunchLog.summary(log)
        XCTAssertEqual(s.openings, 2)
        XCTAssertEqual(s.diedAtLaunch, [])
        XCTAssertEqual(s.diedShown, ["2026-12-02 19:40:00"])   // pid 11: shown, never closed, and not the last process
        XCTAssertEqual(s.failures, 1)
    }

    /// LaunchMark.m's line, in the format the summary reads, in the file the recorder moves.
    func testLaunchLineIsReadable() throws {
        let file = dir.appendingPathComponent("own.txt")
        VKWriteLaunchLine(file.path)
        let line = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(line.range(of: #"^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d S pid=\#(getpid()) boot=\d+s\n$"#, options: .regularExpression) != nil, line)
        XCTAssertEqual(LaunchLog.summary(line + "next 00:00:00 S pid=0\n").diedAtLaunch.count, 1)
        XCTAssertGreaterThan(VKLaunchUptime(), 0)   // the constructor ran when this process loaded the keyboard's code
        XCTAssertEqual(LaunchLog.fileName, VK_LAUNCH_FILE)
        XCTAssertEqual(LaunchRecorder.ownURL.path, ProcessInfo.processInfo.environment["HOME"]! + "/Library/Caches/" + VK_LAUNCH_FILE)
    }

    func testMoveSendsEachBatchInOrderAndLeavesNothingBehind() throws {
        let own = dir.appendingPathComponent("own.txt"), folder = dir.appendingPathComponent("group/launch-log")
        try "a S pid=1\n".write(to: own, atomically: true, encoding: .utf8)
        XCTAssertTrue(LaunchRecorder.move(from: own, to: folder))
        try "b C pid=1\n".write(to: own, atomically: true, encoding: .utf8)
        XCTAssertTrue(LaunchRecorder.move(from: own, to: folder))
        XCTAssertEqual(LaunchLog.read(folder), "a S pid=1\nb C pid=1\n")
        XCTAssertEqual(LaunchLog.files(in: folder).count, 2)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["group"])   // own taken, no batch left
        XCTAssertFalse(LaunchRecorder.move(from: own, to: folder))   // nothing new
    }

    /// A move cut off after taking the lines, or after sending a batch but before deleting it: the next move sends that
    /// batch, once.
    func testAnInterruptedMoveIsSentOnceLater() throws {
        let own = dir.appendingPathComponent("own.txt"), folder = dir.appendingPathComponent("group/launch-log")
        let left = dir.appendingPathComponent("own.txt.19700101-000000.000-10-00001.moving")
        try "a S pid=10\n".write(to: left, atomically: true, encoding: .utf8)   // taken, never sent
        try "b S pid=11\n".write(to: own, atomically: true, encoding: .utf8)
        XCTAssertTrue(LaunchRecorder.move(from: own, to: folder))
        XCTAssertEqual(LaunchLog.read(folder), "a S pid=10\nb S pid=11\n")

        try "a S pid=10\n".write(to: left, atomically: true, encoding: .utf8)   // sent, but the batch is still there
        XCTAssertTrue(LaunchRecorder.move(from: own, to: folder))
        XCTAssertEqual(LaunchLog.read(folder), "a S pid=10\nb S pid=11\n")    // the same file again, not a copy
    }

    /// Without Full Access the app group can't be written: the batches wait, the newest ~64 KB of them, and go with
    /// the first opening that can write there.
    func testWithoutTheAppGroupTheLinesWait() throws {
        let own = dir.appendingPathComponent("own.txt"), folder = dir.appendingPathComponent("group/launch-log")
        let blocked = dir.appendingPathComponent("blocked")
        try Data().write(to: blocked)   // a file where the folder's parent should be: nothing can be written there
        let readOnly = blocked.appendingPathComponent("launch-log")
        try "a S pid=1\n".write(to: own, atomically: true, encoding: .utf8)
        XCTAssertFalse(LaunchRecorder.move(from: own, to: readOnly))
        XCTAssertFalse(LaunchRecorder.move(from: own, to: nil))
        let line = "2026-12-02 19:40:00 S pid=10 boot=900s\n"
        for _ in 0..<5 {   // ~20 KB a batch
            try String(repeating: line, count: 500).write(to: own, atomically: true, encoding: .utf8)
            XCTAssertFalse(LaunchRecorder.move(from: own, to: readOnly))
        }
        let waiting = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".moving") }
        XCTAssertEqual(waiting.count, 3)   // 6 batches, the newest ~64 KB kept
        XCTAssertTrue(LaunchRecorder.move(from: own, to: folder))
        XCTAssertEqual(LaunchLog.files(in: folder).count, 3)
        XCTAssertFalse(LaunchLog.read(folder).contains("a S pid=1"))   // the oldest went first
    }

    /// Build 70 wrote one file next to the folder: the app still reads it, first, and clears it with the rest.
    func testBuild70sFileIsReadFirst() throws {
        let own = dir.appendingPathComponent("own.txt"), folder = dir.appendingPathComponent("group/launch-log")
        try "b S pid=2\n".write(to: own, atomically: true, encoding: .utf8)
        XCTAssertTrue(LaunchRecorder.move(from: own, to: folder))
        try "a S pid=1\n".write(to: dir.appendingPathComponent("group/" + LaunchLog.fileName), atomically: true, encoding: .utf8)
        XCTAssertEqual(LaunchLog.read(folder), "a S pid=1\nb S pid=2\n")
    }

    func testTheFolderKeepsTheNewestBatches() throws {
        let own = dir.appendingPathComponent("own.txt"), folder = dir.appendingPathComponent("group/launch-log")
        for i in 0..<(LaunchRecorder.keptFiles + 5) {
            try "\(i) O pid=1\n".write(to: own, atomically: true, encoding: .utf8)
            XCTAssertTrue(LaunchRecorder.move(from: own, to: folder))
        }
        let lines = LaunchLog.read(folder).split(separator: "\n")
        XCTAssertEqual(lines.count, LaunchRecorder.keptFiles)
        XCTAssertEqual(lines.first, "5 O pid=1")
    }
}
