import Foundation

struct LocalRecord: Codable, Equatable {
  var json: String
  var updatedAt: Date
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
    try JSONEncoder().encode(s).write(to: url, options: .atomic)
  }
}
