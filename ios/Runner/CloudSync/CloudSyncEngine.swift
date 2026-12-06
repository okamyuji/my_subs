import CloudKit
import os

@MainActor
final class CloudSyncEngine: CKSyncEngineDelegate {
  static let containerID = "iCloud.work.okamyuji.mySubs"
  private static let log = Logger(subsystem: "work.okamyuji.mySubs", category: "CloudSync")

  private let stateURL: URL
  private let isSignedIn: (CKContainer) async -> Bool
  // Returns whether Dart saved the changes.
  private let deliver: ([String], [String]) async -> Bool
  private var state = SyncState(engineState: nil, mirror: [:], serverSystemFields: [:], hasUploadedAll: false)
  private(set) var engine: CKSyncEngine?
  private(set) var accountCheck: Task<Void, Never>?
  // hasUploadedAll may only reach disk together with an engine state that holds the queued saves.
  private var enqueuedAll = false
  // After Dart failed to save fetched changes, the saved engine state stays at the last good one,
  // so the next launch fetches those changes again.
  private var engineStateFrozen = false
  // Ids deleted on this device while copies are on their way to Dart; nil when no delivery is in flight.
  private var deletedDuringDelivery: Set<String>?

  init(
    stateURL: URL, isSignedIn: @escaping (CKContainer) async -> Bool = CloudSyncEngine.accountAvailable,
    deliver: @escaping ([String], [String]) async -> Bool
  ) {
    self.stateURL = stateURL
    self.isSignedIn = isSignedIn
    self.deliver = deliver
  }

  static func accountAvailable(_ container: CKContainer) async -> Bool {
    (try? await container.accountStatus()) == .available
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
    accountCheck = Task { enqueueAllIfNeeded(signedIn: await isSignedIn(container)) }
  }

  private func enqueueAllIfNeeded(signedIn: Bool) {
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
    deletedDuringDelivery?.insert(id)
  }

  func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
    guard let input = EngineInput.from(event) else { return }
    await handle(input, syncEngine)
  }

  func handle(_ input: EngineInput, _ syncEngine: CKSyncEngine) async {
    switch input {
    case .stateUpdate(let data): handleStateUpdate(data)
    case .account(let event): handleAccountChange(event, syncEngine)
    case .zonesDeleted(let zones): await handleZonesDeleted(zones)
    case .fetched(let records, let deleted): await handleFetched(records, deleted, syncEngine)
    case .sent(let saved, let deletedIDs, let failed): await handleSent(saved, deletedIDs, failed, syncEngine)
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

  private func handleStateUpdate(_ engineState: Data?) {
    if !engineStateFrozen { state.engineState = engineState }
    if enqueuedAll {
      state.hasUploadedAll = true
      enqueuedAll = false
    }
    persist()
  }

  private func handleAccountChange(_ event: AccountEvent, _ syncEngine: CKSyncEngine) {
    state = stateAfter(event, state)
    persist()
    // The engine drops its pending changes on an account change, so they are queued again here.
    if shouldEnqueueAll(isSignedIn: true, hasUploadedAll: state.hasUploadedAll, event: event) {
      enqueueAll(syncEngine)
    }
  }

  private func handleZonesDeleted(_ zones: [String]) async {
    let deletes = applyZoneDeletion(state, deletedZones: zones).deletes
    guard !deletes.isEmpty else { return }
    await commit(upserts: [], ids: [], deletes: deletes) { applyZoneDeletion($0, deletedZones: zones).state }
  }

  private func handleFetched(
    _ records: [CKRecord], _ deleted: [(id: String, type: CKRecord.RecordType)], _ syncEngine: CKSyncEngine
  ) async {
    let remote = records.compactMap(SyncRecord.remote)
    let deletedIDs = deleted.filter { $0.type == SyncRecord.type }.map(\.id)
    func apply(_ s: SyncState) -> (state: SyncState, upserts: [String], deletes: [String]) {
      let pending = SyncRecord.pendingIDs(syncEngine.state.pendingRecordZoneChanges)
      return applyFetched(
        s, modifications: remote, deletions: deletedIDs, pendingSaves: pending.saves, pendingDeletes: pending.deletes)
    }
    let r = apply(state)
    guard r.state != state else { return }
    await commit(upserts: r.upserts, ids: remote.map(\.id), deletes: r.deletes) { apply($0).state }
  }

  // The engine saves its change token after the event handler returns, so a crash before Dart saved
  // fetches the changes again; a Dart failure freezes the saved engine state for the same effect.
  // The changes are applied after the await so that local saves made meanwhile are kept.
  private func commit(
    upserts: [String], ids: [String], deletes: [String], apply: (SyncState) -> SyncState
  ) async {
    var revoked: [String] = []
    if !(upserts.isEmpty && deletes.isEmpty) {
      let result = await deliverToDart(upserts, ids: ids, deletes: deletes)
      guard result.saved else {
        engineStateFrozen = true
        return
      }
      revoked = result.revoked
    }
    state = apply(state)
    // The engine may have sent the delete already, so apply no longer sees it as pending.
    for id in revoked {
      state.mirror[id] = nil
      state.serverSystemFields[id] = nil
    }
    persist()
  }

  // A delete made while the copies were on their way to Dart wins, as a pending delete does, and the
  // mirror has already dropped the record, so Dart drops its copy too.
  private func deliverToDart(
    _ upserts: [String], ids: [String], deletes: [String]
  ) async -> (saved: Bool, revoked: [String]) {
    deletedDuringDelivery = []
    let saved = await deliver(upserts, deletes)
    let revoked = ids.filter { deletedDuringDelivery?.contains($0) ?? false }
    deletedDuringDelivery = nil
    guard saved else { return (false, []) }
    if !revoked.isEmpty { _ = await deliver([], revoked) }
    return (true, revoked)
  }

  private func handleSent(
    _ saved: [CKRecord], _ deletedIDs: [String], _ failed: [(record: CKRecord, error: CKError)],
    _ syncEngine: CKSyncEngine
  ) async {
    for record in saved {
      state.serverSystemFields[record.recordID.recordName] = SyncRecord.systemFields(of: record)
    }
    for id in deletedIDs {
      state.serverSystemFields[id] = nil
    }
    var resend: [CKSyncEngine.PendingRecordZoneChange] = []
    var saveZone = false
    var upserts: [String] = []
    var upsertIDs: [String] = []
    for (record, error) in failed {
      // Other codes are either retried by the engine itself or not recoverable here.
      guard let failure = SyncRecord.saveFailure(error) else {
        Self.log.error("save \(record.recordID.recordName) failed: \(error)")
        continue
      }
      let plan = planFailedSave(state, id: record.recordID.recordName, failure: failure)
      state = plan.state
      if plan.resend { resend.append(.saveRecord(record.recordID)) }
      saveZone = saveZone || plan.saveZone
      if let json = plan.upsert {
        upserts.append(json)
        upsertIDs.append(record.recordID.recordName)
      }
    }
    if saveZone {
      syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: SyncRecord.zoneID))])
    }
    syncEngine.state.add(pendingRecordZoneChanges: resend)
    persist()
    if !upserts.isEmpty { _ = await deliverToDart(upserts, ids: upsertIDs, deletes: []) }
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

