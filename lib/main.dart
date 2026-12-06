import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'cloud_sync.dart';
import 'notification_scheduler.dart';
import 'presets.dart';
import 'store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final scheduler = NotificationScheduler();
  await scheduler.init();
  final sync = cloudSyncForPlatform();
  final store = SubscriptionStore(
    SharedPreferencesAsync(),
    onChanged: scheduler.reschedule,
    sync: sync,
  );
  final presets = await loadPresets(rootBundle);
  await store.load();
  sync.onRemoteChanges = store.applyRemote;
  // A missing or slow native side must not block or crash app launch.
  unawaited(
    sync
        .start(store.items)
        .catchError((Object e) => debugPrint('cloud sync start failed: $e')),
  );
  runApp(
    MySubsApp(
      store: store,
      presets: presets,
      notificationsEnabled: scheduler.enabled,
      notificationsOverLimit: scheduler.overLimit,
      onResume: () async {
        await scheduler.refreshPermission();
        await scheduler.reschedule(store.items);
      },
    ),
  );
  // Not awaited before runApp: the prompt would hold the first frame until
  // the user answers it.
  unawaited(
    scheduler.requestPermission().then(
      (_) => scheduler.reschedule(store.items),
    ),
  );
}
