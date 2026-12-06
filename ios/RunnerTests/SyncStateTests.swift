import XCTest

@testable import Runner

final class SyncStateTests: XCTestCase {
  private var dir: URL!

  override func setUpWithError() throws {
    dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: dir)
  }

  func testStateFileRoundTrip() throws {
    let s = SyncState(
      engineState: Data([9, 8]),
      mirror: ["a": LocalRecord(json: "{\"k\":1}", updatedAt: Date(timeIntervalSince1970: 1_234.567))],
      serverSystemFields: ["a": Data([7])],
      hasUploadedAll: true)
    let url = dir.appendingPathComponent("state.json")
    try SyncStateFile.save(s, to: url)
    XCTAssertEqual(try SyncStateFile.load(from: url), s)
  }

  func testSaveOverwritesExistingFile() throws {
    let url = dir.appendingPathComponent("state.json")
    var s = SyncState(engineState: nil, mirror: [:], serverSystemFields: [:], hasUploadedAll: false)
    try SyncStateFile.save(s, to: url)
    s.hasUploadedAll = true
    try SyncStateFile.save(s, to: url)
    XCTAssertEqual(try SyncStateFile.load(from: url), s)
  }

  func testMissingStateFileThrowsFileNotFound() {
    let url = dir.appendingPathComponent("none.json")
    XCTAssertThrowsError(try SyncStateFile.load(from: url)) { error in
      XCTAssertEqual((error as? CocoaError)?.code, .fileReadNoSuchFile)
    }
  }

  func testCorruptStateFileThrows() throws {
    let url = dir.appendingPathComponent("state.json")
    try Data("not json".utf8).write(to: url)
    XCTAssertThrowsError(try SyncStateFile.load(from: url)) { error in
      XCTAssertTrue(error is DecodingError)
    }
  }

  private let all = ["a": LocalRecord(json: "{\"id\":\"a\"}", updatedAt: Date(timeIntervalSince1970: 5))]

  func testCorruptStateFileRestartsFromDartSnapshot() throws {
    let url = dir.appendingPathComponent("state.json")
    try Data("not json".utf8).write(to: url)
    XCTAssertEqual(
      stateOnStart(file: url, all: all),
      SyncState(engineState: nil, mirror: all, serverSystemFields: [:], hasUploadedAll: false))
  }

  func testMissingStateFileStartsFromDartSnapshot() {
    let url = dir.appendingPathComponent("none.json")
    XCTAssertEqual(
      stateOnStart(file: url, all: all),
      SyncState(engineState: nil, mirror: all, serverSystemFields: [:], hasUploadedAll: false))
  }

  func testStartKeepsEngineStateAndReplacesMirrorWithDartSnapshot() throws {
    let url = dir.appendingPathComponent("state.json")
    let old = SyncState(
      engineState: Data([1]),
      mirror: ["gone": LocalRecord(json: "{}", updatedAt: Date(timeIntervalSince1970: 1))],
      serverSystemFields: ["a": Data([2])],
      hasUploadedAll: true)
    try SyncStateFile.save(old, to: url)
    XCTAssertEqual(
      stateOnStart(file: url, all: all),
      SyncState(engineState: Data([1]), mirror: all, serverSystemFields: ["a": Data([2])], hasUploadedAll: true))
  }

  func testSaveCreatesMissingParentDirectory() throws {
    let url = dir.appendingPathComponent("sub/dir/state.json")
    let s = SyncState(engineState: nil, mirror: [:], serverSystemFields: [:], hasUploadedAll: true)
    try SyncStateFile.save(s, to: url)
    XCTAssertEqual(try SyncStateFile.load(from: url), s)
  }

  func testParsesRecordArgumentsWithMillisecondTimestamp() {
    let args: [String: Any] = ["id": "a", "json": "{}", "updatedAt": NSNumber(value: 1_500)]
    let parsed = LocalRecord.parse(args)
    XCTAssertEqual(parsed?.id, "a")
    XCTAssertEqual(parsed?.record, LocalRecord(json: "{}", updatedAt: Date(timeIntervalSince1970: 1.5)))
  }

  func testRejectsRecordArgumentsWithMissingOrWrongFields() {
    XCTAssertNil(LocalRecord.parse(nil))
    XCTAssertNil(LocalRecord.parse(["json": "{}", "updatedAt": 1]))
    XCTAssertNil(LocalRecord.parse(["id": "a", "updatedAt": 1]))
    XCTAssertNil(LocalRecord.parse(["id": "a", "json": "{}"]))
    XCTAssertNil(LocalRecord.parse(["id": "a", "json": "{}", "updatedAt": "1"]))
  }

  func testParsesStartArgumentsIntoMirrorKeyedById() {
    let args: [String: Any] = ["all": [
      ["id": "a", "json": "A", "updatedAt": 1_000],
      ["id": "b", "json": "B", "updatedAt": 2_000],
    ]]
    XCTAssertEqual(LocalRecord.parseAll(args), [
      "a": LocalRecord(json: "A", updatedAt: Date(timeIntervalSince1970: 1)),
      "b": LocalRecord(json: "B", updatedAt: Date(timeIntervalSince1970: 2)),
    ])
  }

  func testParsesEmptyStartArguments() {
    XCTAssertEqual(LocalRecord.parseAll(["all": [Any]()]), [:])
  }

  func testRejectsStartArgumentsWithAnyBadRecord() {
    XCTAssertNil(LocalRecord.parseAll(nil))
    XCTAssertNil(LocalRecord.parseAll(["all": "x"]))
    XCTAssertNil(LocalRecord.parseAll(["all": [["id": "a", "json": "A", "updatedAt": 1], ["id": "b"]]]))
  }
}
