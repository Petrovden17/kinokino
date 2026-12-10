import 'dart:io';
import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:open_filex/open_filex.dart';
import 'beta_release_service.dart';
import 'creator_service.dart';

class AppUpdateInfo {
  const AppUpdateInfo({
    required this.tag,
    required this.downloadUrl,
    required this.notes,
    this.downloadParts = const [],
  });
  final String tag;
  final String downloadUrl;
  final String notes;
  final List<String> downloadParts;
}

class AppUpdateService {
  static const int currentBuild = int.fromEnvironment('APP_BUILD', defaultValue: 8);
  final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 15),
    receiveTimeout: const Duration(minutes: 5),
  ));

  Future<AppUpdateInfo?> checkForUpdate() async {
    if (!Platform.isWindows && !Platform.isAndroid) return null;
    if (!await CreatorService().isCreator()) return null;
    // Fail closed: never offer an update if this APK has no embedded build number.
    if (currentBuild <= 0) return null;
    final release = await BetaReleaseService().latest();
    if (release == null) return null;
    final tag = (release['tag_name'] ?? '').toString();
    final match = RegExp(r'^beta-(\d+)$').firstMatch(tag);
    final build = int.tryParse(match?.group(1) ?? '');
    if (build == null || build <= currentBuild) return null;
    final asset = release['beta_asset'];
    final url = asset is Map ? (asset['browser_download_url'] ?? '').toString() : '';
    final parts = asset is Map && asset['parts'] is List
        ? (asset['parts'] as List)
            .map((part) => part.toString())
            .where((partUrl) => partUrl.isNotEmpty)
            .toList()
        : <String>[];
    if (url.isEmpty && parts.isEmpty) return null;
    return AppUpdateInfo(
      tag: tag,
      downloadUrl: url,
      downloadParts: parts,
      notes: (release['body'] ?? '').toString(),
    );
  }

  Future<void> downloadAndInstall(AppUpdateInfo update) async {
    if (Platform.isAndroid) {
      final directory = await getApplicationSupportDirectory();
      final apkPath = '${directory.path}/KinoKino-${update.tag}.apk';
      if (update.downloadParts.isNotEmpty) {
        final output = File(apkPath).openWrite();
        try {
          for (var index = 0; index < update.downloadParts.length; index++) {
            final partPath = '$apkPath.part$index';
            await _dio.download(update.downloadParts[index], partPath);
            final partFile = File(partPath);
            await output.addStream(partFile.openRead());
            await partFile.delete();
          }
        } finally {
          await output.close();
        }
      } else {
        await _dio.download(update.downloadUrl, apkPath);
      }
      final result = await OpenFilex.open(
        apkPath,
        type: 'application/vnd.android.package-archive',
      );
      if (result.type != ResultType.done) {
        throw StateError('Android не смог открыть установщик: ${result.message}');
      }
      return;
    }
    if (!Platform.isWindows) {
      throw UnsupportedError('Бета-обновления доступны для Android и Windows.');
    }
    final executable = Platform.resolvedExecutable;
    final installDir = File(executable).parent.path;
    final temp = await getTemporaryDirectory();
    final zipPath = temp.path + r'\\KinoKino-update.zip';
    final scriptPath = temp.path + r'\\kinokino-update.ps1';
    await _dio.download(update.downloadUrl, zipPath,
        options: Options(headers: {'Accept': 'application/octet-stream'}));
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
''');
    await Process.start('powershell.exe', [
      '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', scriptPath,
      '-Archive', zipPath, '-InstallDir', installDir, '-Exe', executable,
      '-ParentPid', pid.toString(),
    ], mode: ProcessStartMode.detached);
    exit(0);
  }
}
).firstMatch(tag);
    final build = int.tryParse(match?.group(1) ?? '');
    if (build == null || build <= currentBuild) return null;
    final asset = release['beta_asset'];
    final url = asset is Map ? (asset['browser_download_url'] ?? '').toString() : '';
    final parts = asset is Map && asset['parts'] is List
        ? (asset['parts'] as List)
            .map((part) => part.toString())
            .where((partUrl) => partUrl.isNotEmpty)
            .toList()
        : <String>[];
    if (url.isEmpty && parts.isEmpty) return null;
    return AppUpdateInfo(
      tag: tag,
      downloadUrl: url,
      downloadParts: parts,
      notes: (release['body'] ?? '').toString(),
    );
  }

  Future<void> downloadAndInstall(AppUpdateInfo update) async {
    if (Platform.isAndroid) {
      final directory = await getApplicationSupportDirectory();
      final apkPath = '${directory.path}/KinoKino-${update.tag}.apk';
      if (update.downloadParts.isNotEmpty) {
        final output = File(apkPath).openWrite();
        try {
          for (var index = 0; index < update.downloadParts.length; index++) {
            final partPath = '$apkPath.part$index';
            await _dio.download(update.downloadParts[index], partPath);
            final partFile = File(partPath);
            await output.addStream(partFile.openRead());
            await partFile.delete();
          }
        } finally {
          await output.close();
        }
      } else {
        await _dio.download(update.downloadUrl, apkPath);
      }
      final result = await OpenFilex.open(
        apkPath,
        type: 'application/vnd.android.package-archive',
      );
      if (result.type != ResultType.done) {
        throw StateError('Android не смог открыть установщик: ${result.message}');
      }
      return;
    }
    if (!Platform.isWindows) {
      throw UnsupportedError('Бета-обновления доступны для Android и Windows.');
    }
    final executable = Platform.resolvedExecutable;
    final installDir = File(executable).parent.path;
    final temp = await getTemporaryDirectory();
    final zipPath = temp.path + r'\\KinoKino-update.zip';
    final scriptPath = temp.path + r'\\kinokino-update.ps1';
    await _dio.download(update.downloadUrl, zipPath,
        options: Options(headers: {'Accept': 'application/octet-stream'}));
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
''');
    await Process.start('powershell.exe', [
      '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', scriptPath,
      '-Archive', zipPath, '-InstallDir', installDir, '-Exe', executable,
      '-ParentPid', pid.toString(),
    ], mode: ProcessStartMode.detached);
    exit(0);
  }
}
