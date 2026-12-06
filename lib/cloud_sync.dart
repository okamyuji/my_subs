import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'subscription.dart';

typedef RemoteChangesHandler = Future<void> Function(
  List<String> upsertsJson,
  List<String> deletes,
);

abstract interface class CloudSync {
  Future<void> start(List<Subscription> all);
  Future<void> save(Subscription s);
  Future<void> delete(String id);
  set onRemoteChanges(RemoteChangesHandler handler);
}

class NoopCloudSync implements CloudSync {
  const NoopCloudSync();

  @override
  Future<void> start(List<Subscription> all) async {}

  @override
  Future<void> save(Subscription s) async {}

  @override
  Future<void> delete(String id) async {}

  @override
  set onRemoteChanges(RemoteChangesHandler handler) {}
}

class MethodChannelCloudSync implements CloudSync {
  MethodChannelCloudSync([
    this._channel = const MethodChannel('my_subs/cloud_sync'),
  ]) {
    _channel.setMethodCallHandler(_onCall);
  }

  final MethodChannel _channel;
  RemoteChangesHandler? _handler;

  @override
  set onRemoteChanges(RemoteChangesHandler handler) => _handler = handler;

  @override
  Future<void> start(List<Subscription> all) =>
      _channel.invokeMethod<void>('start', {
        'all': [for (final s in all) _record(s)],
      });

  @override
  Future<void> save(Subscription s) =>
      _channel.invokeMethod<void>('save', _record(s));

  @override
  Future<void> delete(String id) =>
      _channel.invokeMethod<void>('delete', {'id': id});

  // The native side must know updatedAt without parsing the JSON.
  static Map<String, Object> _record(Subscription s) => {
    'id': s.id,
    'json': jsonEncode(s.toJson()),
    'updatedAt': s.updatedAt.millisecondsSinceEpoch,
  };

  Future<Object?> _onCall(MethodCall call) async {
    if (call.method != 'remoteChanges') return null;
    final args = call.arguments as Map<Object?, Object?>;
    await _handler?.call(
      List<String>.from(args['upserts']! as List<Object?>),
      List<String>.from(args['deletes']! as List<Object?>),
    );
    return null;
  }
}

CloudSync cloudSyncForPlatform() => defaultTargetPlatform == TargetPlatform.iOS
    ? MethodChannelCloudSync()
    : const NoopCloudSync();
