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
}
