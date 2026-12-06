import 'dart:convert';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:my_subs/cloud_sync.dart';
import 'package:my_subs/store.dart';
import 'package:my_subs/subscription.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('my_subs/cloud_sync');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];

  Subscription sub(String id) => Subscription(
    id: id,
    name: id,
    category: Category.other,
    amountYen: 100,
    intervalMonths: 1,
    firstBillingDate: DateTime(2026, 1, 1),
    updatedAt: DateTime.utc(2026, 12, 6, 1),
  );

  setUp(() {
    calls.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('save sends id, json and updatedAt millis', () async {
    final s = sub('a');
    await MethodChannelCloudSync().save(s);
    expect(calls.single.method, 'save');
    final args = calls.single.arguments as Map<Object?, Object?>;
    expect(args.keys, unorderedEquals(['id', 'json', 'updatedAt']));
    expect(args['id'], 'a');
    expect(
      args['updatedAt'],
      DateTime.utc(2026, 12, 6, 1).millisecondsSinceEpoch,
    );
    expect(Subscription.fromJson(_decode(args['json']! as String)).id, 'a');
  });

  test('delete sends the id', () async {
    await MethodChannelCloudSync().delete('a');
    expect(calls.single.method, 'delete');
    expect(calls.single.arguments, {'id': 'a'});
  });

  test('start sends every subscription as id, json and updatedAt', () async {
    await MethodChannelCloudSync().start([sub('a'), sub('b')]);
    expect(calls.single.method, 'start');
    final all =
        (calls.single.arguments as Map<Object?, Object?>)['all']!
            as List<Object?>;
    expect(all, hasLength(2));
    final first = all.first! as Map<Object?, Object?>;
    expect(first.keys, unorderedEquals(['id', 'json', 'updatedAt']));
    expect(first['id'], 'a');
    expect(
      first['updatedAt'],
      DateTime.utc(2026, 12, 6, 1).millisecondsSinceEpoch,
    );
    expect((all.last! as Map<Object?, Object?>)['id'], 'b');
  });

  test(
    'remoteChanges invokes handler and replies after it completes',
    () async {
      final sync = MethodChannelCloudSync();
      final order = <String>[];
      List<String>? upserts;
      List<String>? deletes;
      sync.onRemoteChanges = (u, d) async {
        upserts = u;
        deletes = d;
        await Future<void>.delayed(const Duration(milliseconds: 10));
        order.add('handler done');
      };
      final reply = await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(
          const MethodCall('remoteChanges', {
            'upserts': ['u1'],
            'deletes': ['d1'],
          }),
        ),
        (_) {},
      );
      order.add('reply');
      expect(channel.codec.decodeEnvelope(reply!), isNull);
      expect(order, ['handler done', 'reply']);
      expect(upserts, ['u1']);
      expect(deletes, ['d1']);
    },
  );

  test(
    'remote changes reach the store without echoing over the channel',
    () async {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      final store = SubscriptionStore(
        SharedPreferencesAsync(),
        sync: MethodChannelCloudSync(),
      );
      await store.load();
      await store.startSync();
      calls.clear();
      final remote = sub('r');
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(
          MethodCall('remoteChanges', {
            'upserts': [jsonEncode(remote.toJson())],
            'deletes': <String>[],
          }),
        ),
        (_) {},
      );
      expect(store.items.map((e) => e.id), ['r']);
      expect(calls, isEmpty);
    },
  );

  test('remoteChanges without a handler replies without error', () async {
    MethodChannelCloudSync();
    ByteData? reply;
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(
        const MethodCall('remoteChanges', {'upserts': [], 'deletes': []}),
      ),
      (r) => reply = r,
    );
    expect(() => channel.codec.decodeEnvelope(reply!), returnsNormally);
  });

  test('NoopCloudSync does nothing and never throws', () async {
    const sync = NoopCloudSync();
    await sync.start([sub('a')]);
    await sync.save(sub('a'));
    await sync.delete('a');
    sync.onRemoteChanges = (_, _) async {};
    expect(calls, isEmpty);
  });

  test('cloudSyncForPlatform returns Noop off iOS', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    expect(cloudSyncForPlatform(), isA<NoopCloudSync>());
  });

  test('cloudSyncForPlatform returns the channel sync on iOS', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    expect(cloudSyncForPlatform(), isA<MethodChannelCloudSync>());
  });
}

Map<String, Object?> _decode(String s) => jsonDecode(s) as Map<String, Object?>;
