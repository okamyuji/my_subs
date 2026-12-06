import CloudKit
import XCTest

@testable import Runner

final class SyncRecordTests: XCTestCase {
  private let local = LocalRecord(json: "{\"id\":\"a\"}", updatedAt: Date(timeIntervalSince1970: 1_234.5))

  func testNewRecordLivesInSubscriptionsZoneWithJsonAndUpdatedAt() {
    let r = SyncRecord.make(id: "a", local: local, systemFields: nil)
    XCTAssertEqual(r.recordType, "Subscription")
    XCTAssertEqual(r.recordID, CKRecord.ID(recordName: "a", zoneID: CKRecordZone.ID(zoneName: "Subscriptions")))
    XCTAssertEqual(r["json"] as? String, local.json)
    XCTAssertEqual(r["updatedAt"] as? Date, local.updatedAt)
  }

  func testRecordBuiltOnStoredSystemFieldsKeepsTheirIdentity() {
    // A zone other than the default proves the identity came from the stored fields.
    let base = CKRecord(recordType: "Subscription", recordID: CKRecord.ID(recordName: "a", zoneID: CKRecordZone.ID(zoneName: "Z")))
    base["extra"] = "x"
    let fields = SyncRecord.systemFields(of: base)
    let newer = LocalRecord(json: "{}", updatedAt: Date(timeIntervalSince1970: 2_000))
    let r = SyncRecord.make(id: "a", local: newer, systemFields: fields)
    XCTAssertEqual(r.recordID, base.recordID)
    XCTAssertEqual(r.creationDate, base.creationDate)
    XCTAssertNil(r["extra"], "system fields must not carry user fields")
    XCTAssertEqual(r["json"] as? String, "{}")
    XCTAssertEqual(r["updatedAt"] as? Date, newer.updatedAt)
  }

  func testUnreadableSystemFieldsFallBackToANewRecord() {
    let r = SyncRecord.make(id: "a", local: local, systemFields: Data("junk".utf8))
    XCTAssertEqual(r.recordID.recordName, "a")
    XCTAssertEqual(r["json"] as? String, local.json)
  }

  func testRemoteRecordRoundTrip() {
    let r = SyncRecord.make(id: "a", local: local, systemFields: nil)
    let remote = SyncRecord.remote(from: r)
    XCTAssertEqual(remote?.id, "a")
    XCTAssertEqual(remote?.record, local)
    XCTAssertEqual(remote?.systemFields, SyncRecord.systemFields(of: r))
  }

  func testRemoteRejectsOtherTypesAndMissingFields() {
    let other = CKRecord(recordType: "Other", recordID: SyncRecord.recordID("a"))
    other["json"] = "{}"
    other["updatedAt"] = Date()
    XCTAssertNil(SyncRecord.remote(from: other))

    let noJson = SyncRecord.make(id: "a", local: local, systemFields: nil)
    noJson["json"] = nil
    XCTAssertNil(SyncRecord.remote(from: noJson))

    let noDate = SyncRecord.make(id: "a", local: local, systemFields: nil)
    noDate["updatedAt"] = nil
    XCTAssertNil(SyncRecord.remote(from: noDate))
  }

  func testPendingIDsSplitsSavesAndDeletes() {
    let changes: [CKSyncEngine.PendingRecordZoneChange] = [
      .saveRecord(SyncRecord.recordID("a")), .deleteRecord(SyncRecord.recordID("b")),
    ]
    let ids = SyncRecord.pendingIDs(changes)
    XCTAssertEqual(ids.saves, ["a"])
    XCTAssertEqual(ids.deletes, ["b"])
  }

  func testAccountEventMapsEachChangeType() {
    let u = CKRecord.ID(recordName: "u")
    let v = CKRecord.ID(recordName: "v")
    XCTAssertEqual(SyncRecord.accountEvent(.signIn(currentUser: u)), .signIn)
    XCTAssertEqual(SyncRecord.accountEvent(.signOut(previousUser: u)), .signOut)
    XCTAssertEqual(SyncRecord.accountEvent(.switchAccounts(previousUser: u, currentUser: v)), .switchAccounts)
  }

  func testInScopeKeepsOnlyChangesTheScopeContains() {
    let a = CKSyncEngine.PendingRecordZoneChange.saveRecord(SyncRecord.recordID("a"))
    let b = CKSyncEngine.PendingRecordZoneChange.deleteRecord(SyncRecord.recordID("b"))
    XCTAssertEqual(SyncRecord.inScope([a, b], .recordIDs([SyncRecord.recordID("a")])), [a])
    XCTAssertEqual(SyncRecord.inScope([a, b], .all), [a, b])
  }

  func testSaveFailureMapsTheCodesTheAppHandles() {
    let server = SyncRecord.make(id: "a", local: local, systemFields: nil)
    let changed = CKError(.serverRecordChanged, userInfo: [CKRecordChangedErrorServerRecordKey: server])
    XCTAssertEqual(SyncRecord.saveFailure(changed), .serverChanged(SyncRecord.remote(from: server)))
    XCTAssertEqual(SyncRecord.saveFailure(CKError(.serverRecordChanged)), .serverChanged(nil))
    XCTAssertEqual(SyncRecord.saveFailure(CKError(.unknownItem)), .unknownItem)
    XCTAssertEqual(SyncRecord.saveFailure(CKError(.zoneNotFound)), .zoneNotFound)
    XCTAssertNil(SyncRecord.saveFailure(CKError(.networkFailure)))
  }
}
