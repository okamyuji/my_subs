import Flutter
import os

@MainActor
enum CloudSyncChannel {
  private nonisolated static let log = Logger(subsystem: "work.okamyuji.mySubs", category: "CloudSync")
  nonisolated static let defaultStateURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appending(path: "cloud_sync_state.json")

  // The messenger keeps the handler, and with it the engine, alive.
  @discardableResult
  static func register(messenger: FlutterBinaryMessenger, stateURL: URL = defaultStateURL) -> CloudSyncEngine {
    let channel = FlutterMethodChannel(name: "my_subs/cloud_sync", binaryMessenger: messenger)
    let engine = CloudSyncEngine(stateURL: stateURL) { upserts, deletes in
      // Dart answers only after it has saved, which is what lets the engine persist its state.
      await withCheckedContinuation { done in
        channel.invokeMethod("remoteChanges", arguments: ["upserts": upserts, "deletes": deletes]) { reply in
          let saved = dartSaved(reply)
          if !saved { log.error("remoteChanges failed in Dart: \(String(describing: reply))") }
          done.resume(returning: saved)
        }
      }
    }
    channel.setMethodCallHandler { call, result in
      // Flutter calls this on the main thread; running it in place keeps start, save and delete in order.
      MainActor.assumeIsolated { handle(call, result, engine) }
    }
    return engine
  }

  static func handle(_ call: FlutterMethodCall, _ result: FlutterResult, _ engine: CloudSyncEngine) {
    switch call.method {
    case "start":
      guard let all = LocalRecord.parseAll(call.arguments) else { return result(badArgs(call)) }
      engine.start(all: all)
    case "save":
      guard let (id, record) = LocalRecord.parse(call.arguments) else { return result(badArgs(call)) }
      engine.save(id: id, record: record)
    case "delete":
      guard let id = (call.arguments as? [String: Any])?["id"] as? String else { return result(badArgs(call)) }
      engine.delete(id: id)
    default:
      return result(FlutterMethodNotImplemented)
    }
    result(nil)
  }

  nonisolated static func dartSaved(_ reply: Any?) -> Bool {
    !(reply is FlutterError) && (reply as AnyObject) !== (FlutterMethodNotImplemented as AnyObject)
  }

  private static func badArgs(_ call: FlutterMethodCall) -> FlutterError {
    FlutterError(code: "bad_args", message: "invalid arguments for \(call.method)", details: nil)
  }
}
