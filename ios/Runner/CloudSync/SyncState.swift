import Foundation

struct LocalRecord: Codable, Equatable {
  var json: String
  var updatedAt: Date

  // updatedAt crosses the channel as UTC milliseconds.
  static func parse(_ args: Any?) -> (id: String, record: LocalRecord)? {
    guard let m = args as? [String: Any], let id = m["id"] as? String, let json = m["json"] as? String,
      let ms = m["updatedAt"] as? NSNumber
    else { return nil }
    return (id, LocalRecord(json: json, updatedAt: Date(timeIntervalSince1970: ms.doubleValue / 1000)))
  }

  static func parseAll(_ args: Any?) -> [String: LocalRecord]? {
    guard let list = (args as? [String: Any])?["all"] as? [Any] else { return nil }
    var out: [String: LocalRecord] = [:]
    for item in list {
      guard let (id, record) = parse(item) else { return nil }
      out[id] = record
    }
    return out
  }
}

struct SyncState: Codable, Equatable {
  var engineState: Data?
  var mirror: [String: LocalRecord]
  var serverSystemFields: [String: Data]
  var hasUploadedAll: Bool
}

enum SyncStateFile {
  static func load(from url: URL) throws -> SyncState {
    try JSONDecoder().decode(SyncState.self, from: Data(contentsOf: url))
  }

  // .atomic: a crash mid-write must not leave a truncated file that load() rejects.
  static func save(_ s: SyncState, to url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(s).write(to: url, options: .atomic)
  }
}
