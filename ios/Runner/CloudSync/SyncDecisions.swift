import Foundation

let subscriptionZoneName = "Subscriptions"

enum ConflictWinner: Equatable { case local, server }

// A tie goes to the server so both devices converge on the same record.
func resolveConflict(local: Date, server: Date) -> ConflictWinner {
  local > server ? .local : .server
}

enum AccountEvent { case signIn, signOut, switchAccounts }

func shouldEnqueueAll(isSignedIn: Bool, hasUploadedAll: Bool, event: AccountEvent?) -> Bool {
  switch event {
  case .signIn, .switchAccounts: return true
  case .signOut: return false
  case nil: return isSignedIn && !hasUploadedAll
  }
}

// The mirror stays: it is the only copy of local data once the server fields are gone.
func stateAfter(_ event: AccountEvent, _ s: SyncState) -> SyncState {
  switch event {
  case .signIn:
    return s
  case .signOut, .switchAccounts:
    var out = s
    out.engineState = nil
    out.serverSystemFields = [:]
    out.hasUploadedAll = false
    return out
  }
}

// An unreadable file is treated as a first launch: Dart's data is the truth and is sent again in full.
func stateOnStart(file url: URL, all: [String: LocalRecord]) -> SyncState {
  guard var s = try? SyncStateFile.load(from: url) else {
    return SyncState(engineState: nil, mirror: all, serverSystemFields: [:], hasUploadedAll: false)
  }
  s.mirror = all
  return s
}

struct RemoteRecord: Equatable {
  var id: String
  var record: LocalRecord
  var systemFields: Data
}

// Every fetched JSON goes to Dart, which keeps only the newer ones; the mirror follows the same rule.
// Edits are last-write-wins by updatedAt, so a newer fetched edit replaces an unsent local one.
// Unsent local work wins over fetched deletions only: a pending delete keeps the record deleted, and a
// pending save keeps a record that another device deleted, so that sending it recreates the record.
func applyFetched(
  _ s: SyncState, modifications: [RemoteRecord], deletions: [String], pendingSaves: Set<String>,
  pendingDeletes: Set<String>
) -> (state: SyncState, upserts: [String], deletes: [String]) {
  var out = s
  let modifications = modifications.filter { !pendingDeletes.contains($0.id) }
  for m in modifications {
    out.serverSystemFields[m.id] = m.systemFields
    if let local = out.mirror[m.id], resolveConflict(local: local.updatedAt, server: m.record.updatedAt) == .local {
      continue
    }
    out.mirror[m.id] = m.record
  }
  for id in deletions {
    out.serverSystemFields[id] = nil
  }
  let deletes = deletions.filter { !pendingSaves.contains($0) }
  for id in deletes {
    out.mirror[id] = nil
  }
  return (out, modifications.map(\.record.json), deletes)
}

// A purged or reset zone must not be uploaded again (CKSyncEngineEvent.h), so every local record goes too.
func applyZoneDeletion(_ s: SyncState, deletedZones: [String]) -> (state: SyncState, deletes: [String]) {
  guard deletedZones.contains(subscriptionZoneName) else { return (s, []) }
  var out = s
  out.mirror = [:]
  out.serverSystemFields = [:]
  return (out, s.mirror.keys.sorted())
}

enum SaveFailure: Equatable {
  case serverChanged(RemoteRecord?)
  case unknownItem
  case zoneNotFound
}

struct FailedSavePlan: Equatable {
  var state: SyncState
  var resend: Bool
  var saveZone: Bool
  var upsert: String?
}

func planFailedSave(_ s: SyncState, id: String, failure: SaveFailure) -> FailedSavePlan {
  var out = s
  switch failure {
  case .serverChanged(nil):
    return FailedSavePlan(state: s, resend: false, saveZone: false, upsert: nil)
  case .serverChanged(let server?):
    out.serverSystemFields[id] = server.systemFields
    guard let local = s.mirror[id] else {
      return FailedSavePlan(state: out, resend: false, saveZone: false, upsert: nil)
    }
    if resolveConflict(local: local.updatedAt, server: server.record.updatedAt) == .local {
      return FailedSavePlan(state: out, resend: true, saveZone: false, upsert: nil)
    }
    out.mirror[id] = server.record
    return FailedSavePlan(state: out, resend: false, saveZone: false, upsert: server.record.json)
  case .unknownItem, .zoneNotFound:
    // The stored fields point at a record or zone the server no longer has.
    out.serverSystemFields[id] = nil
    return FailedSavePlan(state: out, resend: true, saveZone: failure == .zoneNotFound, upsert: nil)
  }
}
