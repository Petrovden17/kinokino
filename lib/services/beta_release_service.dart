import 'dart:io';
import 'package:dio/dio.dart';
import 'app_update_service.dart';

class BetaReleaseService {
  BetaReleaseService() : _dio = Dio(BaseOptions(
    baseUrl: 'https://api.github.com/repos/Petrovden17/kinokino',
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 20),
    headers: const {
      'Accept': 'application/vnd.github+json',
      'X-GitHub-Api-Version': '2022-11-28',
      'User-Agent': 'KinoKino-App',
      'Cache-Control': 'no-cache',
    },
  ));

  final Dio _dio;

  /// Returns every published beta release that has an installable package
  /// for this platform, newest first. Older entries allow Windows rollback.
  Future<List<Map<String, dynamic>>> availableReleases() async {
    final isAndroid = Platform.isAndroid;
    if (!isAndroid && !Platform.isWindows) {
      throw UnsupportedError('Бета-версии недоступны на этой платформе.');
    }
    final tagPattern = isAndroid
        ? RegExp(r'^build-(\d+)$')
        : RegExp(r'^beta-(\d+)$');
    final assetName = isAndroid
        ? 'app-release.apk'
        : 'KinoKino-Beta-Windows-x64.zip';
    // Draft releases can occupy the first page because GitHub orders by creation
    // date, not publication date. Read all pages so newer published betas are
    // not hidden behind old draft releases.
    final rawReleases = <dynamic>[];
    for (var page = 1; page <= 5; page++) {
      final response = await _dio.get(
        '/releases',
        queryParameters: {'per_page': 100, 'page': page},
      );
      if (response.data is! List) {
        throw const FormatException('GitHub вернул некорректный список релизов.');
      }
      final batch = response.data as List;
      rawReleases.addAll(batch);
      if (batch.length < 100) break;
    }

    final releases = <Map<String, dynamic>>[];
    for (final value in rawReleases) {
      if (value is! Map || value['draft'] == true || value['prerelease'] != true) {
        continue;
      }
      final release = Map<String, dynamic>.from(value);
      final tag = (release['tag_name'] ?? '').toString();
      final match = tagPattern.firstMatch(tag);
      final build = int.tryParse(match?.group(1) ?? '');
      if (build == null) continue;

      final assets = (release['assets'] as List? ?? const [])
          .whereType<Map>()
          .map((asset) => Map<String, dynamic>.from(asset));
      Map<String, dynamic>? matchingAsset;
      for (final asset in assets) {
        if (asset['name'] == assetName &&
            asset['browser_download_url'] != null) {
          matchingAsset = asset;
          break;
        }
      }
      if (matchingAsset == null) continue;
      release['beta_asset'] = matchingAsset;
      release['build_number'] = build;
      releases.add(release);
    }
    releases.sort((a, b) =>
        (b['build_number'] as int).compareTo(a['build_number'] as int));
    return releases;
  }

  /// Compatibility helper for callers that only need a newer beta.
  Future<Map<String, dynamic>?> latest({int? installedBuild}) async {
    final currentBuild = installedBuild ?? AppUpdateService.currentBuild;
    final releases = await availableReleases();
    for (final release in releases) {
      if ((release['build_number'] as int) > currentBuild) return release;
    }
    return null;
  }
}
