import 'dart:io';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/app_settings.dart';
import '../services/settings_service.dart';
import '../services/backup_service.dart';
import '../services/app_update_service.dart';
import '../services/beta_release_service.dart';
import '../services/auth_service.dart';
import '../services/tmdb_service.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.service});
  final SettingsService service;
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late AppSettings _value;
  String? _notice;
  bool _checkingUpdates = false;
  bool _downloadingApk = false;
  double? _apkProgress;
  int _apkReceived = 0;
  int _apkTotal = 0;
  String? _downloadedApkPath;
  bool _betaLoading = false;
  bool _betaInstalling = false;
  bool _diagnosticsRunning = false;
  String? _diagnosticsResult;
  Map<String, dynamic>? _betaRelease;
  List<Map<String, dynamic>> _betaReleases = [];
  static const String _selectedBetaTagKey = 'kinokino_selected_beta_tag';
  final AppUpdateService _updates = AppUpdateService();

  @override
  void initState() {
    super.initState();
    _value = widget.service.settings;
    _loadBetaAccess();
    _restoreDownloadedApk();
  }

  static const String _savedApkPathKey = 'kinokino_saved_android_apk_path';

  Future<void> _restoreDownloadedApk() async {
    if (!Platform.isAndroid) return;
    final prefs = await SharedPreferences.getInstance();
    final savedPath = prefs.getString(_savedApkPathKey);
    if (savedPath == null) return;
    final file = File(savedPath);
    if (await file.exists() && await file.length() >= 1024 * 1024) {
      if (mounted) setState(() => _downloadedApkPath = savedPath);
    } else {
      await prefs.remove(_savedApkPathKey);
    }
  }

  Widget _colorChoice(Color color, String label) {
    final selected = _value.accentColorValue == color.value;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => _save(_value.copyWith(accentColorValue: color.value)),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? color.withValues(alpha: .16) : Colors.white.withValues(alpha: .035),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: selected ? color : Colors.white24, width: selected ? 1.6 : 1),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 18, height: 18, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 7),
          Text(label),
          if (selected) ...[const SizedBox(width: 5), Icon(Icons.check, size: 15, color: color)],
        ]),
      ),
    );
  }

  Future<void> _save(AppSettings next) async {
    await widget.service.update(next);
    if (mounted) setState(() { _value = next; _notice = 'Настройки сохранены.'; });
  }


  String _languageLabel(String code) => switch (code) {
    'en' => 'English',
    'de' => 'Deutsch',
    _ => 'Русский',
  };

  Future<void> _changeLanguage(String? language) async {
    if (language == null || language == _value.language) return;
    final previous = _value.language;
    await _save(_value.copyWith(language: language));
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(previous == 'ru' ? 'Язык изменён' : 'Language changed'),
        content: Text(previous == 'ru'
          ? 'Выбран язык: ${_languageLabel(language)}. Подтвердить изменение?'
          : 'Selected language: ${_languageLabel(language)}. Confirm?'),
        actions: [
          TextButton(
            onPressed: () async {
              Navigator.pop(ctx);
              await _save(_value.copyWith(language: previous));
            },
            child: Text(previous == 'ru' ? 'Вернуть ${_languageLabel(previous)}' : 'Restore ${_languageLabel(previous)}'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(previous == 'ru' ? 'Подтвердить' : 'Confirm'),
          ),
        ],
      ),
    );
  }

  Future<void> _runDiagnostics() async {
    if (_diagnosticsRunning) return;
    setState(() { _diagnosticsRunning = true; _diagnosticsResult = 'Проверяем…'; });
    final lines = <String>[];
    try {
      await Supabase.instance.client.auth.getUser();
      lines.add('Supabase: соединение успешно');
    } catch (e) {
      lines.add('Supabase: ошибка — $e');
    }
    try {
      final items = await TmdbService().trending();
      lines.add('TMDB: доступен (${items.length} карточек получено)');
    } catch (e) {
      lines.add('TMDB: ошибка — $e');
    }
    if (!mounted) return;
    setState(() {
      _diagnosticsResult = lines.join('\\n');
      _diagnosticsRunning = false;
    });
  }

  Future<void> _backup() async {
    try {
      final file = await BackupService().exportSettings(_value);
      if (mounted) setState(() => _notice = 'Резервная копия настроек создана: ${file.path}');
    } catch (e) {
      if (mounted) setState(() => _notice = 'Не удалось создать копию: $e');
    }
  }

  Future<void> _signOut() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Выйти из аккаунта?'),
        content: const Text('Синхронизация избранного, оценок и истории доступна после повторного входа.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Выйти')),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await AuthService().signOut();
    } catch (e) {
      if (mounted) setState(() => _notice = 'Не удалось выйти: $e');
    }
  }

  Future<void> _loadBetaAccess() async {
    try {
      if (!mounted) return;
      setState(() => _betaLoading = true);
      final releases = await BetaReleaseService().availableReleases();
      final prefs = await SharedPreferences.getInstance();
      final savedTag = prefs.getString(_selectedBetaTagKey);
      Map<String, dynamic>? selected;
      for (final release in releases) {
        if (release['tag_name'] == savedTag) {
          selected = release;
          break;
        }
      }
      selected ??= releases.isEmpty ? null : releases.first;
      if (mounted) {
        setState(() {
          _betaReleases = releases;
          _betaRelease = selected;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _notice = 'Не удалось получить список бета-версий: $e');
    } finally {
      if (mounted) setState(() => _betaLoading = false);
    }
  }


  Future<void> _toggleBetaUpdates(bool enabled) async {
    if (!enabled) {
      await _save(_value.copyWith(betaUpdatesEnabled: false));
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Row(children: [
          Icon(Icons.warning_amber_rounded, color: Colors.orange),
          SizedBox(width: 8),
          Expanded(child: Text('Бета-версия — нестабильная')),
        ]),
        content: const SingleChildScrollView(child: Text(
          'Вы включаете доступ к тестовым версиям KinoKino. В них могут быть ошибки, сбои, потеря данных и проблемы с установкой. Некоторые функции могут работать неправильно.\n\n'
          'Не рекомендуется скачивать и устанавливать бета-версии для повседневного использования. Устанавливайте их только если готовы тестировать приложение и сообщать об ошибках.\n\n'
          'Продолжая, вы принимаете эти риски.',
        )),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Понимаю, включить')),
        ],
      ),
    );
    if (confirmed != true) return;
    await _save(_value.copyWith(betaUpdatesEnabled: true));
    await _loadBetaAccess();
  }

  Future<void> _installBetaRelease() async {
    final release = _betaRelease;
    final asset = release?['beta_asset'];
    final url = asset is Map ? (asset['browser_download_url'] ?? '').toString() : '';
    final tag = (release?['tag_name'] ?? '').toString();
    final build = release?['build_number'] as int? ??
        int.tryParse(RegExp(r'(\d+)$').firstMatch(tag)?.group(1) ?? '');
    if (url.isEmpty || tag.isEmpty || build == null) {
      setState(() => _notice = 'У выбранной бета-сборки нет установочного файла.');
      return;
    }

    if (Platform.isAndroid && build < AppUpdateService.currentBuild) {
      setState(() => _notice =
          'Android не разрешает штатную установку APK с более низким номером сборки. Откат бета-версии доступен в Windows.');
      return;
    }

    if (Platform.isWindows && build < AppUpdateService.currentBuild) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Откат бета-версии'),
          content: Text('Установить KinoKino $tag вместо текущей сборки ${AppUpdateService.currentBuild}? Более новые исправления будут заменены выбранной версией.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Откатить версию'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }

    setState(() { _betaInstalling = true; _notice = 'Подготавливаем бета-версию $tag…'; });
    try {
      final update = AppUpdateInfo(
        tag: tag,
        downloadUrl: url,
        notes: (release?['body'] ?? '').toString(),
      );
      if (Platform.isAndroid) {
        await _downloadAndInstallAndroid(update);
      } else {
        await _updates.downloadAndInstall(update);
      }
    } catch (e) {
      if (mounted) setState(() => _notice = 'Не удалось установить бета-версию: $e');
    } finally {
      if (mounted) setState(() => _betaInstalling = false);
    }
  }

  Widget _betaSettingsSection() {
    final release = _betaRelease;
    final tag = (release?['tag_name'] ?? '').toString();
    final name = (release?['name'] ?? tag).toString();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Row(children: [
            Icon(Icons.science_outlined),
            SizedBox(width: 10),
            Text('Бета-версии', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          ]),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Получать бета-обновления'),
            subtitle: const Text('Доступно всем пользователям. Тестовые версии могут быть нестабильны.'),
            value: _value.betaUpdatesEnabled,
            onChanged: _betaInstalling ? null : _toggleBetaUpdates,
          ),
          if (_value.betaUpdatesEnabled) ...[
            const SizedBox(height: 6),
            Text(_betaLoading
                ? 'Загружаем список тестовых сборок…'
                : _betaReleases.isEmpty
                    ? 'Нет опубликованных тестовых сборок для вашей платформы.'
                    : 'Доступно версий: ${_betaReleases.length}. Выбрана: $name'),
            if (_betaReleases.isNotEmpty) ...[
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                value: tag.isEmpty ? null : tag,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Версия для установки',
                  border: OutlineInputBorder(),
                ),
                items: _betaReleases.map((item) {
                  final itemTag = (item['tag_name'] ?? '').toString();
                  final itemName = (item['name'] ?? itemTag).toString();
                  return DropdownMenuItem<String>(
                    value: itemTag,
                    child: Text('$itemName ($itemTag)', overflow: TextOverflow.ellipsis),
                  );
                }).toList(),
                onChanged: _betaLoading || _betaInstalling ? null : (selectedTag) async {
                  if (selectedTag == null) return;
                  Map<String, dynamic>? selected;
                  for (final item in _betaReleases) {
                    if (item['tag_name'] == selectedTag) {
                      selected = item;
                      break;
                    }
                  }
                  if (selected == null) return;
                  setState(() => _betaRelease = selected);
                  final prefs = await SharedPreferences.getInstance();
                  await prefs.setString(_selectedBetaTagKey, selectedTag);
                },
              ),
              if (Platform.isAndroid)
                const Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: Text(
                    'На Android можно установить только сборку с номером не ниже текущего. Откат на старую APK-сборку блокируется системой.',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
            ],
            const SizedBox(height: 10),
            Wrap(spacing: 8, runSpacing: 8, children: [
              OutlinedButton.icon(
                onPressed: _betaLoading || _betaInstalling ? null : _loadBetaAccess,
                icon: const Icon(Icons.refresh),
                label: const Text('Обновить список'),
              ),
              FilledButton.icon(
                onPressed: release == null || _betaLoading || _betaInstalling
                    ? null : _installBetaRelease,
                icon: _betaInstalling
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.download),
                label: Text(_betaInstalling ? 'Устанавливаем…' : 'Установить выбранную версию'),
              ),
            ]),
          ],
        ]),
      ),
    );
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 МБ';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} МБ';
  }

  Future<void> _downloadAndInstallAndroid(AppUpdateInfo update) async {
    if (!Platform.isAndroid || _downloadingApk) return;
    setState(() {
      _downloadingApk = true;
      _apkProgress = 0;
      _apkReceived = 0;
      _apkTotal = 0;
      _notice = 'Скачиваем обновление ${update.tag}…';
    });
    try {
      final path = await _updates.downloadAndroidApk(
        update,
        onProgress: (received, total) {
          if (!mounted) return;
          setState(() {
            _apkReceived = received;
            _apkTotal = total;
            _apkProgress = total > 0 ? (received / total).clamp(0.0, 1.0).toDouble() : null;
            _notice = total > 0
                ? 'Скачиваем обновление: ${(_apkProgress! * 100).round()}% '
                    '(${_formatBytes(received)} из ${_formatBytes(total)})'
                : 'Скачиваем обновление: ${_formatBytes(received)}';
          });
        },
      );
      if (!mounted) return;
      final downloadedBytes = await File(path).length();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_savedApkPathKey, path);
      if (!mounted) return;
      setState(() {
        _downloadingApk = false;
        _downloadedApkPath = path;
        _apkProgress = 1;
        _apkReceived = downloadedBytes;
        _apkTotal = downloadedBytes;
        _notice = 'APK ${update.tag} скачан (${_formatBytes(downloadedBytes)}). Запускаем установщик…';
      });
      final launched = await _updates.installAndroidApk(path);
      if (!mounted) return;
      setState(() {
        _notice = launched
            ? 'Открылось системное окно Android. Подтверди установку обновления.'
            : 'Разреши KinoKino устанавливать приложения в настройках Android, затем нажми «Установить скачанный APK».';
      });
    } catch (e) {
      if (mounted) setState(() => _notice = 'Не удалось скачать или подготовить APK: $e');
    } finally {
      if (mounted) setState(() => _downloadingApk = false);
    }
  }

  Future<void> _installDownloadedAndroidApk() async {
    final path = _downloadedApkPath;
    if (path == null || !await File(path).exists()) {
      if (mounted) setState(() => _notice = 'Скачанный APK не найден. Проверь обновления ещё раз.');
      return;
    }
    try {
      final launched = await _updates.installAndroidApk(path);
      if (mounted) setState(() => _notice = launched
          ? 'Открылось системное окно Android. Подтверди установку.'
          : 'Разреши установку приложений для KinoKino в настройках Android, затем повтори попытку.');
    } catch (e) {
      if (mounted) setState(() => _notice = 'Не удалось запустить установщик: $e');
    }
  }

  Future<void> _checkForUpdates() async {
    if (_checkingUpdates || _downloadingApk) return;
    if (!Platform.isWindows && !Platform.isAndroid) {
      setState(() => _notice = 'Проверка обновлений для этой платформы пока не поддерживается.');
      return;
    }
    setState(() {
      _checkingUpdates = true;
      _notice = 'Проверяем обновления на GitHub…';
    });
    try {
      final update = await _updates.checkForUpdate();
      await widget.service.markUpdateCheck();
      if (!mounted) return;
      if (update == null) {
        setState(() => _notice = 'У вас установлена последняя версия KinoKino.');
        return;
      }
      if (Platform.isAndroid) {
        final download = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Доступно обновление KinoKino'),
            content: SingleChildScrollView(child: Text(
              'Найдена версия ${update.tag}. APK будет скачан внутри приложения. Прогресс будет виден в настройках. После загрузки Android попросит подтвердить установку.\\n\\n${update.notes.isEmpty ? 'Исправления и улучшения.' : update.notes}',
            )),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Позже')),
              FilledButton.icon(
                onPressed: () => Navigator.pop(dialogContext, true),
                icon: const Icon(Icons.download),
                label: const Text('Скачать и установить'),
              ),
            ],
          ),
        );
        if (download == true) await _downloadAndInstallAndroid(update);
      } else {
        setState(() => _notice = 'Доступно обновление ${update.tag}.');
        final install = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Доступно обновление KinoKino'),
            content: SingleChildScrollView(
              child: Text('Найдена версия ${update.tag}. Приложение скачает архив и перезапустится автоматически.\\n\\n${update.notes.isEmpty ? 'Исправления и улучшения.' : update.notes}'),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Позже')),
              FilledButton.icon(
                onPressed: () => Navigator.pop(dialogContext, true),
                icon: const Icon(Icons.download),
                label: const Text('Установить'),
              ),
            ],
          ),
        );
        if (install == true) await _updates.downloadAndInstall(update);
      }
    } catch (e) {
      if (mounted) setState(() => _notice = 'Не удалось проверить обновления: $e');
    } finally {
      if (mounted) setState(() => _checkingUpdates = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Настройки')),
    body: SafeArea(top: false, child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 28), children: [
      if (_notice != null) Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: (_notice!.contains('последняя версия') ? Colors.green : Theme.of(context).colorScheme.primary).withValues(alpha: .13),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: (_notice!.contains('последняя версия') ? Colors.green : Theme.of(context).colorScheme.primary).withValues(alpha: .45)),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(_notice!.contains('последняя версия') ? Icons.check_circle_outline : Icons.info_outline,
                  color: _notice!.contains('последняя версия') ? Colors.greenAccent : Theme.of(context).colorScheme.primary),
              const SizedBox(width: 10),
              Expanded(child: SelectableText(_notice!, style: const TextStyle(fontWeight: FontWeight.w600))),
            ]),
            if (_downloadingApk) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(value: _apkProgress),
              const SizedBox(height: 6),
              Text(_apkTotal > 0
                  ? '${(_apkProgress! * 100).round()}% · ${_formatBytes(_apkReceived)} / ${_formatBytes(_apkTotal)}'
                  : '${_formatBytes(_apkReceived)} загружено'),
            ],
          ]),
        ),
      ),
      _betaSettingsSection(),
      const SizedBox(height: 14),
      const Text('Цвет приложения', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
      const SizedBox(height: 5),
      const Text('Выбери акцентный цвет для кнопок, выделений и элементов интерфейса.'),
      const SizedBox(height: 12),
      Wrap(spacing: 12, runSpacing: 12, children: [
        _colorChoice(const Color(0xFFFF765E), 'Коралловый'),
        _colorChoice(const Color(0xFF5B9BFF), 'Синий'),
        _colorChoice(const Color(0xFF9B7BFF), 'Фиолетовый'),
        _colorChoice(const Color(0xFF35C99A), 'Изумрудный'),
        _colorChoice(const Color(0xFFFFC45C), 'Золотой'),
        _colorChoice(const Color(0xFFFF5C9A), 'Розовый'),
        _colorChoice(const Color(0xFF5ED8D0), 'Бирюзовый'),
      ]),
      const SizedBox(height: 14),
      const Text('Язык', style: TextStyle(fontWeight: FontWeight.bold)),
      const SizedBox(height: 8),
      DropdownButtonFormField<String>(
        initialValue: _value.language,
        items: const [
          DropdownMenuItem(value: 'ru', child: Text('Русский')),
          DropdownMenuItem(value: 'en', child: Text('English')),
          DropdownMenuItem(value: 'de', child: Text('Deutsch')),
        ],
        onChanged: _changeLanguage,
      ),
      SwitchListTile(title: const Text('Уведомления'), value: _value.notificationsEnabled,
        onChanged: (v) => _save(_value.copyWith(notificationsEnabled: v))),
      SwitchListTile(title: const Text('Автовоспроизведение'), value: _value.autoplay,
        onChanged: (v) => _save(_value.copyWith(autoplay: v))),
      const Divider(height: 28),
      SwitchListTile(
        secondary: const Icon(Icons.animation),
        title: const Text('Анимации интерфейса'),
        subtitle: const Text('Плавное появление экранов и переходы между элементами'),
        value: _value.animationsEnabled,
        onChanged: (v) => _save(_value.copyWith(animationsEnabled: v)),
      ),
      ListTile(
        contentPadding: const EdgeInsets.only(left: 16, right: 8),
        title: const Text('Скорость анимаций'),
        subtitle: const Text('Можно замедлить или ускорить переходы'),
        trailing: DropdownButton<double>(
          value: _value.animationSpeed,
          items: const [
            DropdownMenuItem(value: 0.5, child: Text('0,5×')),
            DropdownMenuItem(value: 0.75, child: Text('0,75×')),
            DropdownMenuItem(value: 1.0, child: Text('1×')),
            DropdownMenuItem(value: 1.25, child: Text('1,25×')),
            DropdownMenuItem(value: 1.5, child: Text('1,5×')),
            DropdownMenuItem(value: 2.0, child: Text('2×')),
          ],
          onChanged: _value.animationsEnabled
              ? (v) { if (v != null) _save(_value.copyWith(animationSpeed: v)); }
              : null,
        ),
      ),
      SwitchListTile(title: const Text('Показывать взрослый контент в обычных профилях'),
        value: _value.adultContentAllowed,
        onChanged: (v) => _save(_value.copyWith(adultContentAllowed: v))),
      const SizedBox(height: 10),
      const Text('Максимальный возрастной рейтинг для детского профиля'),
      Slider(value: _value.maxChildRating.toDouble(), min: 0, max: 18, divisions: 6,
        label: '${_value.maxChildRating}+',
        onChanged: (v) => setState(() => _value = _value.copyWith(maxChildRating: v.round())),
        onChangeEnd: (_) => _save(_value)),
      ListTile(title: const Text('Резервная копия настроек'),
        subtitle: const Text('Создаёт JSON-файл без паролей и PIN'),
        trailing: const Icon(Icons.backup), onTap: _backup),
      Card(child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Row(children: [
            Icon(Icons.health_and_safety_outlined),
            SizedBox(width: 8),
            Text('Диагностика', style: TextStyle(fontWeight: FontWeight.bold)),
          ]),
          const SizedBox(height: 6),
          const Text('Проверить подключение к Supabase и каталогу TMDB.'),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: _diagnosticsRunning ? null : _runDiagnostics,
            icon: _diagnosticsRunning
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.play_arrow),
            label: Text(_diagnosticsRunning ? 'Проверяем…' : 'Запустить диагностику'),
          ),
          if (_diagnosticsResult != null)
            Padding(padding: const EdgeInsets.only(top: 8), child: SelectableText(_diagnosticsResult!)),
        ]),
      )),
      ListTile(
        leading: const Icon(Icons.logout),
        title: const Text('Выйти из аккаунта'),
        subtitle: const Text('Завершить текущий сеанс'),
        onTap: _signOut,
      ),
      SwitchListTile(
        title: const Text('Автоматическая проверка обновлений'),
        subtitle: const Text('Проверять наличие новых версий автоматически по выбранному интервалу'),
        value: _value.autoUpdatesEnabled,
        onChanged: (v) => _save(_value.copyWith(autoUpdatesEnabled: v)),
      ),
      ListTile(
        title: const Text('Интервал автоматической проверки'),
        subtitle: const Text('Как часто KinoKino обращается к GitHub, пока приложение запущено'),
        trailing: DropdownButton<int>(
          value: _value.updateIntervalHours,
          items: const [
            DropdownMenuItem(value: 1, child: Text('1 час')),
            DropdownMenuItem(value: 3, child: Text('3 часа')),
            DropdownMenuItem(value: 6, child: Text('6 часов')),
            DropdownMenuItem(value: 12, child: Text('12 часов')),
            DropdownMenuItem(value: 24, child: Text('24 часа')),
            DropdownMenuItem(value: 48, child: Text('2 дня')),
            DropdownMenuItem(value: 168, child: Text('7 дней')),
          ],
          onChanged: _value.autoUpdatesEnabled
            ? (v) { if (v != null) _save(_value.copyWith(updateIntervalHours: v)); }
            : null,
        ),
      ),
      ListTile(
        title: const Text('Проверить обновления сейчас'),
        subtitle: Text(_checkingUpdates ? 'Связываемся с GitHub…' : 'Проверить наличие новой версии KinoKino'),
        trailing: _checkingUpdates
            ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.system_update_alt),
        onTap: _checkingUpdates ? null : _checkForUpdates,
      ),
      if (Platform.isAndroid && _downloadedApkPath != null) ...[
        const SizedBox(height: 8),
        FilledButton.icon(
          onPressed: _downloadingApk ? null : _installDownloadedAndroidApk,
          icon: const Icon(Icons.install_mobile),
          label: const Text('Повторить установку сохранённого APK'),
        ),
      ],
    ])),
  );
}
).firstMatch(tag)?.group(1) ?? '');
    if (url.isEmpty || tag.isEmpty || build == null) {
      setState(() => _notice = 'У выбранной бета-сборки нет установочного файла.');
      return;
    }

    if (Platform.isAndroid && build < AppUpdateService.currentBuild) {
      setState(() => _notice =
          'Android не разрешает штатную установку APK с более низким номером сборки. Откат бета-версии доступен в Windows.');
      return;
    }

    if (Platform.isWindows && build < AppUpdateService.currentBuild) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Откат бета-версии'),
          content: Text('Установить KinoKino $tag вместо текущей сборки \${AppUpdateService.currentBuild}? Более новые исправления будут заменены выбранной версией.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Откатить версию'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }

    setState(() { _betaInstalling = true; _notice = 'Подготавливаем бета-версию $tag…'; });
    try {
      final update = AppUpdateInfo(
        tag: tag,
        downloadUrl: url,
        notes: (release?['body'] ?? '').toString(),
      );
      if (Platform.isAndroid) {
        await _downloadAndInstallAndroid(update);
      } else {
        await _updates.downloadAndInstall(update);
      }
    } catch (e) {
      if (mounted) setState(() => _notice = 'Не удалось установить бета-версию: $e');
    } finally {
      if (mounted) setState(() => _betaInstalling = false);
    }
  }

  Widget _betaSettingsSection() {
    final release = _betaRelease;
    final tag = (release?['tag_name'] ?? '').toString();
    final name = (release?['name'] ?? tag).toString();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Row(children: [
            Icon(Icons.science_outlined),
            SizedBox(width: 10),
            Text('Бета-версии', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          ]),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Получать бета-обновления'),
            subtitle: const Text('Доступно всем пользователям. Тестовые версии могут быть нестабильны.'),
            value: _value.betaUpdatesEnabled,
            onChanged: _betaInstalling ? null : _toggleBetaUpdates,
          ),
          if (_value.betaUpdatesEnabled) ...[
            const SizedBox(height: 6),
            Text(_betaLoading
                ? 'Проверяем тестовые сборки…'
                : release == null
                    ? 'Пока нет опубликованной тестовой сборки для вашей платформы.'
                    : 'Последняя сборка: $name'),
            const SizedBox(height: 10),
            Wrap(spacing: 8, runSpacing: 8, children: [
              OutlinedButton.icon(
                onPressed: _betaLoading || _betaInstalling ? null : _loadBetaAccess,
                icon: const Icon(Icons.refresh),
                label: const Text('Проверить'),
              ),
              FilledButton.icon(
                onPressed: release == null || _betaLoading || _betaInstalling
                    ? null : _installBetaRelease,
                icon: _betaInstalling
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.download),
                label: Text(_betaInstalling ? 'Устанавливаем…' : 'Установить бета-версию'),
              ),
            ]),
          ],
        ]),
      ),
    );
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 МБ';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} МБ';
  }

  Future<void> _downloadAndInstallAndroid(AppUpdateInfo update) async {
    if (!Platform.isAndroid || _downloadingApk) return;
    setState(() {
      _downloadingApk = true;
      _apkProgress = 0;
      _apkReceived = 0;
      _apkTotal = 0;
      _notice = 'Скачиваем обновление ${update.tag}…';
    });
    try {
      final path = await _updates.downloadAndroidApk(
        update,
        onProgress: (received, total) {
          if (!mounted) return;
          setState(() {
            _apkReceived = received;
            _apkTotal = total;
            _apkProgress = total > 0 ? (received / total).clamp(0.0, 1.0).toDouble() : null;
            _notice = total > 0
                ? 'Скачиваем обновление: ${(_apkProgress! * 100).round()}% '
                    '(${_formatBytes(received)} из ${_formatBytes(total)})'
                : 'Скачиваем обновление: ${_formatBytes(received)}';
          });
        },
      );
      if (!mounted) return;
      final downloadedBytes = await File(path).length();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_savedApkPathKey, path);
      if (!mounted) return;
      setState(() {
        _downloadingApk = false;
        _downloadedApkPath = path;
        _apkProgress = 1;
        _apkReceived = downloadedBytes;
        _apkTotal = downloadedBytes;
        _notice = 'APK ${update.tag} скачан (${_formatBytes(downloadedBytes)}). Запускаем установщик…';
      });
      final launched = await _updates.installAndroidApk(path);
      if (!mounted) return;
      setState(() {
        _notice = launched
            ? 'Открылось системное окно Android. Подтверди установку обновления.'
            : 'Разреши KinoKino устанавливать приложения в настройках Android, затем нажми «Установить скачанный APK».';
      });
    } catch (e) {
      if (mounted) setState(() => _notice = 'Не удалось скачать или подготовить APK: $e');
    } finally {
      if (mounted) setState(() => _downloadingApk = false);
    }
  }

  Future<void> _installDownloadedAndroidApk() async {
    final path = _downloadedApkPath;
    if (path == null || !await File(path).exists()) {
      if (mounted) setState(() => _notice = 'Скачанный APK не найден. Проверь обновления ещё раз.');
      return;
    }
    try {
      final launched = await _updates.installAndroidApk(path);
      if (mounted) setState(() => _notice = launched
          ? 'Открылось системное окно Android. Подтверди установку.'
          : 'Разреши установку приложений для KinoKino в настройках Android, затем повтори попытку.');
    } catch (e) {
      if (mounted) setState(() => _notice = 'Не удалось запустить установщик: $e');
    }
  }

  Future<void> _checkForUpdates() async {
    if (_checkingUpdates || _downloadingApk) return;
    if (!Platform.isWindows && !Platform.isAndroid) {
      setState(() => _notice = 'Проверка обновлений для этой платформы пока не поддерживается.');
      return;
    }
    setState(() {
      _checkingUpdates = true;
      _notice = 'Проверяем обновления на GitHub…';
    });
    try {
      final update = await _updates.checkForUpdate();
      await widget.service.markUpdateCheck();
      if (!mounted) return;
      if (update == null) {
        setState(() => _notice = 'У вас установлена последняя версия KinoKino.');
        return;
      }
      if (Platform.isAndroid) {
        final download = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Доступно обновление KinoKino'),
            content: SingleChildScrollView(child: Text(
              'Найдена версия ${update.tag}. APK будет скачан внутри приложения. Прогресс будет виден в настройках. После загрузки Android попросит подтвердить установку.\\n\\n${update.notes.isEmpty ? 'Исправления и улучшения.' : update.notes}',
            )),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Позже')),
              FilledButton.icon(
                onPressed: () => Navigator.pop(dialogContext, true),
                icon: const Icon(Icons.download),
                label: const Text('Скачать и установить'),
              ),
            ],
          ),
        );
        if (download == true) await _downloadAndInstallAndroid(update);
      } else {
        setState(() => _notice = 'Доступно обновление ${update.tag}.');
        final install = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Доступно обновление KinoKino'),
            content: SingleChildScrollView(
              child: Text('Найдена версия ${update.tag}. Приложение скачает архив и перезапустится автоматически.\\n\\n${update.notes.isEmpty ? 'Исправления и улучшения.' : update.notes}'),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Позже')),
              FilledButton.icon(
                onPressed: () => Navigator.pop(dialogContext, true),
                icon: const Icon(Icons.download),
                label: const Text('Установить'),
              ),
            ],
          ),
        );
        if (install == true) await _updates.downloadAndInstall(update);
      }
    } catch (e) {
      if (mounted) setState(() => _notice = 'Не удалось проверить обновления: $e');
    } finally {
      if (mounted) setState(() => _checkingUpdates = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Настройки')),
    body: SafeArea(top: false, child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 28), children: [
      if (_notice != null) Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: (_notice!.contains('последняя версия') ? Colors.green : Theme.of(context).colorScheme.primary).withValues(alpha: .13),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: (_notice!.contains('последняя версия') ? Colors.green : Theme.of(context).colorScheme.primary).withValues(alpha: .45)),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(_notice!.contains('последняя версия') ? Icons.check_circle_outline : Icons.info_outline,
                  color: _notice!.contains('последняя версия') ? Colors.greenAccent : Theme.of(context).colorScheme.primary),
              const SizedBox(width: 10),
              Expanded(child: SelectableText(_notice!, style: const TextStyle(fontWeight: FontWeight.w600))),
            ]),
            if (_downloadingApk) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(value: _apkProgress),
              const SizedBox(height: 6),
              Text(_apkTotal > 0
                  ? '${(_apkProgress! * 100).round()}% · ${_formatBytes(_apkReceived)} / ${_formatBytes(_apkTotal)}'
                  : '${_formatBytes(_apkReceived)} загружено'),
            ],
          ]),
        ),
      ),
      _betaSettingsSection(),
      const SizedBox(height: 14),
      const Text('Цвет приложения', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
      const SizedBox(height: 5),
      const Text('Выбери акцентный цвет для кнопок, выделений и элементов интерфейса.'),
      const SizedBox(height: 12),
      Wrap(spacing: 12, runSpacing: 12, children: [
        _colorChoice(const Color(0xFFFF765E), 'Коралловый'),
        _colorChoice(const Color(0xFF5B9BFF), 'Синий'),
        _colorChoice(const Color(0xFF9B7BFF), 'Фиолетовый'),
        _colorChoice(const Color(0xFF35C99A), 'Изумрудный'),
        _colorChoice(const Color(0xFFFFC45C), 'Золотой'),
        _colorChoice(const Color(0xFFFF5C9A), 'Розовый'),
        _colorChoice(const Color(0xFF5ED8D0), 'Бирюзовый'),
      ]),
      const SizedBox(height: 14),
      const Text('Язык', style: TextStyle(fontWeight: FontWeight.bold)),
      const SizedBox(height: 8),
      DropdownButtonFormField<String>(
        initialValue: _value.language,
        items: const [
          DropdownMenuItem(value: 'ru', child: Text('Русский')),
          DropdownMenuItem(value: 'en', child: Text('English')),
          DropdownMenuItem(value: 'de', child: Text('Deutsch')),
        ],
        onChanged: _changeLanguage,
      ),
      SwitchListTile(title: const Text('Уведомления'), value: _value.notificationsEnabled,
        onChanged: (v) => _save(_value.copyWith(notificationsEnabled: v))),
      SwitchListTile(title: const Text('Автовоспроизведение'), value: _value.autoplay,
        onChanged: (v) => _save(_value.copyWith(autoplay: v))),
      const Divider(height: 28),
      SwitchListTile(
        secondary: const Icon(Icons.animation),
        title: const Text('Анимации интерфейса'),
        subtitle: const Text('Плавное появление экранов и переходы между элементами'),
        value: _value.animationsEnabled,
        onChanged: (v) => _save(_value.copyWith(animationsEnabled: v)),
      ),
      ListTile(
        contentPadding: const EdgeInsets.only(left: 16, right: 8),
        title: const Text('Скорость анимаций'),
        subtitle: const Text('Можно замедлить или ускорить переходы'),
        trailing: DropdownButton<double>(
          value: _value.animationSpeed,
          items: const [
            DropdownMenuItem(value: 0.5, child: Text('0,5×')),
            DropdownMenuItem(value: 0.75, child: Text('0,75×')),
            DropdownMenuItem(value: 1.0, child: Text('1×')),
            DropdownMenuItem(value: 1.25, child: Text('1,25×')),
            DropdownMenuItem(value: 1.5, child: Text('1,5×')),
            DropdownMenuItem(value: 2.0, child: Text('2×')),
          ],
          onChanged: _value.animationsEnabled
              ? (v) { if (v != null) _save(_value.copyWith(animationSpeed: v)); }
              : null,
        ),
      ),
      SwitchListTile(title: const Text('Показывать взрослый контент в обычных профилях'),
        value: _value.adultContentAllowed,
        onChanged: (v) => _save(_value.copyWith(adultContentAllowed: v))),
      const SizedBox(height: 10),
      const Text('Максимальный возрастной рейтинг для детского профиля'),
      Slider(value: _value.maxChildRating.toDouble(), min: 0, max: 18, divisions: 6,
        label: '${_value.maxChildRating}+',
        onChanged: (v) => setState(() => _value = _value.copyWith(maxChildRating: v.round())),
        onChangeEnd: (_) => _save(_value)),
      ListTile(title: const Text('Резервная копия настроек'),
        subtitle: const Text('Создаёт JSON-файл без паролей и PIN'),
        trailing: const Icon(Icons.backup), onTap: _backup),
      Card(child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Row(children: [
            Icon(Icons.health_and_safety_outlined),
            SizedBox(width: 8),
            Text('Диагностика', style: TextStyle(fontWeight: FontWeight.bold)),
          ]),
          const SizedBox(height: 6),
          const Text('Проверить подключение к Supabase и каталогу TMDB.'),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: _diagnosticsRunning ? null : _runDiagnostics,
            icon: _diagnosticsRunning
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.play_arrow),
            label: Text(_diagnosticsRunning ? 'Проверяем…' : 'Запустить диагностику'),
          ),
          if (_diagnosticsResult != null)
            Padding(padding: const EdgeInsets.only(top: 8), child: SelectableText(_diagnosticsResult!)),
        ]),
      )),
      ListTile(
        leading: const Icon(Icons.logout),
        title: const Text('Выйти из аккаунта'),
        subtitle: const Text('Завершить текущий сеанс'),
        onTap: _signOut,
      ),
      SwitchListTile(
        title: const Text('Автоматическая проверка обновлений'),
        subtitle: const Text('Проверять наличие новых версий автоматически по выбранному интервалу'),
        value: _value.autoUpdatesEnabled,
        onChanged: (v) => _save(_value.copyWith(autoUpdatesEnabled: v)),
      ),
      ListTile(
        title: const Text('Интервал автоматической проверки'),
        subtitle: const Text('Как часто KinoKino обращается к GitHub, пока приложение запущено'),
        trailing: DropdownButton<int>(
          value: _value.updateIntervalHours,
          items: const [
            DropdownMenuItem(value: 1, child: Text('1 час')),
            DropdownMenuItem(value: 3, child: Text('3 часа')),
            DropdownMenuItem(value: 6, child: Text('6 часов')),
            DropdownMenuItem(value: 12, child: Text('12 часов')),
            DropdownMenuItem(value: 24, child: Text('24 часа')),
            DropdownMenuItem(value: 48, child: Text('2 дня')),
            DropdownMenuItem(value: 168, child: Text('7 дней')),
          ],
          onChanged: _value.autoUpdatesEnabled
            ? (v) { if (v != null) _save(_value.copyWith(updateIntervalHours: v)); }
            : null,
        ),
      ),
      ListTile(
        title: const Text('Проверить обновления сейчас'),
        subtitle: Text(_checkingUpdates ? 'Связываемся с GitHub…' : 'Проверить наличие новой версии KinoKino'),
        trailing: _checkingUpdates
            ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.system_update_alt),
        onTap: _checkingUpdates ? null : _checkForUpdates,
      ),
      if (Platform.isAndroid && _downloadedApkPath != null) ...[
        const SizedBox(height: 8),
        FilledButton.icon(
          onPressed: _downloadingApk ? null : _installDownloadedAndroidApk,
          icon: const Icon(Icons.install_mobile),
          label: const Text('Повторить установку сохранённого APK'),
        ),
      ],
    ])),
  );
}
