import CloudKit
import Flutter
import XCTest

@testable import Runner

// Runs the real CKContainer and CKSyncEngine in the host app, on a simulator without iCloud.
// Events cannot be built in tests, so the handlers are driven with the values the events carry.
@MainActor
final class CloudSyncEngineTests: XCTestCase {
  private var dir: URL!
  private var url: URL { dir.appendingPathComponent("state.json") }
  private var delivered: [([String], [String])] = []
  private let a = LocalRecord(json: "A", updatedAt: Date(timeIntervalSince1970: 1))
  private let b = LocalRecord(json: "B", updatedAt: Date(timeIntervalSince1970: 2))
  private let zone = CKSyncEngine.PendingDatabaseChange.saveZone(CKRecordZone(zoneID: SyncRecord.zoneID))

  override func setUpWithError() throws {
    dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    delivered = []
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: dir)
  }

  private func started(_ all: [String: LocalRecord]) -> (CloudSyncEngine, CKSyncEngine) {
    let engine = CloudSyncEngine(stateURL: url) { [unowned self] upserts, deletes in
      delivered.append((upserts, deletes))
    }
    engine.start(all: all)
    return (engine, engine.engine!)
  }

  private func saved() throws -> SyncState { try SyncStateFile.load(from: url) }

  private func pending(_ e: CKSyncEngine) -> Set<CKSyncEngine.PendingRecordZoneChange> {
    Set(e.state.pendingRecordZoneChanges)
  }

  func testStartWithoutICloudKeepsLocalChangesInTheStateFileAndQueue() throws {
    let (engine, ck) = started(["a": a])
    XCTAssertEqual(try saved().mirror, ["a": a])

    engine.save(id: "b", record: b)
    XCTAssertEqual(try saved().mirror, ["a": a, "b": b])
    XCTAssertTrue(pending(ck).contains(.saveRecord(SyncRecord.recordID("b"))))

    engine.delete(id: "a")
    XCTAssertEqual(try saved().mirror, ["b": b])
    XCTAssertTrue(pending(ck).contains(.deleteRecord(SyncRecord.recordID("a"))))
  }

  func testSecondStartReplacesMirrorButKeepsTheEngine() throws {
    let (engine, ck) = started(["a": a])
    engine.start(all: ["b": b])
    XCTAssertEqual(try saved().mirror, ["b": b])
    XCTAssertTrue(engine.engine === ck)
  }

  func testSignInQueuesTheZoneAndEveryRecord() {
    let (engine, ck) = started(["a": a, "b": b])
    engine.handleAccountChange(.signIn, ck)
    XCTAssertEqual(ck.state.pendingDatabaseChanges, [zone])
    XCTAssertEqual(
      pending(ck), [.saveRecord(SyncRecord.recordID("a")), .saveRecord(SyncRecord.recordID("b"))])
  }

  func testSignOutDropsServerCopiesButKeepsTheMirror() throws {
    try SyncStateFile.save(
      SyncState(engineState: nil, mirror: [:], serverSystemFields: ["a": Data([1])], hasUploadedAll: true), to: url)
    let (engine, ck) = started(["a": a])
    engine.handleAccountChange(.signOut, ck)
    XCTAssertEqual(
      try saved(), SyncState(engineState: nil, mirror: ["a": a], serverSystemFields: [:], hasUploadedAll: false))
    XCTAssertEqual(pending(ck), [])
  }

  func testFetchedChangesReachDartBeforeTheStateIsSaved() async throws {
    let remote = SyncRecord.make(id: "b", local: b, systemFields: nil)
    var mirrorOnDisk: [String: LocalRecord]?
    let engine = CloudSyncEngine(stateURL: url) { [unowned self] upserts, deletes in
      mirrorOnDisk = try? saved().mirror
      delivered.append((upserts, deletes))
    }
    engine.start(all: ["a": a])

    await engine.handleFetched(records: [remote], deletedIDs: ["a"], engine.engine!)

    XCTAssertEqual(mirrorOnDisk, ["a": a])
    XCTAssertEqual(delivered.map(\.0), [["B"]])
    XCTAssertEqual(delivered.map(\.1), [["a"]])
    XCTAssertEqual(try saved().mirror, ["b": b])
    XCTAssertEqual(try saved().serverSystemFields.keys.sorted(), ["b"])
  }

  func testFetchedRecordsOfOtherTypesAreNotDelivered() async {
    let (engine, _) = started([:])
    await engine.handleFetched(records: [CKRecord(recordType: "Other")], deletedIDs: [], engine.engine!)
    XCTAssertTrue(delivered.isEmpty)
  }

  func testSavedRecordStoresItsSystemFields() async throws {
    let (engine, ck) = started(["a": a])
    let record = SyncRecord.make(id: "a", local: a, systemFields: nil)
    await engine.handleSent(saved: [record], failed: [], ck)
    XCTAssertEqual(try saved().serverSystemFields, ["a": SyncRecord.systemFields(of: record)])
  }

  func testZoneNotFoundQueuesTheZoneAndResends() async throws {
    let (engine, ck) = started(["a": a])
    let record = SyncRecord.make(id: "a", local: a, systemFields: nil)
    await engine.handleSent(saved: [], failed: [(record, CKError(.zoneNotFound))], ck)
    XCTAssertEqual(ck.state.pendingDatabaseChanges, [zone])
    XCTAssertEqual(pending(ck), [.saveRecord(record.recordID)])
  }

  func testUnknownItemResendsWithoutQueuingTheZone() async throws {
    let (engine, ck) = started(["a": a])
    let record = SyncRecord.make(id: "a", local: a, systemFields: nil)
    await engine.handleSent(saved: [], failed: [(record, CKError(.unknownItem))], ck)
    XCTAssertEqual(ck.state.pendingDatabaseChanges, [])
    XCTAssertEqual(pending(ck), [.saveRecord(record.recordID)])
  }

  func testNewerServerRecordInAConflictGoesToDart() async throws {
    let (engine, ck) = started(["a": a])
    let newer = LocalRecord(json: "S", updatedAt: Date(timeIntervalSince1970: 9))
    let server = SyncRecord.make(id: "a", local: newer, systemFields: nil)
    let error = CKError(.serverRecordChanged, userInfo: [CKRecordChangedErrorServerRecordKey: server])
    await engine.handleSent(saved: [], failed: [(server, error)], ck)
    XCTAssertEqual(delivered.map(\.0), [["S"]])
    XCTAssertEqual(try saved().mirror, ["a": newer])
    XCTAssertEqual(pending(ck), [])
  }

  func testOtherSendErrorsAreLeftToTheEngine() async throws {
    let (engine, ck) = started(["a": a])
    let record = SyncRecord.make(id: "a", local: a, systemFields: nil)
    await engine.handleSent(saved: [], failed: [(record, CKError(.networkFailure))], ck)
    XCTAssertEqual(pending(ck), [])
    XCTAssertTrue(delivered.isEmpty)
  }

  func testChannelRoutesValidCallsAndRejectsBadOnes() throws {
    let (engine, _) = started([:])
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

  func testUploadedAllIsSavedOnlyWithTheStateThatFollowsTheQueue() throws {
    let (engine, ck) = started(["a": a])
    engine.handleStateUpdate(Data([1]))
    XCTAssertEqual(try saved().hasUploadedAll, false)

    engine.handleAccountChange(.signIn, ck)
    XCTAssertEqual(try saved().hasUploadedAll, false)
    engine.handleStateUpdate(Data([2]))
    XCTAssertEqual(try saved().engineState, Data([2]))
    XCTAssertEqual(try saved().hasUploadedAll, true)
  }

  func testBatchSendsMirrorContentAndDropsSavesWithoutLocalData() async throws {
    let (engine, ck) = started(["a": a])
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

  func testRegisteredChannelSendsRemoteChangesToDartAndWaitsForTheReply() async throws {
    let messenger = FakeMessenger()
    let engine = CloudSyncChannel.register(messenger: messenger, stateURL: url)
    let codec = FlutterStandardMethodCodec.sharedInstance()
    let start = codec.encode(FlutterMethodCall(methodName: "start", arguments: ["all": [Any]()]))
    messenger.handler?(start) { _ in }
    XCTAssertEqual(try saved().mirror, [:])

    await engine.handleFetched(records: [SyncRecord.make(id: "b", local: b, systemFields: nil)], deletedIDs: ["a"], engine.engine!)

    let sent = codec.decodeMethodCall(try XCTUnwrap(messenger.sent))
    XCTAssertEqual(sent.method, "remoteChanges")
    XCTAssertEqual(sent.arguments as? NSDictionary, ["upserts": ["B"], "deletes": ["a"]])
    XCTAssertEqual(try saved().mirror, ["b": b])
  }

  func testSignedInLaunchQueuesEverythingOnlyWhenSignedIn() {
    let (engine, ck) = started(["a": a])
    engine.enqueueAllIfNeeded(signedIn: false)
    XCTAssertEqual(pending(ck), [])
    engine.enqueueAllIfNeeded(signedIn: true)
    XCTAssertEqual(ck.state.pendingDatabaseChanges, [zone])
    XCTAssertEqual(pending(ck), [.saveRecord(SyncRecord.recordID("a"))])
  }

  func testFetchedRecordWithPendingDeleteIsNotDelivered() async throws {
    let (engine, ck) = started(["b": b])
    engine.delete(id: "b")
    await engine.handleFetched(records: [SyncRecord.make(id: "b", local: b, systemFields: nil)], deletedIDs: [], ck)
    XCTAssertTrue(delivered.isEmpty)
    XCTAssertEqual(try saved().mirror, [:])
  }
}


private final class FakeMessenger: NSObject, FlutterBinaryMessenger {
  var handler: FlutterBinaryMessageHandler?
  var sent: Data?

  func send(onChannel channel: String, message: Data?) {}

  func send(onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply? = nil) {
    sent = message
    callback?(FlutterStandardMethodCodec.sharedInstance().encodeSuccessEnvelope(nil))
  }

  func setMessageHandlerOnChannel(_ channel: String, binaryMessageHandler handler: FlutterBinaryMessageHandler? = nil)
    -> FlutterBinaryMessengerConnection
  {
    self.handler = handler
    return 1
  }

  func cleanUpConnection(_ connection: FlutterBinaryMessengerConnection) {}
}
