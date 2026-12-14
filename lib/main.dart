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

  // Android must render a visible startup state before Supabase touches
  // persisted auth storage. A storage/init exception used to happen before
  // runApp(), leaving users with a blank/gray screen and no explanation.
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    runApp(const _AndroidStartupGate());
    return;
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

class _AndroidStartupGate extends StatefulWidget {
  const _AndroidStartupGate();

  @override
  State<_AndroidStartupGate> createState() => _AndroidStartupGateState();
}

class _AndroidStartupGateState extends State<_AndroidStartupGate> {
  Object? _startupError;
  bool _starting = true;

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  Future<void> _initialize() async {
    if (mounted) {
      setState(() {
        _starting = true;
        _startupError = null;
      });
    }
    try {
      // Reuse a client if initialization completed before a recoverable error.
      try {
        Supabase.instance.client;
      } catch (_) {
        await Supabase.initialize(
          url: 'https://rsubtcrfnpqijpwjcbyc.supabase.co',
          publishableKey: 'sb_publishable_A9NQcq9Umjv5yjcYyIWEZQ_5CKetTKu',
          authOptions: FlutterAuthClientOptions(
            localStorage: SecureAuthLocalStorage(),
          ),
        );
      }
      if (!mounted) return;
      runApp(const KinoKinoApp());
      unawaited(_initializeAndroidBackgroundTasks());
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _startupError = error;
        _starting = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true),
      home: Scaffold(
        backgroundColor: const Color(0xFF080B12),
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: _starting
                  ? const Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(),
                        SizedBox(height: 18),
                        Text('Запускаем KinoKino…'),
                      ],
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.warning_amber_rounded,
                            color: Colors.orange, size: 44),
                        const SizedBox(height: 16),
                        const Text(
                          'Не удалось запустить KinoKino',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              fontSize: 20, fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 12),
                        const Text(
                          'Ошибка инициализации сервисов. Проверь подключение к интернету и попробуй ещё раз.',
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 12),
                        SelectableText(
                          _startupError.toString(),
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                              color: Colors.white70, fontSize: 12),
                        ),
                        const SizedBox(height: 20),
                        FilledButton.icon(
                          onPressed: _initialize,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Повторить запуск'),
                        ),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
