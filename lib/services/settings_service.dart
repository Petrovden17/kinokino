import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/app_settings.dart';

class SettingsService extends ChangeNotifier {
  static const _key = 'kinokino_settings_v1';
  static const _lastUpdateCheckKey = 'kinokino_last_update_check';
  AppSettings _settings = const AppSettings();
  AppSettings get settings => _settings;

  Future<DateTime?> lastUpdateCheck() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final value = prefs.getInt(_lastUpdateCheckKey);
      return value == null ? null : DateTime.fromMillisecondsSinceEpoch(value);
    } catch (_) {
      return null;
    }
  }

  Future<void> markUpdateCheck() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_lastUpdateCheckKey, DateTime.now().millisecondsSinceEpoch);
    } catch (_) {
      // Update scheduling is optional and must never block the app.
    }
  }

  Future<bool> isUpdateCheckDue(int intervalHours) async {
    final last = await lastUpdateCheck();
    return last == null || DateTime.now().difference(last) >= Duration(hours: intervalHours.clamp(1, 720).toInt());
  }

  Future<void> initialize() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == null || raw.isEmpty) return;
      try {
        final decoded = jsonDecode(raw);
        if (decoded is! Map) throw const FormatException('Settings must be a JSON object');
        final parsed = AppSettings.fromJson(Map<String, dynamic>.from(decoded));
        _settings = parsed.copyWith(
          language: const ['ru', 'en', 'de'].contains(parsed.language) ? parsed.language : 'ru',
          defaultPlaybackSpeed: parsed.defaultPlaybackSpeed.isFinite
              ? parsed.defaultPlaybackSpeed.clamp(0.25, 3.0).toDouble() : 1.0,
          updateIntervalHours: parsed.updateIntervalHours.clamp(1, 720).toInt(),
          animationSpeed: parsed.animationSpeed.isFinite
              ? parsed.animationSpeed.clamp(0.25, 3.0).toDouble() : 1.0,
          maxChildRating: parsed.maxChildRating.clamp(0, 21).toInt(),
        );
      } catch (_) {
        // Remove only the invalid settings entry; keep auth, consent and user data.
        await prefs.remove(_key);
        _settings = const AppSettings();
      }
    } catch (_) {
      _settings = const AppSettings();
    }
  }

  Future<void> update(AppSettings value) async {
    _settings = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, jsonEncode(value.toJson()));
    } catch (_) {
      // In-memory settings remain active if Android storage is temporarily unavailable.
    }
    notifyListeners();
  }
}
