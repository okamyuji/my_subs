import CloudKit

enum SyncRecord {
  static let zoneID = CKRecordZone.ID(zoneName: subscriptionZoneName)
  static let type = "Subscription"

  static func recordID(_ id: String) -> CKRecord.ID {
    CKRecord.ID(recordName: id, zoneID: zoneID)
  }

  // Building on the last server copy's system fields carries its change tag, so the save does not hit serverRecordChanged.
  static func make(id: String, local: LocalRecord, systemFields: Data?) -> CKRecord {
    let record = systemFields.flatMap(decode) ?? CKRecord(recordType: type, recordID: recordID(id))
    record["json"] = local.json
    record["updatedAt"] = local.updatedAt
    return record
  }

  static func remote(from record: CKRecord) -> RemoteRecord? {
    guard record.recordType == type, let json = record["json"] as? String,
      let updatedAt = record["updatedAt"] as? Date
    else { return nil }
    return RemoteRecord(
      id: record.recordID.recordName, record: LocalRecord(json: json, updatedAt: updatedAt),
      systemFields: systemFields(of: record))
  }

  static func systemFields(of record: CKRecord) -> Data {
    let archiver = NSKeyedArchiver(requiringSecureCoding: true)
    record.encodeSystemFields(with: archiver)
    return archiver.encodedData
  }

  static func pendingIDs(_ changes: [CKSyncEngine.PendingRecordZoneChange]) -> (saves: Set<String>, deletes: Set<String>) {
    var saves = Set<String>()
    var deletes = Set<String>()
    for change in changes {
      switch change {
      case .saveRecord(let id): saves.insert(id.recordName)
      case .deleteRecord(let id): deletes.insert(id.recordName)
      @unknown default: break
      }
    }
    return (saves, deletes)
  }

  static func saveFailure(_ error: CKError) -> SaveFailure? {
    switch error.code {
    case .serverRecordChanged: return .serverChanged(error.serverRecord.flatMap(remote))
    case .unknownItem: return .unknownItem
    case .zoneNotFound: return .zoneNotFound
    default: return nil
    }
  }

  static func inScope(
    _ changes: [CKSyncEngine.PendingRecordZoneChange], _ scope: CKSyncEngine.SendChangesOptions.Scope
  ) -> [CKSyncEngine.PendingRecordZoneChange] {
    changes.filter { scope.contains($0) }
  }

  static func accountEvent(_ change: CKSyncEngine.Event.AccountChange.ChangeType) -> AccountEvent? {
    switch change {
    case .signIn: return .signIn
    case .signOut: return .signOut
    case .switchAccounts: return .switchAccounts
    @unknown default: return nil
    }
  }

  private static func decode(_ data: Data) -> CKRecord? {
    guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
    unarchiver.requiresSecureCoding = true
    return CKRecord(coder: unarchiver)
  }
}
