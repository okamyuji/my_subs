import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:my_subs/store.dart';
import 'package:my_subs/subscription.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// Slow writes open the window in which a remote change and a local save overlap.
final class SlowPrefs extends InMemorySharedPreferencesAsync {
  SlowPrefs() : super.empty();

  @override
  Future<bool> setString(
    String key,
    String value,
    SharedPreferencesOptions options,
  ) async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    return super.setString(key, value, options);
  }
}

/// The first write fails, as a full disk would; later writes succeed.
final class FailOncePrefs extends InMemorySharedPreferencesAsync {
  FailOncePrefs() : super.empty();
  var _failed = false;

  @override
  Future<bool> setString(
    String key,
    String value,
    SharedPreferencesOptions options,
  ) async {
    if (!_failed) {
      _failed = true;
      throw StateError('disk full');
    }
    return super.setString(key, value, options);
  }
}

Subscription sub(String id, {int amount = 100, DateTime? at}) => Subscription(
  id: id,
  name: id,
  category: Category.other,
  amountYen: amount,
  intervalMonths: 1,
  firstBillingDate: DateTime(2026, 1, 1),
  updatedAt: at,
);

Future<List<Object?>> storedIds(SharedPreferencesAsync prefs) async {
  final raw = await prefs.getString(SubscriptionStore.key);
  return [for (final e in jsonDecode(raw!) as List) (e as Map)['id']];
}

void main() {
  late SharedPreferencesAsync prefs;
  late SubscriptionStore store;

  setUp(() async {
    SharedPreferencesAsyncPlatform.instance = SlowPrefs();
    prefs = SharedPreferencesAsync();
    store = SubscriptionStore(prefs);
    await store.load();
  });

  final remoteB = jsonEncode(sub('remote-b', at: DateTime.utc(2026)).toJson());

  test(
    'a remote change arriving while a local save is written keeps both',
    () async {
      await Future.wait([
        store.upsert(sub('local-a')),
        store.applyRemote([remoteB], []),
      ]);

      expect(
        store.items.map((e) => e.id),
        unorderedEquals(['local-a', 'remote-b']),
      );
      expect(await storedIds(prefs), unorderedEquals(['local-a', 'remote-b']));
    },
  );

  test(
    'a local save made while a remote change is written keeps both',
    () async {
      await Future.wait([
        store.applyRemote([remoteB], []),
        store.upsert(sub('local-a')),
      ]);

      expect(
        store.items.map((e) => e.id),
        unorderedEquals(['local-a', 'remote-b']),
      );
      expect(await storedIds(prefs), unorderedEquals(['local-a', 'remote-b']));
    },
  );

  test('a failed save does not stop later saves', () async {
    SharedPreferencesAsyncPlatform.instance = FailOncePrefs();
    final failing = SharedPreferencesAsync();
    final s = SubscriptionStore(failing);
    await s.load();

    await expectLater(s.upsert(sub('a')), throwsStateError);
    await s.upsert(sub('b'));
    await s.applyRemote([remoteB], []);

    expect(await storedIds(failing), unorderedEquals(['b', 'remote-b']));
  });
}
