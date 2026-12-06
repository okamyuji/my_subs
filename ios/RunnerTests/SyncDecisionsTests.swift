import XCTest

@testable import Runner

final class SyncDecisionsTests: XCTestCase {
  private let t = Date(timeIntervalSince1970: 1_000)

  func testLocalNewerWins() {
    XCTAssertEqual(resolveConflict(local: t.addingTimeInterval(1), server: t), .local)
  }

  func testServerNewerWins() {
    XCTAssertEqual(resolveConflict(local: t, server: t.addingTimeInterval(1)), .server)
  }

  func testTieGoesToServer() {
    XCTAssertEqual(resolveConflict(local: t, server: t), .server)
  }

  func testEnqueueAllOnFirstSignedInLaunch() {
    XCTAssertTrue(shouldEnqueueAll(isSignedIn: true, hasUploadedAll: false, event: nil))
  }

  func testNoEnqueueWhenSignedOut() {
    XCTAssertFalse(shouldEnqueueAll(isSignedIn: false, hasUploadedAll: false, event: nil))
  }

  func testNoEnqueueAfterUploaded() {
    XCTAssertFalse(shouldEnqueueAll(isSignedIn: true, hasUploadedAll: true, event: nil))
  }

  func testEnqueueAllOnSignInAfterSignedOutLaunch() {
    XCTAssertTrue(shouldEnqueueAll(isSignedIn: true, hasUploadedAll: true, event: .signIn))
  }

  func testEnqueueAllOnSwitchAccounts() {
    XCTAssertTrue(shouldEnqueueAll(isSignedIn: true, hasUploadedAll: true, event: .switchAccounts))
  }

  func testNoEnqueueOnSignOut() {
    XCTAssertFalse(shouldEnqueueAll(isSignedIn: false, hasUploadedAll: false, event: .signOut))
  }

  private func fullState() -> SyncState {
    SyncState(
      engineState: Data([1, 2]),
      mirror: ["a": LocalRecord(json: "{}", updatedAt: t)],
      serverSystemFields: ["a": Data([3])],
      hasUploadedAll: true)
  }

  func testSignOutKeepsMirror() {
    let s = fullState()
    let out = stateAfter(.signOut, s)
    XCTAssertEqual(out.mirror, s.mirror)
    XCTAssertNil(out.engineState)
    XCTAssertTrue(out.serverSystemFields.isEmpty)
    XCTAssertFalse(out.hasUploadedAll)
  }

  func testSwitchAccountsResetsLikeSignOut() {
    let s = fullState()
    let out = stateAfter(.switchAccounts, s)
    XCTAssertEqual(out.mirror, s.mirror)
    XCTAssertNil(out.engineState)
    XCTAssertTrue(out.serverSystemFields.isEmpty)
    XCTAssertFalse(out.hasUploadedAll)
  }

  func testSignInLeavesStateUnchanged() {
    let s = fullState()
    XCTAssertEqual(stateAfter(.signIn, s), s)
  }
}
