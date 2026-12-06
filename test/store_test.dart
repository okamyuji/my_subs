import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:my_subs/cloud_sync.dart';
import 'package:my_subs/store.dart';
import 'package:my_subs/subscription.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

Subscription sub(String id, {int amount = 100, DateTime? at}) => Subscription(
  id: id,
  name: id,
  category: Category.other,
  amountYen: amount,
  intervalMonths: 1,
  firstBillingDate: DateTime(2026, 1, 1),
  updatedAt: at,
);

class FakeCloudSync implements CloudSync {
  FakeCloudSync({this.throwOnCall = false});

  final bool throwOnCall;
  final events = <String>[];
  Future<void> Function(List<String>, List<String>)? handler;
  final saved = <Subscription>[];
  final deleted = <String>[];

  @override
  set onRemoteChanges(
    Future<void> Function(List<String>, List<String>) handler,
  ) {
    events.add('handler');
    this.handler = handler;
  }

  @override
  Future<void> start(List<Subscription> all) async {
    events.add('start:${all.length}');
  }

  @override
  Future<void> save(Subscription s) async {
    saved.add(s);
    if (throwOnCall) throw StateError('boom');
  }

  @override
  Future<void> delete(String id) async {
    deleted.add(id);
    if (throwOnCall) throw StateError('boom');
  }
}

String _subJson(Subscription s) => jsonEncode(s.toJson());

String _json(Map<String, Object?> m) => jsonEncode(m);

