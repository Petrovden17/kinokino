import 'dart:io';
import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:open_filex/open_filex.dart';

class AppUpdateInfo {
  const AppUpdateInfo({required this.tag, required this.downloadUrl, required this.notes});
  final String tag;
  final String downloadUrl;
  final String notes;
}

class AppUpdateService {
  static const int currentBuild = int.fromEnvironment('APP_BUILD', defaultValue: 8);
  static const String releasesApi = 'https://api.github.com/repos/Petrovden17/kinokino/releases?per_page=100';
  final Dio _dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 15), receiveTimeout: const Duration(minutes: 5)));

  static const String appPlatform = String.fromEnvironment('APP_PLATFORM', defaultValue: '');
  static const bool isTvBuild = bool.fromEnvironment('APP_TV', defaultValue: false);

  String get _platform => appPlatform.isNotEmpty
      ? appPlatform
      : Platform.isWindows ? 'windows' : Platform.isAndroid
          ? (isTvBuild ? 'android-tv' : 'android') : 'unsupported';

  String get _releasePrefix => switch (_platform) {
    'windows' => 'windows-beta-',
    'android' => 'android-beta-',
    'android-tv' => 'android-tv-beta-',
    _ => '',
  };

  String get _assetName => switch (_platform) {
    'windows' => 'KinoKino-Beta-Windows-x64.zip',
    'android' => 'app-release.apk',
    'android-tv' => 'app-tv-release.apk',
    _ => '',
  };

  Future<AppUpdateInfo?> checkForUpdate() async {
    if (_releasePrefix.isEmpty || (!Platform.isWindows && !Platform.isAndroid)) return null;
    final response = await _dio.get(releasesApi, options: Options(headers: {'Accept': 'application/vnd.github+json'}));
    final data = response.data;
    if (data is! List) return null;
    Map? latestRelease;
    var latestBuild = -1;
    for (final value in data) {
      if (value is! Map || value['draft'] == true) continue;
      final tag = (value['tag_name'] ?? '').toString();
      if (!tag.startsWith(_releasePrefix)) continue;
      final build = int.tryParse(tag.substring(_releasePrefix.length));
      if (build != null && build > latestBuild) {
        latestBuild = build;
        latestRelease = value;
      }
    }
    if (latestRelease == null || latestBuild <= currentBuild) return null;
    final tag = (latestRelease['tag_name'] ?? '').toString();
    final assets = latestRelease['assets'] as List? ?? const [];
    for (final asset in assets.whereType<Map>()) {
      if (asset['name'] == _assetName && asset['browser_download_url'] != null) {
        return AppUpdateInfo(
          tag: tag,
          downloadUrl: asset['browser_download_url'].toString(),
          notes: (latestRelease['body'] ?? '').toString(),
        );
      }
    }
    return null;
  }

  Future<void> downloadAndInstall(AppUpdateInfo update) async {
    if (Platform.isAndroid) {
      final temp = await getTemporaryDirectory();
      final apkPath = '${temp.path}/KinoKino-${_platform}-update.apk';
      await _dio.download(update.downloadUrl, apkPath,
          options: Options(headers: {'Accept': 'application/octet-stream'}));
      final result = await OpenFilex.open(apkPath, type: 'application/vnd.android.package-archive');
      if (result.type != ResultType.done) {
        throw Exception(result.message.isEmpty
            ? 'Не удалось открыть установщик Android. Разрешите установку приложений из этого источника.'
            : result.message);
      }
      return;
    }

    if (!Platform.isWindows) throw UnsupportedError('Для этой платформы используется установщик Android.');
    final executable = Platform.resolvedExecutable;
    final installDir = File(executable).parent.path;
    final temp = await getTemporaryDirectory();
    final zipPath = temp.path + r'\KinoKino-update.zip';
    final scriptPath = temp.path + r'\kinokino-update.ps1';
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
