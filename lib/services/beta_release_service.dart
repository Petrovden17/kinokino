import 'dart:io';
import 'package:dio/dio.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class BetaReleaseService {
  static const String _endpoint =
      'https://rsubtcrfnpqijpwjcbyc.supabase.co/functions/v1/beta-storage';
  static const String _publishableKey =
      'sb_publishable_A9NQcq9Umjv5yjcYyIWEZQ_5CKetTKu';

  final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 15),
    receiveTimeout: const Duration(seconds: 30),
  ));

  String get _platform {
    if (Platform.isWindows) return 'windows';
    if (Platform.isAndroid) return 'android';
    return 'android-tv';
  }

  Future<Map<String, dynamic>?> latest() async {
    final token = Supabase.instance.client.auth.currentSession?.accessToken;
    if (token == null || token.isEmpty) return null;
    final response = await _dio.get(
      _endpoint,
      queryParameters: {'platform': _platform},
      options: Options(headers: {
        'apikey': _publishableKey,
        'Authorization': 'Bearer $token',
        'Accept': 'application/json',
      }),
    );
    final data = response.data;
    if (data is! Map) return null;
    final latest = data['latest'];
    if (latest is! Map) return null;
    final build = int.tryParse((latest['build'] ?? '').toString());
    final url = (latest['downloadUrl'] ?? '').toString();
    final filename = (latest['filename'] ?? '').toString();
    final rawParts = latest['parts'];
    final parts = rawParts is List
        ? rawParts
            .whereType<Map>()
            .map((part) => (part['downloadUrl'] ?? '').toString())
            .where((partUrl) => partUrl.isNotEmpty)
            .toList()
        : <String>[];
    if (build == null || (url.isEmpty && parts.isEmpty)) return null;
    final tag = 'beta-$build';
    return {
      'tag_name': tag,
      'name': 'KinoKino Beta $build',
      'body': 'Тестовая сборка KinoKino $build.',
      'beta_asset': {
        'name': filename,
        'browser_download_url': url,
        'parts': parts,
      },
    };
  }
}
