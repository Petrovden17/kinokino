import 'dart:io';
import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:install_plugin_v3/install_plugin_v3.dart';
import 'app_update_service.dart';

class BetaReleaseService {
  BetaReleaseService() : _dio = Dio(BaseOptions(
    baseUrl: 'https://api.github.com/repos/Petrovden17/kinokino',
    connectTimeout: const Duration(seconds: 15),
    receiveTimeout: const Duration(minutes: 5),
    headers: const {
      'Accept': 'application/vnd.github+json',
      'X-GitHub-Api-Version': '2022-11-28',
      'User-Agent': 'KinoKino-App',
    },
  ));

  final Dio _dio;
  static const bool _isTvBuild = bool.fromEnvironment('KINO_TV_BUILD', defaultValue: false);

  String? get _assetName {
    if (Platform.isWindows) return 'KinoKino-Beta-Windows-x64.zip';
    if (Platform.isAndroid) {
      return _isTvBuild ? 'KinoKino-Beta-Android-TV.apk' : 'KinoKino-Beta-Android.apk';
    }
    return null;
  }

  Future<Map<String, dynamic>?> latest() async {
    final expectedAsset = _assetName;
    if (expectedAsset == null) return null;
    final response = await _dio.get('/releases', queryParameters: {'per_page': 100});
    final releases = response.data as List? ?? const [];
    for (final value in releases) {
      if (value is! Map || value['prerelease'] != true || value['draft'] == true) continue;
      final release = Map<String, dynamic>.from(value);
      final assets = (release['assets'] as List? ?? const []).whereType<Map>();
      for (final valueAsset in assets) {
        final asset = Map<String, dynamic>.from(valueAsset);
        if (asset['name'] == expectedAsset && (asset['browser_download_url'] ?? '').toString().isNotEmpty) {
          release['beta_asset'] = asset;
          return release;
        }
      }
    }
    return null;
  }

  Future<void> downloadAndInstall(Map<String, dynamic> release) async {
    final asset = release['beta_asset'];
    final url = asset is Map ? (asset['browser_download_url'] ?? '').toString() : '';
    final tag = (release['tag_name'] ?? '').toString();
    if (url.isEmpty || tag.isEmpty) throw StateError('Для этой платформы нет опубликованной бета-сборки.');

    if (Platform.isWindows) {
      await AppUpdateService().downloadAndInstall(AppUpdateInfo(
        tag: tag,
        downloadUrl: url,
        notes: (release['body'] ?? '').toString(),
      ));
      return;
    }
    if (!Platform.isAndroid) throw UnsupportedError('Бета-обновления не поддерживаются на этой платформе.');

    final directory = await getTemporaryDirectory();
    final apkPath = '${directory.path}/kinokino-beta-update.apk';
    await _dio.download(url, apkPath, options: Options(headers: const {'Accept': 'application/octet-stream'}));
    final result = await InstallPlugin.install(apkPath);
    if (result is Map && result['isSuccess'] != true) {
      throw StateError((result['errorMessage'] ?? 'Системный установщик Android не запустился').toString());
    }
  }
}
