import CloudKit
import os

@MainActor
final class CloudSyncEngine: CKSyncEngineDelegate {
  static let containerID = "iCloud.work.okamyuji.mySubs"
  private static let log = Logger(subsystem: "work.okamyuji.mySubs", category: "CloudSync")

  private let stateURL: URL
  private let deliver: ([String], [String]) async -> Void
  private var state = SyncState(engineState: nil, mirror: [:], serverSystemFields: [:], hasUploadedAll: false)
  private(set) var engine: CKSyncEngine?
  // hasUploadedAll may only reach disk together with an engine state that holds the queued saves.
  private var enqueuedAll = false

  init(stateURL: URL, deliver: @escaping ([String], [String]) async -> Void) {
    self.stateURL = stateURL
    self.deliver = deliver
  }

  func start(all: [String: LocalRecord]) {
    state = stateOnStart(file: stateURL, all: all)
    persist()
    guard engine == nil else { return }
    let container = CKContainer(identifier: Self.containerID)
    let serialization = state.engineState.flatMap {
      try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0)
    }
    let engine = CKSyncEngine(
      CKSyncEngine.Configuration(
        database: container.privateCloudDatabase, stateSerialization: serialization, delegate: self))
    self.engine = engine
    Task { enqueueAllIfNeeded(signedIn: (try? await container.accountStatus()) == .available) }
  }

  func enqueueAllIfNeeded(signedIn: Bool) {
    if let engine, shouldEnqueueAll(isSignedIn: signedIn, hasUploadedAll: state.hasUploadedAll, event: nil) {
      enqueueAll(engine)
    }
  }

  func save(id: String, record: LocalRecord) {
    state.mirror[id] = record
    persist()
    engine?.state.add(pendingRecordZoneChanges: [.saveRecord(SyncRecord.recordID(id))])
  }

  func delete(id: String) {
    state.mirror[id] = nil
    state.serverSystemFields[id] = nil
    persist()
    engine?.state.add(pendingRecordZoneChanges: [.deleteRecord(SyncRecord.recordID(id))])
  }

  func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
    switch event {
    case .stateUpdate(let e):
      handleStateUpdate(try? JSONEncoder().encode(e.stateSerialization))
    case .accountChange(let e):
      if let event = SyncRecord.accountEvent(e.changeType) { handleAccountChange(event, syncEngine) }
    case .fetchedRecordZoneChanges(let e):
      await handleFetched(
        records: e.modifications.map(\.record),
        deletedIDs: e.deletions.filter { $0.recordType == SyncRecord.type }.map(\.recordID.recordName), syncEngine)
    case .sentRecordZoneChanges(let e):
      await handleSent(
        saved: e.savedRecords, failed: e.failedRecordSaves.map { (record: $0.record, error: $0.error) }, syncEngine)
    default:
      break
    }
  }

  func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine) async
    -> CKSyncEngine.RecordZoneChangeBatch?
  {
    await batch(SyncRecord.inScope(syncEngine.state.pendingRecordZoneChanges, context.options.scope), syncEngine)
  }

  func batch(_ pending: [CKSyncEngine.PendingRecordZoneChange], _ syncEngine: CKSyncEngine) async
    -> CKSyncEngine.RecordZoneChangeBatch?
  {
    let mirror = state.mirror
    let fields = state.serverSystemFields
    return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { recordID in
      let id = recordID.recordName
      guard let local = mirror[id] else {
        syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
        return nil
      }
      return SyncRecord.make(id: id, local: local, systemFields: fields[id])
    }
  }

  func handleStateUpdate(_ engineState: Data?) {
    state.engineState = engineState
    if enqueuedAll {
      state.hasUploadedAll = true
      enqueuedAll = false
    }
    persist()
  }

  func handleAccountChange(_ event: AccountEvent, _ syncEngine: CKSyncEngine) {
    state = stateAfter(event, state)
    persist()
    // The engine drops its pending changes on an account change, so they are queued again here.
    if shouldEnqueueAll(isSignedIn: true, hasUploadedAll: state.hasUploadedAll, event: event) {
      enqueueAll(syncEngine)
    }
  }

  func handleFetched(records: [CKRecord], deletedIDs: [String], _ syncEngine: CKSyncEngine) async {
    let r = applyFetched(
      state, modifications: records.compactMap(SyncRecord.remote), deletions: deletedIDs,
      pendingDeletes: SyncRecord.pendingDeleteIDs(syncEngine.state.pendingRecordZoneChanges))
    guard !r.upserts.isEmpty || !r.deletes.isEmpty else { return }
    state = r.state
    // The engine saves its change token after this returns, so a crash before Dart saved refetches the changes.
    await deliver(r.upserts, r.deletes)
    persist()
  }

  func handleSent(saved: [CKRecord], failed: [(record: CKRecord, error: CKError)], _ syncEngine: CKSyncEngine)
    async
  {
    for record in saved {
      state.serverSystemFields[record.recordID.recordName] = SyncRecord.systemFields(of: record)
    }
    var resend: [CKSyncEngine.PendingRecordZoneChange] = []
    var saveZone = false
    var upserts: [String] = []
    for failed in failed {
      guard let failure = Self.saveFailure(failed.error) else {
        Self.log.error("save \(failed.record.recordID.recordName) failed: \(failed.error)")
        continue
      }
      let plan = planFailedSave(state, id: failed.record.recordID.recordName, failure: failure)
      state = plan.state
      if plan.resend { resend.append(.saveRecord(failed.record.recordID)) }
      saveZone = saveZone || plan.saveZone
      if let json = plan.upsert { upserts.append(json) }
    }
    if saveZone {
      syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: SyncRecord.zoneID))])
    }
    syncEngine.state.add(pendingRecordZoneChanges: resend)
    if !upserts.isEmpty { await deliver(upserts, []) }
    persist()
  }

  // Other codes are either retried by the engine itself or not recoverable here.
  private static func saveFailure(_ error: CKError) -> SaveFailure? {
    switch error.code {
    case .serverRecordChanged: return .serverChanged(error.serverRecord.flatMap(SyncRecord.remote))
    case .unknownItem: return .unknownItem
    case .zoneNotFound: return .zoneNotFound
    default: return nil
    }
  }

  private func enqueueAll(_ syncEngine: CKSyncEngine) {
    syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: SyncRecord.zoneID))])
    syncEngine.state.add(
      pendingRecordZoneChanges: state.mirror.keys.map { .saveRecord(SyncRecord.recordID($0)) })
    enqueuedAll = true
  }

  private func persist() {
    do {
      try SyncStateFile.save(state, to: stateURL)
    } catch {
      Self.log.error("saving sync state failed: \(error)")
    }
  }
}
