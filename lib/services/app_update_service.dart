import 'dart:io';
import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter/services.dart';

class AppUpdateInfo {
  const AppUpdateInfo({required this.tag, required this.downloadUrl, required this.notes});
  final String tag;
  final String downloadUrl;
  final String notes;
}

class AppUpdateService {
  static const int currentBuild = int.fromEnvironment('APP_BUILD', defaultValue: 8);
  static const String releasesApi = 'https://api.github.com/repos/Petrovden17/kinokino/releases?per_page=30';
  final Dio _dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 15), receiveTimeout: const Duration(minutes: 5)));

  Future<AppUpdateInfo?> checkForUpdate() async {
    if (!Platform.isWindows && !Platform.isAndroid) {
      throw UnsupportedError('Проверка обновлений недоступна на этой платформе.');
    }
    final response = await _dio.get(
      releasesApi,
      options: Options(headers: {'Accept': 'application/vnd.github+json'}),
    );
    final data = response.data;
    if (data is! List) throw const FormatException('GitHub вернул некорректный список релизов.');

    final isAndroid = Platform.isAndroid;
    final tagPattern = isAndroid ? RegExp(r'^build-(\d+)$') : RegExp(r'^beta-(\d+)$');
    final assetName = isAndroid ? 'app-release.apk' : 'KinoKino-Beta-Windows-x64.zip';
    Map? latestRelease;
    var latestBuild = -1;
    for (final release in data.whereType<Map>().where((release) => release['draft'] != true)) {
      final tag = (release['tag_name'] ?? '').toString();
      final match = tagPattern.firstMatch(tag);
      final build = int.tryParse(match?.group(1) ?? '');
      if (build != null && build > latestBuild) {
        latestBuild = build;
        latestRelease = release;
      }
    }
    if (latestRelease == null || latestBuild <= currentBuild) return null;

    final tag = (latestRelease['tag_name'] ?? '').toString();
    final assets = latestRelease['assets'] as List? ?? const [];
    for (final asset in assets.whereType<Map>()) {
      if (asset['name'] == assetName && asset['browser_download_url'] != null) {
        return AppUpdateInfo(
          tag: tag,
          downloadUrl: asset['browser_download_url'].toString(),
          notes: (latestRelease['body'] ?? '').toString(),
        );
      }
    }
    throw StateError('Релиз $tag найден, но файл $assetName не опубликован.');
  }

  static const MethodChannel _androidInstaller =
      MethodChannel('kinokino/android_installer');

  Future<String> downloadAndroidApk(
    AppUpdateInfo update, {
    void Function(int received, int total)? onProgress,
  }) async {
    if (!Platform.isAndroid) {
      throw UnsupportedError('Загрузка APK доступна только на Android.');
    }

    // Keep the APK and partial download in persistent app storage. A failed
    // connection or an app being backgrounded must not discard received bytes.
    final support = await getApplicationSupportDirectory();
    final directory = Directory('${support.path}/apk_updates');
    await directory.create(recursive: true);
    final safeTag = update.tag.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final path = '${directory.path}/kinokino-${safeTag}.apk';
    final apk = File(path);
    final partial = File('$path.part');

    Future<bool> isValid(File file) async {
      if (!await file.exists() || await file.length() < 1024 * 1024) return false;
      final handle = await file.open();
      try {
        final signature = await handle.read(4);
        return signature.length == 4 &&
            signature[0] == 0x50 && signature[1] == 0x4b;
      } finally {
        await handle.close();
      }
    }

    if (await isValid(apk)) return path;

    final client = Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 30),
      receiveTimeout: const Duration(minutes: 10),
      sendTimeout: const Duration(seconds: 30),
      followRedirects: true,
      headers: const {
        'Accept': 'application/octet-stream',
        'User-Agent': 'KinoKino-App',
        'Cache-Control': 'no-cache',
      },
    ));

    Object? lastError;
    // Resume using HTTP Range. Retry transient disconnects without deleting
    // the .part file, including the common "connection closed" error.
    for (var attempt = 0; attempt < 6; attempt++) {
      RandomAccessFile? output;
      try {
        var offset = await partial.exists() ? await partial.length() : 0;
        final response = await client.get<ResponseBody>(
          update.downloadUrl,
          options: Options(
            responseType: ResponseType.stream,
            headers: offset > 0 ? {'Range': 'bytes=$offset-'} : const {},
            validateStatus: (status) => status == 200 || status == 206 || status == 416,
          ),
        );

        final status = response.statusCode ?? 0;
        if (status == 416) {
          if (await isValid(partial)) {
            if (await apk.exists()) await apk.delete();
            return (await partial.rename(path)).path;
          }
          await partial.delete().catchError((_) => partial);
          lastError = StateError('Сервер отклонил продолжение загрузки. Начинаем заново.');
          continue;
        }

        // Some CDN endpoints ignore Range and return the whole file (200).
        // In that case restart from byte zero rather than corrupting the APK.
        if (offset > 0 && status == 200) {
          await response.data!.stream.drain<void>();
          await partial.delete().catchError((_) => partial);
          offset = 0;
          lastError = StateError('Сервер начал загрузку заново.');
          continue;
        }

        final contentLength = int.tryParse(
          response.headers.value(Headers.contentLengthHeader) ?? '',
        ) ?? -1;
        final total = contentLength > 0 ? offset + contentLength : -1;
        output = await partial.open(mode: offset > 0 ? FileMode.append : FileMode.write);
        var received = offset;
        onProgress?.call(received, total);

        await for (final chunk in response.data!.stream) {
          await output.writeFrom(chunk);
          received += chunk.length;
          onProgress?.call(received, total);
        }
        await output.flush();
        await output.close();
        output = null;

        if (!await isValid(partial)) {
          throw StateError('Загрузка завершилась неполностью. Сохранили полученные данные для продолжения.');
        }
        if (await apk.exists()) await apk.delete();
        return (await partial.rename(path)).path;
      } catch (error) {
        lastError = error;
        try {
          await output?.close();
        } catch (_) {}
        if (attempt < 5) {
          await Future<void>.delayed(Duration(seconds: 2 * (attempt + 1)));
        }
      }
    }

    // Leave the partial file in place. The next attempt can continue from
    // its current length instead of downloading the APK from the beginning.
    throw StateError(
      'Соединение прервалось. Полученная часть APK сохранена; повторная попытка продолжит загрузку. Подробности: ${lastError is DioException ? lastError.message : lastError}',
    );
  }

  Future<bool> installAndroidApk(String path) async {
    if (!Platform.isAndroid) {
      throw UnsupportedError('Установка APK доступна только на Android.');
    }
    return await _androidInstaller.invokeMethod<bool>(
          'installApk',
          {'path': path},
        ) ??
        false;
  }

  Future<void> downloadAndInstall(AppUpdateInfo update) async {
    if (!Platform.isWindows) throw UnsupportedError('Автообновление доступно только в Windows.');
    final executable = Platform.resolvedExecutable;
    final installDir = File(executable).parent.path;
    final temp = await getTemporaryDirectory();
    final zipPath = temp.path + r'\\KinoKino-update.zip';
    final scriptPath = temp.path + r'\\kinokino-update.ps1';
    await _dio.download(update.downloadUrl, zipPath, options: Options(headers: {'Accept': 'application/octet-stream'}));
    final script = File(scriptPath);
    await script.writeAsString(r'''
param([string]$Archive, [string]$InstallDir, [string]$Exe, [int]$ParentPid)
$ErrorActionPreference = 'Stop'
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  $q = [char]34
  $argsLine = '-NoProfile -ExecutionPolicy Bypass -File ' + $q + $PSCommandPath + $q + ' -Archive ' + $q + $Archive + $q + ' -InstallDir ' + $q + $InstallDir + $q + ' -Exe ' + $q + $Exe + $q + ' -ParentPid ' + $ParentPid
  Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $argsLine
  exit 0
}
$stage = Join-Path $env:TEMP ("KinoKino-stage-" + [guid]::NewGuid().ToString("N"))
$backup = Join-Path $env:TEMP ("KinoKino-backup-" + [guid]::NewGuid().ToString("N"))
$installStarted = $false
try {
  New-Item -ItemType Directory -Path $stage -Force | Out-Null
  New-Item -ItemType Directory -Path $backup -Force | Out-Null
  Expand-Archive -LiteralPath $Archive -DestinationPath $stage -Force
  $exeName = [IO.Path]::GetFileName($Exe)
  $newExe = Get-ChildItem -LiteralPath $stage -Filter $exeName -Recurse -File | Select-Object -First 1
  if ($null -eq $newExe) { throw "В архиве отсутствует $exeName" }
  $sourceDir = $newExe.Directory.FullName
  if (-not (Test-Path -LiteralPath $InstallDir)) { throw "Папка приложения не найдена: $InstallDir" }
  if (Get-Process -Id $ParentPid -ErrorAction SilentlyContinue) {
    try { Wait-Process -Id $ParentPid -Timeout 90 -ErrorAction Stop }
    catch { if (Get-Process -Id $ParentPid -ErrorAction SilentlyContinue) { throw "KinoKino не завершилось перед установкой. Обновление отменено." } }
  }
  Copy-Item -Path (Join-Path $InstallDir '*') -Destination $backup -Recurse -Force
  try {
    Copy-Item -Path (Join-Path $sourceDir '*') -Destination $InstallDir -Recurse -Force
    if (-not (Test-Path -LiteralPath (Join-Path $InstallDir $exeName))) { throw "После копирования не найден исполняемый файл $exeName" }
  } catch {
    Get-ChildItem -LiteralPath $InstallDir -Force | Remove-Item -Recurse -Force
    Copy-Item -Path (Join-Path $backup '*') -Destination $InstallDir -Recurse -Force
    throw
  }
  $installStarted = $true
  Start-Process -FilePath $Exe -WorkingDirectory $InstallDir
  Remove-Item -LiteralPath $Archive -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath $backup -Recurse -Force -ErrorAction SilentlyContinue
} catch {
  Add-Type -AssemblyName PresentationFramework
  [System.Windows.MessageBox]::Show("Не удалось установить обновление KinoKino: $($_.Exception.Message)")
  if (-not $installStarted -and (Test-Path -LiteralPath $Exe)) { Start-Process -FilePath $Exe -WorkingDirectory $InstallDir }
  Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
}
''' );
    await Process.start('powershell.exe', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', scriptPath, '-Archive', zipPath, '-InstallDir', installDir, '-Exe', executable, '-ParentPid', pid.toString()], mode: ProcessStartMode.detached);
    exit(0);
  }
}