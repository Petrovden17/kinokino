import 'dart:io';
import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:open_filex/open_filex.dart';

class AppUpdateInfo {
  const AppUpdateInfo({
    required this.tag,
    required this.downloadUrl,
    required this.notes,
    required this.artifactFileName,
    required this.buildNumber,
  });

  final String tag;
  /// GitHub Actions artifact archive URL (not a GitHub Release asset).
  final String downloadUrl;
  final String notes;
  final String artifactFileName;
  final int buildNumber;
  bool get isUpdateAvailable => buildNumber > AppUpdateService.currentBuild;
}

class AppUpdateService {
  static const int currentBuild =
      int.fromEnvironment('APP_BUILD', defaultValue: 0);
  static const String _apiRoot =
      'https://api.github.com/repos/Petrovden17/kinokino';

  static const String appPlatform =
      String.fromEnvironment('APP_PLATFORM', defaultValue: '');
  static const bool isTvBuild =
      bool.fromEnvironment('APP_TV', defaultValue: false);

  final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 15),
    receiveTimeout: const Duration(minutes: 5),
    followRedirects: true,
    headers: const {
      'Accept': 'application/vnd.github+json',
      'X-GitHub-Api-Version': '2022-11-28',
      'User-Agent': 'KinoKino-Beta-Updater',
    },
  ));

  String get _platform => appPlatform.isNotEmpty
      ? appPlatform
      : Platform.isWindows
          ? 'windows'
          : Platform.isAndroid
              ? (isTvBuild ? 'android-tv' : 'android')
              : 'unsupported';

  String get _workflowFile => switch (_platform) {
        'windows' => 'build-windows.yml',
        'android' => 'build-android.yml',
        'android-tv' => 'build-android-tv.yml',
        _ => '',
      };

  String get _artifactName => switch (_platform) {
        'windows' => 'KinoKino-Windows-Update-Archive',
        'android' => 'KinoKino-Android-APK',
        'android-tv' => 'KinoKino-TV-APK',
        _ => '',
      };

  String get _artifactFileName => switch (_platform) {
        'windows' => 'KinoKino-Beta-Windows-x64.zip',
        'android' => 'app-release.apk',
        'android-tv' => 'app-tv-release.apk',
        _ => '',
      };

  Future<AppUpdateInfo?> checkForUpdate({bool includeCurrent = false}) async {
    if ((!Platform.isWindows && !Platform.isAndroid) ||
        _workflowFile.isEmpty ||
        _artifactName.isEmpty) {
      return null;
    }

    final runsResponse = await _dio.get(
      '$_apiRoot/actions/runs',
      queryParameters: {'status': 'success', 'per_page': 100},
    );
    final runsData = runsResponse.data;
    if (runsData is! Map) return null;
    final runs = (runsData['workflow_runs'] as List? ?? const [])
        .whereType<Map>()
        .where((run) {
          final path = (run['path'] ?? '').toString();
          return path.endsWith('/${_workflowFile}') &&
              run['status'] == 'completed' &&
              run['conclusion'] == 'success' &&
              run['run_number'] is num;
        }).toList()
      ..sort((a, b) =>
          (b['run_number'] as num).compareTo(a['run_number'] as num));

    // A successful run can still lack an artifact (for example, if upload
    // failed). Skip it and look at the next successful run for this platform.
    for (final run in runs.take(15)) {
      final buildNumber = (run['run_number'] as num).toInt();
      if (includeCurrent
          ? buildNumber < currentBuild
          : buildNumber <= currentBuild) {
        continue;
      }

      final runId = (run['id'] as num?)?.toInt();
      if (runId == null) continue;
      final artifactsResponse = await _dio.get(
        '$_apiRoot/actions/runs/$runId/artifacts',
        queryParameters: const {'per_page': 100},
      );
      final artifactsData = artifactsResponse.data;
      if (artifactsData is! Map) continue;
      final artifacts = (artifactsData['artifacts'] as List? ?? const [])
          .whereType<Map>();
      Map? matchingArtifact;
      for (final artifact in artifacts) {
        if (artifact['name'] == _artifactName &&
            artifact['expired'] != true &&
            artifact['archive_download_url'] != null) {
          matchingArtifact = artifact;
          break;
        }
      }
      if (matchingArtifact == null) continue;

      return AppUpdateInfo(
        tag: 'actions-${_platform}-$buildNumber',
        downloadUrl: matchingArtifact['archive_download_url'].toString(),
        notes: (run['display_title'] ?? run['name'] ?? '').toString(),
        artifactFileName: _artifactFileName,
        buildNumber: buildNumber,
      );
    }
    return null;
  }

  Future<File> _downloadActionsArtifact(
    AppUpdateInfo update,
    Directory directory,
  ) async {
    final archivePath = '${directory.path}/actions-artifact.zip';
    await _dio.download(
      update.downloadUrl,
      archivePath,
      options: Options(
        responseType: ResponseType.bytes,
        headers: const {'Accept': 'application/octet-stream'},
      ),
    );

    final artifactArchive =
        ZipDecoder().decodeBytes(await File(archivePath).readAsBytes());
    ArchiveFile? target;
    for (final entry in artifactArchive.files) {
      if (entry.isFile &&
          entry.name.split(RegExp(r'[/\\\\]')).last ==
              update.artifactFileName) {
        target = entry;
        break;
      }
    }
    if (target == null) {
      throw Exception(
        'В Actions-артефакте нет файла ${update.artifactFileName}.',
      );
    }

    final output = File('${directory.path}/${update.artifactFileName}');
    await output.writeAsBytes(target.content as List<int>, flush: true);
    return output;
  }

  Future<void> downloadAndInstall(AppUpdateInfo update) async {
    final temp = await getTemporaryDirectory();
    final workDir = Directory(
      '${temp.path}/kinokino-actions-${update.buildNumber}-${DateTime.now().millisecondsSinceEpoch}',
    );
    await workDir.create(recursive: true);
    final downloadedFile = await _downloadActionsArtifact(update, workDir);

    if (Platform.isAndroid) {
      if (!downloadedFile.path.toLowerCase().endsWith('.apk')) {
        throw UnsupportedError('Actions-артефакт не является APK-файлом.');
      }
      final result = await OpenFilex.open(
        downloadedFile.path,
        type: 'application/vnd.android.package-archive',
      );
      if (result.type != ResultType.done) {
        throw Exception(result.message.isEmpty
            ? 'Не удалось открыть установщик Android. Разрешите установку приложений из этого источника.'
            : result.message);
      }
      return;
    }

    if (!Platform.isWindows) {
      throw UnsupportedError('Обновления доступны только для Windows и Android.');
    }

    final executable = Platform.resolvedExecutable;
    final installDir = File(executable).parent.path;
    final zipPath = downloadedFile.path;
    final scriptPath = '${workDir.path}\\kinokino-update.ps1';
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
    await Process.start(
      'powershell.exe',
      [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        scriptPath,
        '-Archive',
        zipPath,
        '-InstallDir',
        installDir,
        '-Exe',
        executable,
        '-ParentPid',
        pid.toString(),
      ],
      mode: ProcessStartMode.detached,
    );
    exit(0);
  }
}
