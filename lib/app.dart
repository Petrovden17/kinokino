import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/scheduler.dart' show timeDilation;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'core/theme/app_theme.dart';
import 'screens/home_screen.dart';
import 'screens/auth_screen.dart';
import 'screens/zagonka_screen.dart';
import 'services/auth_service.dart';
import 'services/profile_service.dart';
import 'services/settings_service.dart';
import 'services/app_update_service.dart';
import 'services/beta_release_service.dart';

class KinoKinoApp extends StatefulWidget {
  const KinoKinoApp({super.key, this.tvMode = false});
  final bool tvMode;
  @override
  State<KinoKinoApp> createState() => _KinoKinoAppState();
}
class _KinoKinoAppState extends State<KinoKinoApp> with WidgetsBindingObserver {
  final ProfileService _profiles = ProfileService();
  final SettingsService _settings = SettingsService();
  final AppUpdateService _updates = AppUpdateService();
  final BetaReleaseService _betaReleases = BetaReleaseService();
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  final GlobalKey<ScaffoldMessengerState> _scaffoldMessengerKey = GlobalKey<ScaffoldMessengerState>();
  DateTime? _lastBackPress;
  bool _ready = false;
  bool _updatePromptShown = false;
  bool _betaPromptShown = false;
  bool _betaCheckAttempted = false;
  String? _profileEnsuredForUser;
  String? _localProfileEnsuredForUser;
  Timer? _updateTimer;
  bool _updateCheckRunning = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (!widget.tvMode && !kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
      ]);
    }
    _initializeServices();
  }

  Future<bool> _handleBackButton() async {
    if (widget.tvMode || kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return false;
    }

    // Let normal page navigation (movie details, settings, player, etc.) work.
    if (_navigatorKey.currentState?.canPop() ?? false) {
      _lastBackPress = null;
      return false;
    }

    final now = DateTime.now();
    final previous = _lastBackPress;
    if (previous != null && now.difference(previous) <= const Duration(seconds: 2)) {
      _lastBackPress = null;
      await SystemNavigator.pop();
      return true;
    }

    _lastBackPress = now;
    _scaffoldMessengerKey.currentState
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('Нажмите ещё раз для выхода'),
          duration: Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
          margin: EdgeInsets.fromLTRB(16, 0, 16, 16),
        ),
      );
    return true;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Android may suspend timers while the app is backgrounded; re-check promptly on return.
    if (state == AppLifecycleState.resumed) {
      _checkIfUpdateCheckDue();
    }
  }

  Future<void> _initializeServices() async {
    // Local storage is useful but must never hold the first screen hostage.
    // Some Android devices can stall while opening the Keystore/SharedPreferences.
    try {
      await _profiles.initialize().timeout(const Duration(seconds: 6));
    } catch (_) {
      // Continue with the in-memory/default profile state.
    }
    try {
      await _settings.initialize().timeout(const Duration(seconds: 6));
    } catch (_) {
      // Default settings are already available synchronously.
    }
    if (!mounted) return;
    setState(() => _ready = true);
    _scheduleUpdateChecks();
  }

  void _scheduleUpdateChecks() {
    if (defaultTargetPlatform != TargetPlatform.windows && defaultTargetPlatform != TargetPlatform.android) return;
    _checkIfUpdateCheckDue();
    _updateTimer?.cancel();
    _updateTimer = Timer.periodic(const Duration(minutes: 1), (_) => _checkIfUpdateCheckDue());
  }

  Future<void> _checkIfUpdateCheckDue() async {
    final settings = _settings.settings;
    if (_updateCheckRunning || _updatePromptShown || _betaPromptShown ||
        (!settings.autoUpdatesEnabled && !settings.betaUpdatesEnabled)) return;
    _updateCheckRunning = true;
    try {
      // Beta discovery is independent of the stable-update interval: users
      // should not wait hours after enabling beta updates.
      if (settings.betaUpdatesEnabled && !_betaCheckAttempted && mounted) {
        final prompted = await _checkForBetaUpdate();
        if (prompted) return;
      }
      final due = await _settings.isUpdateCheckDue(settings.updateIntervalHours);
      if (due && mounted && settings.autoUpdatesEnabled) {
        await _checkForUpdates();
      }
    } finally {
      _updateCheckRunning = false;
    }
  }

  Future<bool> _checkForBetaUpdate() async {
    if (_betaPromptShown || _betaCheckAttempted || !_settings.settings.betaUpdatesEnabled) return false;
    _betaCheckAttempted = true;
    try {
      final release = await _betaReleases.latest(
        installedBuild: AppUpdateService.currentBuild,
      );
      if (!mounted || release == null) return false;
      final tag = (release['tag_name'] ?? '').toString();
      if (tag.isEmpty) return false;

      final prefs = await SharedPreferences.getInstance();
      const promptedKey = 'kinokino_last_prompted_beta_tag';
      if (!mounted || prefs.getString(promptedKey) == tag) return false;

      final asset = release['beta_asset'];
      final url = asset is Map
          ? (asset['browser_download_url'] ?? '').toString()
          : '';
      // Do not remember a release until its APK URL is verified; otherwise a
      // temporarily incomplete GitHub response can hide this beta forever.
      if (url.isEmpty || !mounted) return false;
      await prefs.setString(promptedKey, tag);
      if (!mounted) return false;

      _betaPromptShown = true;
      final update = AppUpdateInfo(
        tag: tag,
        downloadUrl: url,
        notes: (release['body'] ?? '').toString(),
      );
      await showDialog<void>(
        context: context,
        barrierDismissible: true,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Доступна новая бета-версия KinoKino'),
          content: SingleChildScrollView(
            child: Text(
              'Найдена тестовая сборка $tag. Бета-версии могут содержать ошибки. '
              '${defaultTargetPlatform == TargetPlatform.android ? 'APK будет скачан, после чего Android попросит подтвердить установку.' : 'Архив будет скачан, затем приложение обновится и перезапустится.'}\\n\\n'
              '${update.notes.isEmpty ? 'Исправления и улучшения.' : update.notes}',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Позже'),
            ),
            FilledButton.icon(
              onPressed: () async {
                Navigator.pop(dialogContext);
                try {
                  if (defaultTargetPlatform == TargetPlatform.android) {
                    final path = await _updates.downloadAndroidApk(update);
                    final launched = await _updates.installAndroidApk(path);
                    if (!launched && mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('APK сохранён. Разреши установку приложений для KinoKino и повтори установку в настройках.'),
                        ),
                      );
                    }
                  } else {
                    await _updates.downloadAndInstall(update);
                  }
                } catch (e) {
                  if (!mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Не удалось установить бета-версию: $e')),
                  );
                }
              },
              icon: const Icon(Icons.science_outlined),
              label: const Text('Скачать и установить'),
            ),
          ],
        ),
      );
      return true;
    } catch (_) {
      // Beta discovery must never block normal app startup or stable updates.
      return false;
    }
  }

  Future<void> _checkForUpdates() async {
    if (_updatePromptShown) return;
    try {
      final update = await _updates.checkForUpdate();
      await _settings.markUpdateCheck();
      if (!mounted || update == null) return;
      _updatePromptShown = true;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Доступно обновление KinoKino'),
          content: SingleChildScrollView(child: Text(
            '${defaultTargetPlatform == TargetPlatform.android ? 'Найдена новая версия ${update.tag}. APK откроется для загрузки. После скачивания подтвердите установку.' : 'Найдена новая версия ${update.tag}. Приложение скачает её и перезапустится автоматически.'}\n\n${update.notes.isEmpty ? 'Исправления и улучшения.' : update.notes}',
          )),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Позже'),
            ),
            FilledButton.icon(
              onPressed: () async {
                Navigator.pop(dialogContext);
                try {
                  if (defaultTargetPlatform == TargetPlatform.android) {
                    final path = await _updates.downloadAndroidApk(update);
                    final launched = await _updates.installAndroidApk(path);
                    if (!launched && mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('APK сохранён. Разреши установку приложений для KinoKino и повтори установку в настройках.')),
                      );
                    }
                  } else {
                    await _updates.downloadAndInstall(update);
                  }
                } catch (e) {
                  if (!mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Не удалось выполнить обновление: $e')),
                  );
                }
              },
              icon: const Icon(Icons.download),
              label: Text(defaultTargetPlatform == TargetPlatform.android ? 'Скачать APK' : 'Обновить'),
            ),
          ],
        ),
      );
    } catch (_) {
      // Не мешаем запуску приложения, если GitHub временно недоступен.
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _updateTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _settings,
    builder: (context, _) {
      final settings = _settings.settings;
      timeDilation = settings.animationsEnabled ? 1 / settings.animationSpeed : 1.0;
      return MaterialApp(
    navigatorKey: _navigatorKey,
    scaffoldMessengerKey: _scaffoldMessengerKey,
    title: 'KinoKino',
    debugShowCheckedModeBanner: false,
    locale: Locale(settings.language),
    supportedLocales: const [Locale('ru'), Locale('en'), Locale('de')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: AppTheme.darkWithAccent(Color(settings.accentColorValue)),
    builder: (context, child) {
      final media = MediaQuery.of(context);
      return TickerMode(
        enabled: settings.animationsEnabled,
        child: MediaQuery(
          data: media.copyWith(disableAnimations: !settings.animationsEnabled || media.disableAnimations),
          child: BackButtonListener(
            onBackButtonPressed: _handleBackButton,
            child: child ?? const SizedBox.shrink(),
          ),
        ),
      );
    },
    home: const bool.fromEnvironment('KINO_PLAYER_SMOKE_TEST')
        ? const ZagonkaScreen(
            title: 'KinoKino Android player smoke test',
            kinopoiskId: 258687,
          )
        : StreamBuilder<AuthState>(
            stream: Supabase.instance.client.auth.onAuthStateChange,
            builder: (context, snapshot) {
              final user = Supabase.instance.client.auth.currentUser;
              if (user == null) return AuthScreen(tvMode: widget.tvMode);
              if (_profileEnsuredForUser != user.id) {
                _profileEnsuredForUser = user.id;
                AuthService().ensureProfile(user.id, user.userMetadata?['display_name'] as String?)
                  .catchError((_) { _profileEnsuredForUser = null; });
              }
              if (_localProfileEnsuredForUser != user.id) {
                _localProfileEnsuredForUser = user.id;
                _profiles.ensurePrimaryProfile(
                  user.id,
                  (user.userMetadata?['display_name'] as String?) ?? user.email?.split('@').first ?? 'Мой профиль',
                ).timeout(
                  const Duration(seconds: 8),
                  onTimeout: () {
                    // Show the actual home screen even if Android storage is slow.
                    // Profile creation can finish later; the profile page has a guest fallback.
                  },
                ).then((_) {
                  if (mounted) setState(() {});
                }).catchError((_) {
                  // A profile-storage failure must not leave the whole app blank.
                  if (mounted) setState(() {});
                });
              }
              // Never hold the authenticated user on a blank/loading page while
              // local secure storage or SharedPreferences initialize. HomeScreen
              // is rendered immediately; profile/settings hydration completes
              // asynchronously and triggers a rebuild when ready.
              return HomeScreen(
                profileService: _profiles,
                settingsService: _settings,
              );
            },
          ),
    );
    },
  );
}
