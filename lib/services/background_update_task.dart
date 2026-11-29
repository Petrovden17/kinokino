import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Runs in the WorkManager isolate. It deliberately does not download or
/// install APKs: Android requires the user to confirm package installation.
class BackgroundUpdateTask {
  static const _settingsKey = 'kinokino_settings_v1';
  static const _lastCheckKey = 'kinokino_background_last_update_check';
  static const _releasesApi =
      'https://api.github.com/repos/Petrovden17/kinokino/releases?per_page=30';
  static const _currentBuild = int.fromEnvironment('APP_BUILD', defaultValue: 8);

  static Future<bool> run() async {
    final prefs = await SharedPreferences.getInstance();
    final rawSettings = prefs.getString(_settingsKey);
    final settings = rawSettings == null
        ? <String, dynamic>{}
        : (jsonDecode(rawSettings) as Map<String, dynamic>);

    if (settings['autoUpdatesEnabled'] == false) return true;

    final intervalHours = ((settings['updateIntervalHours'] as num?)?.toInt() ?? 24).clamp(1, 24 * 30).toInt();
    final lastCheck = prefs.getInt(_lastCheckKey);
    final now = DateTime.now().millisecondsSinceEpoch;
    if (lastCheck != null &&
        now - lastCheck < Duration(hours: intervalHours).inMilliseconds) {
      return true;
    }

    final response = await Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 30),
      headers: const {'Accept': 'application/vnd.github+json'},
    )).get(_releasesApi);

    if (response.data is! List) {
      throw const FormatException('Invalid GitHub releases response');
    }

    Map<String, dynamic>? latest;
    var latestBuild = -1;
    final tagPattern = RegExp(r'^build-(\d+)$');
    for (final item in (response.data as List)) {
      if (item is! Map || item['draft'] == true) continue;
      final tag = (item['tag_name'] ?? '').toString();
      final match = tagPattern.firstMatch(tag);
      final build = int.tryParse(match?.group(1) ?? '');
      if (build != null && build > latestBuild) {
        latestBuild = build;
        latest = Map<String, dynamic>.from(item);
      }
    }

    await prefs.setInt(_lastCheckKey, now);
    if (latest == null || latestBuild <= _currentBuild) return true;

    final assets = latest['assets'] as List? ?? const [];
    final hasApk = assets.whereType<Map>().any(
      (asset) => asset['name'] == 'app-release.apk' &&
          asset['browser_download_url'] != null,
    );
    if (!hasApk) return true;

    // Notifications are optional. A denied Android permission must not make
    // the background worker fail or affect normal application operation.
    if (settings['notificationsEnabled'] == false) return true;

    final notifications = FlutterLocalNotificationsPlugin();
    await notifications.initialize(
      const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      ),
    );
    const details = NotificationDetails(
      android: AndroidNotificationDetails(
        'kinokino_updates',
        'Обновления KinoKino',
        channelDescription: 'Уведомления о новых версиях приложения',
        importance: Importance.defaultImportance,
        priority: Priority.defaultPriority,
        category: AndroidNotificationCategory.status,
      ),
    );
    final tag = (latest['tag_name'] ?? 'новая версия').toString();
    await notifications.show(
      7319,
      'Доступно обновление KinoKino',
      'Найдена $tag. Открой приложение, чтобы скачать и установить обновление.',
      details,
      payload: tag,
    );
    return true;
  }
}
