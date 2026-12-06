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

  private func rec(_ json: String, _ at: Date) -> LocalRecord { LocalRecord(json: json, updatedAt: at) }

  private func state(mirror: [String: LocalRecord], fields: [String: Data] = [:]) -> SyncState {
    SyncState(engineState: Data([1]), mirror: mirror, serverSystemFields: fields, hasUploadedAll: true)
  }

  func testFetchedNewerServerRecordReplacesMirrorAndStoresFields() {
    let server = RemoteRecord(id: "a", record: rec("S", t.addingTimeInterval(1)), systemFields: Data([9]))
    let r = applyFetched(state(mirror: ["a": rec("L", t)]), modifications: [server], deletions: [], pendingSaves: [], pendingDeletes: [])
    XCTAssertEqual(r.state, state(mirror: ["a": server.record], fields: ["a": Data([9])]))
    XCTAssertEqual(r.upserts, ["S"])
    XCTAssertEqual(r.deletes, [])
  }

  func testFetchedOlderServerRecordKeepsLocalMirrorButStoresFields() {
    let server = RemoteRecord(id: "a", record: rec("S", t), systemFields: Data([9]))
    let r = applyFetched(state(mirror: ["a": rec("L", t.addingTimeInterval(1))]), modifications: [server], deletions: [], pendingSaves: [], pendingDeletes: [])
    XCTAssertEqual(r.state, state(mirror: ["a": rec("L", t.addingTimeInterval(1))], fields: ["a": Data([9])]))
    XCTAssertEqual(r.upserts, ["S"])
  }

  func testFetchedUnknownRecordIsAddedToMirror() {
    let server = RemoteRecord(id: "b", record: rec("S", t), systemFields: Data([9]))
    let r = applyFetched(state(mirror: [:]), modifications: [server], deletions: [], pendingSaves: [], pendingDeletes: [])
    XCTAssertEqual(r.state.mirror, ["b": server.record])
  }

  func testFetchedDeletionRemovesMirrorAndFields() {
    let s = state(mirror: ["a": rec("L", t), "b": rec("B", t)], fields: ["a": Data([1]), "b": Data([2])])
    let r = applyFetched(s, modifications: [], deletions: ["a"], pendingSaves: [], pendingDeletes: [])
    XCTAssertEqual(r.state, state(mirror: ["b": rec("B", t)], fields: ["b": Data([2])]))
    XCTAssertEqual(r.upserts, [])
    XCTAssertEqual(r.deletes, ["a"])
  }

  func testServerChangedWithNewerLocalKeepsLocalAndResends() {
    let server = RemoteRecord(id: "a", record: rec("S", t), systemFields: Data([9]))
    let p = planFailedSave(state(mirror: ["a": rec("L", t.addingTimeInterval(1))]), id: "a", failure: .serverChanged(server))
    XCTAssertEqual(p, FailedSavePlan(
      state: state(mirror: ["a": rec("L", t.addingTimeInterval(1))], fields: ["a": Data([9])]),
      resend: true, saveZone: false, upsert: nil))
  }

  func testServerChangedWithNewerServerTakesServerAndTellsDart() {
    let server = RemoteRecord(id: "a", record: rec("S", t.addingTimeInterval(1)), systemFields: Data([9]))
    let p = planFailedSave(state(mirror: ["a": rec("L", t)]), id: "a", failure: .serverChanged(server))
    XCTAssertEqual(p, FailedSavePlan(
      state: state(mirror: ["a": server.record], fields: ["a": Data([9])]),
      resend: false, saveZone: false, upsert: "S"))
  }

  func testServerChangedForLocallyDeletedRecordOnlyStoresFields() {
    let server = RemoteRecord(id: "a", record: rec("S", t), systemFields: Data([9]))
    let p = planFailedSave(state(mirror: [:]), id: "a", failure: .serverChanged(server))
    XCTAssertEqual(p, FailedSavePlan(state: state(mirror: [:], fields: ["a": Data([9])]), resend: false, saveZone: false, upsert: nil))
  }

  func testServerChangedWithoutServerRecordChangesNothing() {
    let s = state(mirror: ["a": rec("L", t)], fields: ["a": Data([1])])
    XCTAssertEqual(planFailedSave(s, id: "a", failure: .serverChanged(nil)),
                   FailedSavePlan(state: s, resend: false, saveZone: false, upsert: nil))
  }

  func testUnknownItemDropsFieldsAndResendsAsNew() {
    let s = state(mirror: ["a": rec("L", t)], fields: ["a": Data([1]), "b": Data([2])])
    XCTAssertEqual(planFailedSave(s, id: "a", failure: .unknownItem),
                   FailedSavePlan(state: state(mirror: ["a": rec("L", t)], fields: ["b": Data([2])]),
                                  resend: true, saveZone: false, upsert: nil))
  }

  func testZoneNotFoundCreatesZoneDropsFieldsAndResends() {
    let s = state(mirror: ["a": rec("L", t)], fields: ["a": Data([1])])
    XCTAssertEqual(planFailedSave(s, id: "a", failure: .zoneNotFound),
                   FailedSavePlan(state: state(mirror: ["a": rec("L", t)]), resend: true, saveZone: true, upsert: nil))
  }

  func testFetchedRecordWithPendingDeleteIsNotDelivered() {
    let server = RemoteRecord(id: "a", record: rec("S", t), systemFields: Data([9]))
    let s = state(mirror: [:])
    let r = applyFetched(s, modifications: [server], deletions: [], pendingSaves: [], pendingDeletes: ["a"])
    XCTAssertEqual(r.state, s)
    XCTAssertEqual(r.upserts, [])
  }

  func testFetchedRecordWithOtherPendingDeleteIsDelivered() {
    let server = RemoteRecord(id: "a", record: rec("S", t), systemFields: Data([9]))
    let r = applyFetched(state(mirror: [:]), modifications: [server], deletions: [], pendingSaves: [], pendingDeletes: ["b"])
    XCTAssertEqual(r.state, state(mirror: ["a": server.record], fields: ["a": Data([9])]))
    XCTAssertEqual(r.upserts, ["S"])
  }

  func testFetchedDeletionOfRecordWithPendingSaveKeepsTheLocalEditButDropsFields() {
    let s = state(mirror: ["a": rec("L", t), "b": rec("B", t)], fields: ["a": Data([1]), "b": Data([2])])
    let r = applyFetched(s, modifications: [], deletions: ["a", "b"], pendingSaves: ["a"], pendingDeletes: [])
    XCTAssertEqual(r.state, state(mirror: ["a": rec("L", t)]))
    XCTAssertEqual(r.deletes, ["b"])
  }

  func testDeletionOfOurZoneDropsAllLocalDataButNotTheUploadFlag() {
    let s = state(mirror: ["b": rec("B", t), "a": rec("A", t)], fields: ["a": Data([1])])
    let r = applyZoneDeletion(s, deletedZones: ["Subscriptions"])
    XCTAssertEqual(r.state, state(mirror: [:]))
    XCTAssertEqual(r.deletes, ["a", "b"])
  }

  func testDeletionOfAnotherZoneKeepsEverything() {
    let s = state(mirror: ["a": rec("A", t)], fields: ["a": Data([1])])
    let r = applyZoneDeletion(s, deletedZones: ["Other"])
    XCTAssertEqual(r.state, s)
    XCTAssertEqual(r.deletes, [])
  }
}
