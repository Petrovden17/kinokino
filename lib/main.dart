import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:window_manager/window_manager.dart';
import 'package:workmanager/workmanager.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'services/background_update_task.dart';
import 'app.dart';
import 'services/secure_auth_local_storage.dart';

const String _backgroundUpdateTaskName = 'kinokino.backgroundUpdateCheck';

@pragma('vm:entry-point')
void _backgroundCallbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    try {
      return await BackgroundUpdateTask.run();
    } catch (_) {
      return false;
    }
  });
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    final notifications = FlutterLocalNotificationsPlugin();
    await notifications.initialize(
      const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      ),
    );
    await notifications
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
        ?.requestNotificationsPermission();

    await Workmanager().initialize(
      _backgroundCallbackDispatcher,
      isInDebugMode: false,
    );
    await Workmanager().registerPeriodicTask(
      'kinokino-periodic-update-check',
      _backgroundUpdateTaskName,
      frequency: const Duration(minutes: 15),
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
    );
  }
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
}
