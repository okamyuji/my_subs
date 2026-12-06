import CloudKit
import Flutter
import XCTest

@testable import Runner

// Runs the real CKContainer and CKSyncEngine in the host app, on a simulator without iCloud.
// Events cannot be built in tests, so the engine is driven with EngineInput, the values the events carry.
@MainActor
final class CloudSyncEngineTests: XCTestCase {
  private var dir: URL!
  private var url: URL { dir.appendingPathComponent("state.json") }
  private var delivered: [([String], [String])] = []
  private var dartSaves = true
  private let a = LocalRecord(json: "A", updatedAt: Date(timeIntervalSince1970: 1))
  private let b = LocalRecord(json: "B", updatedAt: Date(timeIntervalSince1970: 2))
  private let zone = CKSyncEngine.PendingDatabaseChange.saveZone(CKRecordZone(zoneID: SyncRecord.zoneID))

  override func setUpWithError() throws {
    dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    delivered = []
    dartSaves = true
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: dir)
  }

  private func started(_ all: [String: LocalRecord], signedIn: Bool = false) async throws -> (
    CloudSyncEngine, CKSyncEngine
  ) {
    let engine = CloudSyncEngine(stateURL: url, isSignedIn: { _ in signedIn }) { [unowned self] upserts, deletes in
      delivered.append((upserts, deletes))
      return dartSaves
    }
    engine.start(all: all)
    await engine.accountCheck?.value
    return (engine, try XCTUnwrap(engine.engine))
  }

  private func saved() throws -> SyncState { try SyncStateFile.load(from: url) }

  private func pending(_ e: CKSyncEngine) -> Set<CKSyncEngine.PendingRecordZoneChange> {
    Set(e.state.pendingRecordZoneChanges)
  }

  // Bounded so that a change that never reaches Dart fails the test instead of hanging it.
  private func waitUntil(_ done: () -> Bool) async throws {
    for _ in 0..<2_000 where !done() { try await Task.sleep(nanoseconds: 1_000_000) }
    XCTAssertTrue(done(), "Dart never received remoteChanges")
  }

  private func record(_ id: String, _ local: LocalRecord) -> CKRecord {
    SyncRecord.make(id: id, local: local, systemFields: nil)
  }

  func testStartWithoutICloudKeepsLocalChangesInTheStateFileAndQueue() async throws {
    let (engine, ck) = try await started(["a": a])
    XCTAssertEqual(try saved().mirror, ["a": a])
    XCTAssertEqual(pending(ck), [])

    engine.save(id: "b", record: b)
    XCTAssertEqual(try saved().mirror, ["a": a, "b": b])
    XCTAssertTrue(pending(ck).contains(.saveRecord(SyncRecord.recordID("b"))))

    engine.delete(id: "a")
    XCTAssertEqual(try saved().mirror, ["b": b])
    XCTAssertTrue(pending(ck).contains(.deleteRecord(SyncRecord.recordID("a"))))
  }

  func testDeleteDropsTheStoredSystemFields() async throws {
    try SyncStateFile.save(
      SyncState(engineState: nil, mirror: [:], serverSystemFields: ["a": Data([1]), "b": Data([2])], hasUploadedAll: true),
      to: url)
    let (engine, _) = try await started(["a": a, "b": b])
    engine.delete(id: "a")
    XCTAssertEqual(try saved().serverSystemFields, ["b": Data([2])])
  }

  func testSignedInFirstLaunchQueuesTheZoneAndEveryRecord() async throws {
    let (_, ck) = try await started(["a": a], signedIn: true)
    XCTAssertEqual(ck.state.pendingDatabaseChanges, [zone])
    XCTAssertEqual(pending(ck), [.saveRecord(SyncRecord.recordID("a"))])
  }

  func testNoICloudAccountMeansNotSignedIn() async {
    let available = await CloudSyncEngine.accountAvailable(CKContainer(identifier: CloudSyncEngine.containerID))
    XCTAssertFalse(available)
  }

  func testManualSyncWithoutAnAccountLeavesLocalDataAlone() async throws {
    let (engine, ck) = try await started(["a": a])
    engine.save(id: "b", record: b)
    try? await ck.sendChanges()
    try? await ck.fetchChanges()
    XCTAssertEqual(try saved().mirror, ["a": a, "b": b])
    XCTAssertTrue(delivered.isEmpty)
  }

  func testSecondStartReplacesMirrorButKeepsTheEngine() async throws {
    let (engine, ck) = try await started(["a": a])
    engine.start(all: ["b": b])
    XCTAssertEqual(try saved().mirror, ["b": b])
    XCTAssertTrue(engine.engine === ck)
  }

  func testSignInQueuesTheZoneAndEveryRecord() async throws {
    let (engine, ck) = try await started(["a": a, "b": b])
    await engine.handle(.account(.signIn), ck)
    XCTAssertEqual(ck.state.pendingDatabaseChanges, [zone])
    XCTAssertEqual(
      pending(ck), [.saveRecord(SyncRecord.recordID("a")), .saveRecord(SyncRecord.recordID("b"))])
  }

  func testSignOutDropsServerCopiesButKeepsTheMirror() async throws {
    try SyncStateFile.save(
      SyncState(engineState: nil, mirror: [:], serverSystemFields: ["a": Data([1])], hasUploadedAll: true), to: url)
    let (engine, ck) = try await started(["a": a])
    await engine.handle(.account(.signOut), ck)
    XCTAssertEqual(
      try saved(), SyncState(engineState: nil, mirror: ["a": a], serverSystemFields: [:], hasUploadedAll: false))
    XCTAssertEqual(pending(ck), [])
  }

  func testUploadedAllIsSavedOnlyWithTheStateThatFollowsTheQueue() async throws {
    let (engine, ck) = try await started(["a": a])
    await engine.handle(.stateUpdate(Data([1])), ck)
    XCTAssertEqual(try saved().engineState, Data([1]))
    XCTAssertEqual(try saved().hasUploadedAll, false)

    await engine.handle(.account(.signIn), ck)
    XCTAssertEqual(try saved().hasUploadedAll, false)
    await engine.handle(.stateUpdate(Data([2])), ck)
    XCTAssertEqual(try saved().engineState, Data([2]))
    XCTAssertEqual(try saved().hasUploadedAll, true)
  }

  func testFetchedChangesReachDartBeforeTheStateIsSaved() async throws {
    var mirrorOnDisk: [String: LocalRecord]?
    let engine = CloudSyncEngine(stateURL: url, isSignedIn: { _ in false }) { [unowned self] upserts, deletes in
      mirrorOnDisk = try? saved().mirror
      delivered.append((upserts, deletes))
      return true
    }
    engine.start(all: ["a": a])

    await engine.handle(.fetched(records: [record("b", b)], deleted: [("a", SyncRecord.type)]), try XCTUnwrap(engine.engine))

    XCTAssertEqual(mirrorOnDisk, ["a": a])
    XCTAssertEqual(delivered.map(\.0), [["B"]])
    XCTAssertEqual(delivered.map(\.1), [["a"]])
    XCTAssertEqual(try saved().mirror, ["b": b])
    XCTAssertEqual(try saved().serverSystemFields.keys.sorted(), ["b"])
  }

  func testFetchedUpsertOnlyIsDelivered() async throws {
    let (engine, ck) = try await started([:])
    await engine.handle(.fetched(records: [record("b", b)], deleted: []), ck)
    XCTAssertEqual(delivered.map(\.0), [["B"]])
    XCTAssertEqual(try saved().mirror, ["b": b])
  }

  func testFetchedDeleteOnlyIsDelivered() async throws {
    let (engine, ck) = try await started(["a": a])
    await engine.handle(.fetched(records: [], deleted: [("a", SyncRecord.type)]), ck)
    XCTAssertEqual(delivered.map(\.1), [["a"]])
    XCTAssertEqual(try saved().mirror, [:])
  }

  func testFetchedRecordsAndDeletionsOfOtherTypesAreNotDelivered() async throws {
    let (engine, ck) = try await started(["a": a])
    await engine.handle(.fetched(records: [CKRecord(recordType: "Other")], deleted: [("a", "Other")]), ck)
    XCTAssertTrue(delivered.isEmpty)
    XCTAssertEqual(try saved().mirror, ["a": a])
  }

  func testFetchedRecordWithPendingDeleteIsNotDelivered() async throws {
    let (engine, ck) = try await started(["b": b])
    engine.delete(id: "b")
    await engine.handle(.fetched(records: [record("b", b)], deleted: []), ck)
    XCTAssertTrue(delivered.isEmpty)
    XCTAssertEqual(try saved().mirror, [:])
  }

  func testDeleteMadeWhileAFetchedCopyIsDeliveredRemovesItFromDartToo() async throws {
    var engineRef: CloudSyncEngine?
    let engine = CloudSyncEngine(stateURL: url, isSignedIn: { _ in false }) { [unowned self] upserts, deletes in
      delivered.append((upserts, deletes))
      // The user deletes b while the fetched copy of b is on its way to Dart.
      if upserts == ["B"] { engineRef?.delete(id: "b") }
      return true
    }
    engineRef = engine
    engine.start(all: [:])

    await engine.handle(.fetched(records: [record("b", b)], deleted: []), try XCTUnwrap(engine.engine))

    XCTAssertEqual(delivered.map(\.0), [["B"], []])
    XCTAssertEqual(delivered.map(\.1), [[], ["b"]])
    XCTAssertEqual(try saved().mirror, [:])
  }

  func testDeleteSentByTheEngineDuringTheDeliveryStillRemovesTheCopyFromDart() async throws {
    var engineRef: CloudSyncEngine?
    let engine = CloudSyncEngine(stateURL: url, isSignedIn: { _ in false }) { [unowned self] upserts, deletes in
      delivered.append((upserts, deletes))
      if upserts == ["B"], let ref = engineRef {
        ref.delete(id: "b")
        // The engine sends the delete before the delivery returns, so it is no longer pending.
        ref.engine?.state.remove(pendingRecordZoneChanges: [.deleteRecord(SyncRecord.recordID("b"))])
      }
      return true
    }
    engineRef = engine
    engine.start(all: [:])

    await engine.handle(.fetched(records: [record("b", b)], deleted: []), try XCTUnwrap(engine.engine))

    XCTAssertEqual(delivered.map(\.1), [[], ["b"]])
    XCTAssertEqual(try saved().mirror, [:])
    XCTAssertEqual(try saved().serverSystemFields, [:])
  }

  func testNoDeleteGoesToDartWhenTheDeliveryDuringWhichItWasMadeFailed() async throws {
    var engineRef: CloudSyncEngine?
    let engine = CloudSyncEngine(stateURL: url, isSignedIn: { _ in false }) { [unowned self] upserts, deletes in
      delivered.append((upserts, deletes))
      engineRef?.delete(id: "b")
      return false
    }
    engineRef = engine
    engine.start(all: [:])

    await engine.handle(.fetched(records: [record("b", b)], deleted: []), try XCTUnwrap(engine.engine))

    XCTAssertEqual(delivered.count, 1)
  }

  func testDeleteMadeWhileAConflictCopyIsDeliveredRemovesItFromDartToo() async throws {
    var engineRef: CloudSyncEngine?
    let engine = CloudSyncEngine(stateURL: url, isSignedIn: { _ in false }) { [unowned self] upserts, deletes in
      delivered.append((upserts, deletes))
      if upserts == ["S"] { engineRef?.delete(id: "a") }
      return true
    }
    engineRef = engine
    engine.start(all: ["a": a])
    let ck = try XCTUnwrap(engine.engine)
    let server = record("a", LocalRecord(json: "S", updatedAt: Date(timeIntervalSince1970: 9)))
    let error = CKError(.serverRecordChanged, userInfo: [CKRecordChangedErrorServerRecordKey: server])

    await engine.handle(.sent(saved: [], deletedIDs: [], failed: [(server, error)]), ck)

    XCTAssertEqual(delivered.map(\.0), [["S"], []])
    XCTAssertEqual(delivered.map(\.1), [[], ["a"]])
    XCTAssertEqual(try saved().mirror, [:])
  }

  func testFetchedDeletionOfRecordWithPendingSaveKeepsTheLocalEdit() async throws {
    try SyncStateFile.save(
      SyncState(engineState: nil, mirror: [:], serverSystemFields: ["a": Data([1])], hasUploadedAll: true), to: url)
    let (engine, ck) = try await started(["a": a])
    engine.save(id: "a", record: a)
    await engine.handle(.fetched(records: [], deleted: [("a", SyncRecord.type)]), ck)
    XCTAssertTrue(delivered.isEmpty)
    XCTAssertEqual(try saved().mirror, ["a": a])
    XCTAssertEqual(try saved().serverSystemFields, [:])
    XCTAssertTrue(pending(ck).contains(.saveRecord(SyncRecord.recordID("a"))))
  }

  func testDartFailureKeepsTheOldMirrorAndEngineStateForARefetch() async throws {
    let (engine, ck) = try await started(["a": a])
    await engine.handle(.stateUpdate(Data([1])), ck)
    dartSaves = false

    await engine.handle(.fetched(records: [record("b", b)], deleted: [("a", SyncRecord.type)]), ck)
    await engine.handle(.stateUpdate(Data([2])), ck)

    XCTAssertEqual(delivered.count, 1)
    XCTAssertEqual(try saved().mirror, ["a": a])
    XCTAssertEqual(try saved().engineState, Data([1]))
  }

  func testDeletionOfOurZoneDeletesEverythingLocallyWithoutResending() async throws {
    try SyncStateFile.save(
      SyncState(engineState: nil, mirror: [:], serverSystemFields: ["a": Data([1])], hasUploadedAll: true), to: url)
    let (engine, ck) = try await started(["a": a, "b": b])
    await engine.handle(.zonesDeleted([SyncRecord.zoneID.zoneName]), ck)
    XCTAssertEqual(delivered.map(\.1), [["a", "b"]])
    XCTAssertEqual(
      try saved(), SyncState(engineState: nil, mirror: [:], serverSystemFields: [:], hasUploadedAll: true))
    XCTAssertEqual(pending(ck), [])
  }

  func testDeletionOfAnotherZoneChangesNothing() async throws {
    let (engine, ck) = try await started(["a": a])
    await engine.handle(.zonesDeleted(["Other"]), ck)
    XCTAssertTrue(delivered.isEmpty)
    XCTAssertEqual(try saved().mirror, ["a": a])
  }

  func testSavedRecordStoresItsSystemFieldsAndDeletedRecordDropsThem() async throws {
    try SyncStateFile.save(
      SyncState(engineState: nil, mirror: [:], serverSystemFields: ["b": Data([1])], hasUploadedAll: true), to: url)
    let (engine, ck) = try await started(["a": a])
    let r = record("a", a)
    await engine.handle(.sent(saved: [r], deletedIDs: ["b"], failed: []), ck)
    XCTAssertEqual(try saved().serverSystemFields, ["a": SyncRecord.systemFields(of: r)])
  }

  func testZoneNotFoundQueuesTheZoneAndResends() async throws {
    let (engine, ck) = try await started(["a": a])
    let r = record("a", a)
    await engine.handle(.sent(saved: [], deletedIDs: [], failed: [(r, CKError(.zoneNotFound))]), ck)
    XCTAssertEqual(ck.state.pendingDatabaseChanges, [zone])
    XCTAssertEqual(pending(ck), [.saveRecord(r.recordID)])
  }

  func testUnknownItemResendsWithoutQueuingTheZone() async throws {
    let (engine, ck) = try await started(["a": a])
    let r = record("a", a)
    await engine.handle(.sent(saved: [], deletedIDs: [], failed: [(r, CKError(.unknownItem))]), ck)
    XCTAssertEqual(ck.state.pendingDatabaseChanges, [])
    XCTAssertEqual(pending(ck), [.saveRecord(r.recordID)])
  }

  func testNewerServerRecordInAConflictGoesToDart() async throws {
    let (engine, ck) = try await started(["a": a])
    let newer = LocalRecord(json: "S", updatedAt: Date(timeIntervalSince1970: 9))
    let server = record("a", newer)
    let error = CKError(.serverRecordChanged, userInfo: [CKRecordChangedErrorServerRecordKey: server])
    await engine.handle(.sent(saved: [], deletedIDs: [], failed: [(server, error)]), ck)
    XCTAssertEqual(delivered.map(\.0), [["S"]])
    XCTAssertEqual(try saved().mirror, ["a": newer])
    XCTAssertEqual(pending(ck), [])
  }

  func testOtherSendErrorsAreLeftToTheEngine() async throws {
    let (engine, ck) = try await started(["a": a])
    await engine.handle(.sent(saved: [], deletedIDs: [], failed: [(record("a", a), CKError(.networkFailure))]), ck)
    XCTAssertEqual(pending(ck), [])
    XCTAssertTrue(delivered.isEmpty)
  }

  func testBatchSendsMirrorContentAndDropsSavesWithoutLocalData() async throws {
    let (engine, ck) = try await started(["a": a])
    let changes: [CKSyncEngine.PendingRecordZoneChange] = [
      .saveRecord(SyncRecord.recordID("a")), .saveRecord(SyncRecord.recordID("gone")),
      .deleteRecord(SyncRecord.recordID("old")),
    ]
    ck.state.add(pendingRecordZoneChanges: changes)

    let batch = await engine.batch(changes, ck)

    XCTAssertEqual(batch?.recordsToSave.map(\.recordID.recordName), ["a"])
    XCTAssertEqual(batch?.recordsToSave.first?["json"] as? String, "A")
    XCTAssertEqual(batch?.recordIDsToDelete.map(\.recordName), ["old"])
    XCTAssertFalse(pending(ck).contains(.saveRecord(SyncRecord.recordID("gone"))))
  }

  func testChannelRoutesValidCallsAndRejectsBadOnes() async throws {
    let (engine, _) = try await started([:])
    func call(_ method: String, _ args: Any?) -> Any? {
      var out: Any? = "unset"
      CloudSyncChannel.handle(FlutterMethodCall(methodName: method, arguments: args), { out = $0 }, engine)
      return out
    }
    XCTAssertNil(call("start", ["all": [["id": "a", "json": "A", "updatedAt": 1_000]]]))
    XCTAssertNil(call("save", ["id": "b", "json": "B", "updatedAt": 2_000]))
    XCTAssertNil(call("delete", ["id": "a"]))
    XCTAssertEqual(try saved().mirror, ["b": b])

    for (method, args) in [("start", ["all": 1]), ("save", ["id": "b"]), ("delete", [String: Any]())] as [(String, Any)] {
      XCTAssertEqual((call(method, args) as? FlutterError)?.code, "bad_args", method)
    }
    XCTAssertTrue(call("nope", nil) as AnyObject === FlutterMethodNotImplemented as AnyObject)
  }

  func testOnlyANullReplyCountsAsSaved() {
    XCTAssertTrue(CloudSyncChannel.dartSaved(nil))
    XCTAssertFalse(CloudSyncChannel.dartSaved(FlutterError(code: "x", message: nil, details: nil)))
    XCTAssertFalse(CloudSyncChannel.dartSaved(FlutterMethodNotImplemented))
  }

  func testRegisteredChannelWaitsForDartsReplyBeforeSavingTheState() async throws {
    let messenger = FakeMessenger()
    let engine = CloudSyncChannel.register(messenger: messenger, stateURL: url)
    let codec = FlutterStandardMethodCodec.sharedInstance()
    messenger.handler?(codec.encode(FlutterMethodCall(methodName: "start", arguments: ["all": [Any]()]))) { _ in }
    let ck = try XCTUnwrap(engine.engine)

    let fetch = Task { await engine.handle(.fetched(records: [record("b", b)], deleted: [("a", SyncRecord.type)]), ck) }
    try await waitUntil { messenger.reply != nil }

    let sent = codec.decodeMethodCall(try XCTUnwrap(messenger.sent))
    XCTAssertEqual(sent.method, "remoteChanges")
    XCTAssertEqual(sent.arguments as? NSDictionary, ["upserts": ["B"], "deletes": ["a"]])
    XCTAssertEqual(try saved().mirror, [:])

    messenger.reply?(codec.encodeSuccessEnvelope(nil))
    await fetch.value
    XCTAssertEqual(try saved().mirror, ["b": b])
  }

  func testRegisteredChannelTreatsADartErrorAsNotSaved() async throws {
    let messenger = FakeMessenger()
    let engine = CloudSyncChannel.register(messenger: messenger, stateURL: url)
    let codec = FlutterStandardMethodCodec.sharedInstance()
    messenger.handler?(codec.encode(FlutterMethodCall(methodName: "start", arguments: ["all": [Any]()]))) { _ in }
    let ck = try XCTUnwrap(engine.engine)

    let fetch = Task { await engine.handle(.fetched(records: [record("b", b)], deleted: []), ck) }
    try await waitUntil { messenger.reply != nil }
    messenger.reply?(codec.encodeErrorEnvelope(FlutterError(code: "e", message: nil, details: nil)))
    await fetch.value

    XCTAssertEqual(try saved().mirror, [:])
  }
}

private final class FakeMessenger: NSObject, FlutterBinaryMessenger {
  var handler: FlutterBinaryMessageHandler?
  var sent: Data?
  var reply: FlutterBinaryReply?

  func send(onChannel channel: String, message: Data?) {}

  func send(onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply? = nil) {
    sent = message
    reply = callback
  }

  func setMessageHandlerOnChannel(_ channel: String, binaryMessageHandler handler: FlutterBinaryMessageHandler? = nil)
    -> FlutterBinaryMessengerConnection
  {
    self.handler = handler
    return 1
  }

  func cleanUpConnection(_ connection: FlutterBinaryMessengerConnection) {}
}