// The values CloudSyncEngine needs from a CKSyncEngine.Event. Event payloads have no public
// initializers, so tests drive the engine with these values instead.
enum EngineInput {
  case stateUpdate(Data?)
  case account(AccountEvent)
  case zonesDeleted([String])
  case fetched(records: [CKRecord], deleted: [(id: String, type: CKRecord.RecordType)])
  case sent(saved: [CKRecord], deletedIDs: [String], failed: [(record: CKRecord, error: CKError)])

  // One pattern per extractor keeps each untestable piece to a single branch.
  static func from(_ event: CKSyncEngine.Event) -> EngineInput? {
    stateUpdate(event) ?? account(event) ?? zonesDeleted(event) ?? fetched(event) ?? sent(event)
  }

  private static func stateUpdate(_ event: CKSyncEngine.Event) -> EngineInput? {
    guard case .stateUpdate(let e) = event else { return nil }
    return .stateUpdate(try? JSONEncoder().encode(e.stateSerialization))
  }

  private static func account(_ event: CKSyncEngine.Event) -> EngineInput? {
    guard case .accountChange(let e) = event else { return nil }
    return SyncRecord.accountEvent(e.changeType).map(EngineInput.account)
  }

  private static func zonesDeleted(_ event: CKSyncEngine.Event) -> EngineInput? {
    guard case .fetchedDatabaseChanges(let e) = event else { return nil }
    return .zonesDeleted(e.deletions.map(\.zoneID.zoneName))
  }

  private static func fetched(_ event: CKSyncEngine.Event) -> EngineInput? {
    guard case .fetchedRecordZoneChanges(let e) = event else { return nil }
    return .fetched(
      records: e.modifications.map(\.record),
      deleted: e.deletions.map { (id: $0.recordID.recordName, type: $0.recordType) })
  }

  private static func sent(_ event: CKSyncEngine.Event) -> EngineInput? {
    guard case .sentRecordZoneChanges(let e) = event else { return nil }
    return .sent(
      saved: e.savedRecords, deletedIDs: e.deletedRecordIDs.map(\.recordName),
      failed: e.failedRecordSaves.map { (record: $0.record, error: $0.error) })
  }
}
