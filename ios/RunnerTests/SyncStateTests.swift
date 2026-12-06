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
}
