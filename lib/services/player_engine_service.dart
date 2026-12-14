import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'internet_archive_service.dart';

/// Local, privacy-preserving diagnostics for source discovery and playback.
///
/// URLs, query strings, cookies, authorization headers and tokens are never
/// persisted. Only provider IDs, timings and coarse failure categories are kept.
class PlayerEngineEvent {
  const PlayerEngineEvent({
    required this.providerId,
    required this.stage,
    required this.success,
    required this.elapsedMs,
    this.failureCode,
    this.message,
    required this.createdAt,
  });

  final String providerId;
  final String stage;
  final bool success;
  final int elapsedMs;
  final String? failureCode;
  final String? message;
  final DateTime createdAt;

  Map<String, dynamic> toJson() => {
        'providerId': providerId,
        'stage': stage,
        'success': success,
        'elapsedMs': elapsedMs,
        if (failureCode != null) 'failureCode': failureCode,
        if (message != null) 'message': message,
        'createdAt': createdAt.toUtc().toIso8601String(),
      };

  factory PlayerEngineEvent.fromJson(Map<String, dynamic> json) {
    return PlayerEngineEvent(
      providerId: json['providerId']?.toString() ?? 'unknown',
      stage: json['stage']?.toString() ?? 'unknown',
      success: json['success'] == true,
      elapsedMs: (json['elapsedMs'] as num?)?.toInt() ?? 0,
      failureCode: json['failureCode']?.toString(),
      message: json['message']?.toString(),
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}

/// Runs independent, already-authorized source resolvers concurrently and
/// returns successful candidates in the caller's declared priority order.
class PlayerEngineService {
  static const _eventsKey = 'kinokino_player_engine_events_v1';
  static const _maxEvents = 80;

  Future<List<ArchiveVideo>> discoverLicensedSources({
    required Map<String, Future<ArchiveVideo?> Function()> providers,
    Duration providerTimeout = const Duration(seconds: 35),
  }) async {
    final orderedProviders = providers.entries.toList();
    final results = await Future.wait<ArchiveVideo?>(
      orderedProviders.map((entry) async {
        final stopwatch = Stopwatch()..start();
        try {
          final source = await entry.value().timeout(providerTimeout);
          stopwatch.stop();
          await record(
            providerId: entry.key,
            stage: 'discovery',
            success: source != null,
            elapsedMs: stopwatch.elapsedMilliseconds,
            failureCode: source == null ? 'not_found' : null,
            message: source == null ? 'Подходящий разрешённый источник не найден.' : null,
          );
          return source;
        } on Exception catch (error) {
          stopwatch.stop();
          await record(
            providerId: entry.key,
            stage: 'discovery',
            success: false,
            elapsedMs: stopwatch.elapsedMilliseconds,
            failureCode: error is FormatException ? 'invalid_data' : 'provider_error',
            message: _safeMessage(error),
          );
          return null;
        } catch (_) {
          stopwatch.stop();
          await record(
            providerId: entry.key,
            stage: 'discovery',
            success: false,
            elapsedMs: stopwatch.elapsedMilliseconds,
            failureCode: 'provider_error',
            message: 'Неизвестная ошибка провайдера.',
          );
          return null;
        }
      }),
    );

    // Future.wait preserves input order, so priority remains deterministic
    // even though the provider requests ran concurrently.
    return results.whereType<ArchiveVideo>().toList(growable: false);
  }

  Future<void> record({
    required String providerId,
    required String stage,
    required bool success,
    required int elapsedMs,
    String? failureCode,
    String? message,
  }) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final raw = preferences.getStringList(_eventsKey) ?? const <String>[];
      final events = raw
          .map((value) {
            try {
              final decoded = jsonDecode(value);
              return decoded is Map
                  ? PlayerEngineEvent.fromJson(Map<String, dynamic>.from(decoded))
                  : null;
            } catch (_) {
              return null;
            }
          })
          .whereType<PlayerEngineEvent>()
          .toList();
      events.add(PlayerEngineEvent(
        providerId: providerId,
        stage: stage,
        success: success,
        elapsedMs: elapsedMs,
        failureCode: failureCode,
        message: message == null ? null : _safeMessageText(message),
        createdAt: DateTime.now(),
      ));
      final trimmed = events.length > _maxEvents
          ? events.sublist(events.length - _maxEvents)
          : events;
      await preferences.setStringList(
        _eventsKey,
        trimmed.map((event) => jsonEncode(event.toJson())).toList(),
      );
    } catch (_) {
      // Diagnostics must never prevent playback.
    }
  }

  Future<List<PlayerEngineEvent>> recentEvents() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      return (preferences.getStringList(_eventsKey) ?? const <String>[])
          .map((value) {
            try {
              final decoded = jsonDecode(value);
              return decoded is Map
                  ? PlayerEngineEvent.fromJson(Map<String, dynamic>.from(decoded))
                  : null;
            } catch (_) {
              return null;
            }
          })
          .whereType<PlayerEngineEvent>()
          .toList()
          .reversed
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  String _safeMessage(Object error) => _safeMessageText(error.toString());

  String _safeMessageText(String value) {
    // Do not store URLs or request details that may contain session data.
    final withoutUrls = value.replaceAll(
      RegExp(r'https?://\S+', caseSensitive: false),
      '[адрес скрыт]',
    );
    return withoutUrls.length > 180
        ? withoutUrls.substring(0, 180)
        : withoutUrls;
  }
}
