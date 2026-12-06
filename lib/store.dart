import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cloud_sync.dart';
import 'subscription.dart';

class SubscriptionStore extends ChangeNotifier {
  SubscriptionStore(
    this._prefs, {
    this.onChanged,
    this.sync = const NoopCloudSync(),
    DateTime Function()? now,
  }) : _now = now ?? (() => DateTime.now().toUtc());

  static const key = 'subscriptions_v1';
  static const corruptKey = 'subscriptions_v1_corrupt';

  final SharedPreferencesAsync _prefs;
  final Future<void> Function(List<Subscription>)? onChanged;
  final CloudSync sync;
  final DateTime Function() _now;

  List<Subscription> _items = const [];
  List<Subscription> get items => _items;
  bool recoveredFromCorruption = false;

  Future<void> load() async {
    final raw = await _prefs.getString(key);
    if (raw != null) {
      try {
        _items = [
          for (final e in jsonDecode(raw) as List<Object?>)
            Subscription.fromJson(e! as Map<String, Object?>),
        ];
      } catch (_) {
        // Back up before dropping so a bad write or schema change never
        // destroys data silently.
        final taken = await _prefs.getString(corruptKey) != null;
        final backupKey = taken
            ? '${corruptKey}_${DateTime.now().millisecondsSinceEpoch}'
            : corruptKey;
        await _prefs.setString(backupKey, raw);
        await _prefs.remove(key);
        _items = const [];
        recoveredFromCorruption = true;
      }
    }
    await _publish();
  }

  Future<void> upsert(Subscription s) async {
    final stamped = s.copyWith(updatedAt: _now());
    await _save([
      for (final e in _items)
        if (e.id != s.id) e,
      stamped,
    ]);
    await _syncSafely(() => sync.save(stamped));
  }

  Future<void> delete(String id) async {
    await _save([
      for (final e in _items)
        if (e.id != id) e,
    ]);
    await _syncSafely(() => sync.delete(id));
  }

  /// The handler must be set before start: the native side may deliver
  /// remote changes as soon as it starts.
  Future<void> startSync() {
    sync.onRemoteChanges = applyRemote;
    return sync.start(_items);
  }

  /// Last write wins: a remote record replaces the local one only when its
  /// updatedAt is strictly newer. Never echoes back to [sync].
  Future<void> applyRemote(
    List<String> upsertsJson,
    List<String> deletes,
  ) async {
    final byId = {for (final e in _items) e.id: e};
    var changed = false;
    for (final raw in upsertsJson) {
      final Subscription remote;
      try {
        remote = Subscription.fromJson(jsonDecode(raw) as Map<String, Object?>);
      } catch (e) {
        debugPrint('skipped invalid remote record: $e');
        continue;
      }
      final local = byId[remote.id];
      if (local == null || remote.updatedAt.isAfter(local.updatedAt)) {
        byId[remote.id] = remote;
        changed = true;
      }
    }
    for (final id in deletes) {
      changed = byId.remove(id) != null || changed;
    }
    if (changed) await _save(byId.values.toList());
  }

  Future<void> _syncSafely(Future<void> Function() call) async {
    try {
      await call();
    } catch (e) {
      // Local storage is the source of truth; a failed sync must not undo it.
      debugPrint('cloud sync failed: $e');
    }
  }

  Future<void> _save(List<Subscription> next) async {
    await _prefs.setString(key, jsonEncode([for (final e in next) e.toJson()]));
    _items = next;
    await _publish();
  }

  Future<void> _publish() async {
    notifyListeners();
    await onChanged?.call(_items);
  }
}
