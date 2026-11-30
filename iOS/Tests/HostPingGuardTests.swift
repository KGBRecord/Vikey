import XCTest

/// iOS's crash before our code runs (HostPingGuard.m): an exception in `_willPerformHostCallback:` before it runs
/// the callback must turn into the callback, once; anything else must behave exactly as without the guard.
final class HostPingGuardTests: XCTestCase {
    private static let installed: Bool = VKGuardHostCallback(VKFakeHostContext.self)

    override func setUp() {
        super.setUp()
        XCTAssertTrue(Self.installed)
    }

    func testThrowBeforeTheCallbackRunsTheCallbackOnce() {
        let context = VKFakeHostContext(); context.mode = 1
        var runs = 0
        let before = VKHostPingGuardCatches()
        XCTAssertNil(VKCatchException { context._willPerformHostCallback { runs += 1 } })
        XCTAssertEqual(runs, 1)
        XCTAssertEqual(VKHostPingGuardCatches(), before + 1)
    }

    func testThrowAfterTheCallbackIsNotHidden() {
        let context = VKFakeHostContext(); context.mode = 2
        var runs = 0
        XCTAssertEqual(VKCatchException { context._willPerformHostCallback { runs += 1 } }, "after the callback")
        XCTAssertEqual(runs, 1)
    }

    func testPlainCallbackAndLateReplyAreUntouched() {
        let now = VKFakeHostContext()
        var runs = 0
        now._willPerformHostCallback { runs += 1 }
        XCTAssertEqual(runs, 1)

        let later = VKFakeHostContext(); later.mode = 3
        later._willPerformHostCallback { runs += 1 }
        XCTAssertEqual(runs, 1)
        later.reply()
        XCTAssertEqual(runs, 2)
    }

    /// iOS's callback lives on its caller's stack and the ping's reply comes later: the guard must keep a copy (its
    /// first version only retained it, and the keyboard crashed in the simulator on every opening).
    func testLateReplyRunsAStackCallback() {
        let context = VKFakeHostContext(); context.mode = 3
        let runs = UnsafeMutablePointer<Int>.allocate(capacity: 1); runs.initialize(to: 0)
        defer { runs.deallocate() }
        VKOpenWithStackBlock(context, runs)
        VKScribbleStack()
        context.reply()
        XCTAssertEqual(runs.pointee, 1)
    }

    /// The real class in this iOS still has the method, in the shape the guard wraps (else the keyboard runs without it).
    func testIOSStillHasTheMethod() throws {
        let cls = try XCTUnwrap(NSClassFromString("EXExtensionContextImplementation"))
        XCTAssertTrue(VKHostCallbackFits(cls))
    }

    /// A method of that name taking something other than a block is left alone.
    func testOtherShapesAreNotWrapped() {
        XCTAssertFalse(VKHostCallbackFits(VKFakeOtherShape.self))
        XCTAssertFalse(VKGuardHostCallback(VKFakeOtherShape.self))
        XCTAssertFalse(VKHostCallbackFits(nil))
    }
}
