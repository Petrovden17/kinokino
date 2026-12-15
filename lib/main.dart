import 'dart:async';
import 'dart:convert';
import 'dart:ui' show DartPluginRegistrant;
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:window_manager/window_manager.dart';
import 'package:workmanager/workmanager.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'services/background_update_task.dart';
import 'app.dart';
import 'services/secure_auth_local_storage.dart';

const String _backgroundUpdateTaskName = 'kinokino.backgroundUpdateCheck';

@pragma('vm:entry-point')
void _backgroundCallbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    DartPluginRegistrant.ensureInitialized();
    try {
      return await BackgroundUpdateTask.run();
    } catch (_) {
      return false;
    }
  });
}

Future<void> _initializeAndroidBackgroundTasks() async {
  try {
    final notifications = FlutterLocalNotificationsPlugin();
    await notifications.initialize(
      const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      ),
    );
    final prefs = await SharedPreferences.getInstance();
    final settingsJson = prefs.getString('kinokino_settings_v1');
    var settings = <String, dynamic>{};
    if (settingsJson != null) {
      try {
        final decoded = jsonDecode(settingsJson);
        if (decoded is Map) {
          settings = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {
        // A damaged settings cache must never prevent Android from starting.
      }
    }
    if (settings['notificationsEnabled'] != false &&
        prefs.getBool('kinokino_notification_permission_requested') != true) {
      await notifications
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
          ?.requestNotificationsPermission();
      await prefs.setBool('kinokino_notification_permission_requested', true);
    }

    await Workmanager().initialize(
      _backgroundCallbackDispatcher,
      isInDebugMode: false,
    );
    await Workmanager().registerPeriodicTask(
      'kinokino-periodic-update-check',
      _backgroundUpdateTaskName,
      frequency: const Duration(minutes: 15),
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
    );
  } catch (_) {
    // Background update scheduling and notification permission must not block app UI.
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Supabase.initialize(
    url: 'https://rsubtcrfnpqijpwjcbyc.supabase.co',
    publishableKey: 'sb_publishable_A9NQcq9Umjv5yjcYyIWEZQ_5CKetTKu',
    authOptions: FlutterAuthClientOptions(
      localStorage: SecureAuthLocalStorage(),
    ),
  );
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
    await windowManager.ensureInitialized();
    await windowManager.setFullScreen(false);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }
  runApp(const KinoKinoApp());
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    unawaited(_initializeAndroidBackgroundTasks());
  }
}