void main() {
  late SharedPreferencesAsync prefs;
  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    prefs = SharedPreferencesAsync();
  });

  test('starts empty and persists upserts across instances', () async {
    final store = SubscriptionStore(prefs);
    await store.load();
    expect(store.items, isEmpty);
    await store.upsert(sub('a'));
    await store.upsert(sub('a', amount: 200));
    final reloaded = SubscriptionStore(prefs);
    await reloaded.load();
    expect(reloaded.items.single.amountYen, 200);
    expect(reloaded.recoveredFromCorruption, isFalse);
  });

  test('upsert stamps updatedAt from the clock', () async {
    final store = SubscriptionStore(
      prefs,
      now: () => DateTime.utc(2026, 12, 6),
    );
    await store.load();
    await store.upsert(sub('a'));
    expect(store.items.single.updatedAt, DateTime.utc(2026, 12, 6));
    final reloaded = SubscriptionStore(prefs);
    await reloaded.load();
    expect(reloaded.items.single.updatedAt, DateTime.utc(2026, 12, 6));
  });

  test('delete removes the item and notifies', () async {
    var notified = 0;
    final changed = <int>[];
    final store = SubscriptionStore(
      prefs,
      onChanged: (items) async => changed.add(items.length),
    )..addListener(() => notified++);
    await store.load();
    await store.upsert(sub('a'));
    await store.delete('a');
    expect(store.items, isEmpty);
    expect(notified, 3);
    expect(changed, [0, 1, 0]);
  });

  test('backs up corrupt data and starts empty', () async {
    await prefs.setString(SubscriptionStore.key, '{not json');
    final store = SubscriptionStore(prefs);
    await store.load();
    expect(store.items, isEmpty);
    expect(store.recoveredFromCorruption, isTrue);
    expect(await prefs.getString(SubscriptionStore.corruptKey), '{not json');
    expect(await prefs.getString(SubscriptionStore.key), isNull);
  });

  test('treats out-of-range values as corrupt', () async {
    final bad = {...sub('a').toJson(), 'intervalMonths': 0};
    await prefs.setString(SubscriptionStore.key, '[${_json(bad)}]');
    final store = SubscriptionStore(prefs);
    await store.load();
    expect(store.recoveredFromCorruption, isTrue);
    expect(store.items, isEmpty);
  });

  test('keeps an earlier corrupt backup', () async {
    await prefs.setString(SubscriptionStore.key, 'first');
    await SubscriptionStore(prefs).load();
    await prefs.setString(SubscriptionStore.key, 'second');
    await SubscriptionStore(prefs).load();
    final backups = <String?>[
      for (final k in await prefs.getKeys())
        if (k.startsWith(SubscriptionStore.corruptKey))
          await prefs.getString(k),
    ];
    expect(backups, unorderedEquals(['first', 'second']));
  });

  test('treats wrong shape as corrupt', () async {
    await prefs.setString(SubscriptionStore.key, '[{"id":1}]');
    final store = SubscriptionStore(prefs);
    await store.load();
    expect(store.recoveredFromCorruption, isTrue);
  });
  group('cloud sync', () {
    final jan = DateTime.utc(2026, 1, 1);
    final feb = DateTime.utc(2026, 2, 1);

    Future<SubscriptionStore> seeded(
      List<Subscription> items, {
      FakeCloudSync? sync,
      Future<void> Function(List<Subscription>)? onChanged,
    }) async {
      await prefs.setString(
        SubscriptionStore.key,
        jsonEncode([for (final e in items) e.toJson()]),
      );
      final store = SubscriptionStore(
        prefs,
        sync: sync ?? const NoopCloudSync(),
        onChanged: onChanged,
      );
      await store.load();
      return store;
    }

    test('upsert and delete forward to sync', () async {
      final sync = FakeCloudSync();
      final store = SubscriptionStore(
        prefs,
        sync: sync,
        now: () => DateTime.utc(2026, 12, 6),
      );
      await store.load();
      await store.upsert(sub('a'));
      await store.delete('a');
      expect(sync.saved.single.id, 'a');
      expect(sync.saved.single.updatedAt, DateTime.utc(2026, 12, 6));
      expect(sync.deleted, ['a']);
    });

    test('a failed notification reschedule still forwards the stored change to sync', () async {
      final sync = FakeCloudSync();
      var failing = false;
      final store = await seeded(
        [sub('b', at: jan)],
        sync: sync,
        onChanged: (_) async {
          if (failing) throw StateError('exact alarms not allowed');
        },
      );
      failing = true;

      await expectLater(store.upsert(sub('a')), throwsStateError);
      await expectLater(store.delete('b'), throwsStateError);

      expect(sync.saved.map((e) => e.id), ['a']);
      expect(sync.deleted, ['b']);
      final reloaded = SubscriptionStore(prefs);
      await reloaded.load();
      expect(reloaded.items.map((e) => e.id), ['a']);
    });

    test('startSync connects the handler before start', () async {
      final sync = FakeCloudSync();
      final store = await seeded([sub('a', at: jan)], sync: sync);
      await store.startSync();
      expect(sync.events, ['handler', 'start:1']);
      await sync.handler!([_subJson(sub('b', at: feb))], []);
      expect(store.items.map((e) => e.id), ['a', 'b']);
    });

    test('applyRemote adopts newer upserts', () async {
      final store = await seeded([sub('a', at: jan)]);
      await store.applyRemote([_subJson(sub('a', amount: 999, at: feb))], []);
      expect(store.items.single.amountYen, 999);
      final reloaded = SubscriptionStore(prefs);
      await reloaded.load();
      expect(reloaded.items.single.amountYen, 999);
    });

    test('applyRemote adds unknown ids', () async {
      final store = await seeded([sub('a', at: jan)]);
      await store.applyRemote([_subJson(sub('b', at: jan))], []);
      expect(store.items.map((e) => e.id), ['a', 'b']);
    });

    test('applyRemote ignores older upserts', () async {
      final store = await seeded([sub('a', amount: 200, at: feb)]);
      var calls = 0;
      store.addListener(() => calls++);
      await store.applyRemote([_subJson(sub('a', amount: 999, at: jan))], []);
      expect(store.items.single.amountYen, 200);
      expect(calls, 0);
    });

    test('applyRemote takes the server copy on the same updatedAt, as the native side does', () async {
      final store = await seeded([sub('a', amount: 200, at: feb)]);
      await store.applyRemote([_subJson(sub('a', amount: 999, at: feb))], []);
      expect(store.items.single.amountYen, 999);
    });

    test('applyRemote removes deleted ids', () async {
      final store = await seeded([sub('a', at: jan), sub('b', at: jan)]);
      await store.applyRemote([], ['a']);
      expect(store.items.map((e) => e.id), ['b']);
      final reloaded = SubscriptionStore(prefs);
      await reloaded.load();
      expect(reloaded.items.map((e) => e.id), ['b']);
    });

    test('applyRemote ignores unknown delete', () async {
      var changed = 0;
      final store = await seeded([
        sub('a', at: jan),
      ], onChanged: (_) async => changed++);
      final before = await prefs.getString(SubscriptionStore.key);
      changed = 0;
      await store.applyRemote([], ['zzz']);
      expect(changed, 0);
      expect(await prefs.getString(SubscriptionStore.key), before);
    });

    test('applyRemote skips invalid json', () async {
      final logs = <String?>[];
      final original = debugPrint;
      debugPrint = (message, {wrapWidth}) => logs.add(message);
      addTearDown(() => debugPrint = original);
      final store = await seeded([]);
      final badDate = {...sub('x', at: jan).toJson(), 'updatedAt': 'abc'};
      final badType = {...sub('y', at: jan).toJson(), 'updatedAt': 5};
      await store.applyRemote([
        '{bad',
        _json(badDate),
        _json(badType),
        _subJson(sub('ok', at: jan)),
      ], []);
      expect(store.items.map((e) => e.id), ['ok']);
      expect(store.recoveredFromCorruption, isFalse);
      expect(logs, hasLength(3));
    });

    test('applyRemote does not echo to sync', () async {
      final sync = FakeCloudSync();
      final store = await seeded([sub('a', at: jan)], sync: sync);
      await store.applyRemote([_subJson(sub('a', amount: 5, at: feb))], ['a']);
      await store.applyRemote([_subJson(sub('b', at: feb))], []);
      expect(sync.saved, isEmpty);
      expect(sync.deleted, isEmpty);
    });

    test('applyRemote reschedules notifications', () async {
      final calls = <List<String>>[];
      final store = await seeded([
        sub('a', at: jan),
      ], onChanged: (items) async => calls.add([for (final e in items) e.id]));
      calls.clear();
      await store.applyRemote([_subJson(sub('b', at: feb))], []);
      expect(calls, [
        ['a', 'b'],
      ]);
    });

    test('sync failure does not block local save', () async {
      final store = SubscriptionStore(
        prefs,
        sync: FakeCloudSync(throwOnCall: true),
      );
      await store.load();
      await store.upsert(sub('a'));
      await store.delete('zzz');
      final reloaded = SubscriptionStore(prefs);
      await reloaded.load();
      expect(reloaded.items.single.id, 'a');
    });

    test('upsert replaces updatedAt of an existing item', () async {
      var t = DateTime.utc(2026, 1, 1);
      final store = SubscriptionStore(prefs, now: () => t);
      await store.load();
      await store.upsert(sub('a'));
      t = DateTime.utc(2026, 2, 1);
      await store.upsert(sub('a'));
      expect(store.items.single.updatedAt, DateTime.utc(2026, 2, 1));
    });
  });
}
