import Foundation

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
