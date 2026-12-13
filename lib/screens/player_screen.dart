import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'dart:async';
import 'package:window_manager/window_manager.dart';
import 'package:video_player/video_player.dart';
import '../services/legal_source_service.dart';
import '../services/internet_archive_service.dart';

class PlayerScreen extends StatefulWidget {
  const PlayerScreen({super.key, required this.streamUrl, required this.title, this.variants = const [], this.preferredVideoQuality = 'auto', this.onChooseEpisode, this.onResolveEpisode, this.onResolveAudio, this.onResolveInitialSource, this.onResolveSiteStream, this.tvMode = false});
  final String streamUrl;
  final String title;
  final List<ArchiveVideoVariant> variants;
  final String preferredVideoQuality;
  final Future<Map<String, dynamic>?> Function()? onChooseEpisode;
  final Future<ArchiveVideo?> Function(Map<String, dynamic>)? onResolveEpisode;
  final Future<ArchiveVideo?> Function(String language)? onResolveAudio;
  final Future<ArchiveVideo?> Function()? onResolveInitialSource;
  final Future<Object?> Function()? onResolveSiteStream;
  final bool tvMode;

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  VideoPlayerController? _controller;
  String? _error;
  bool _busy = true;
  bool _fullscreen = false;
  double _speed = 1;
  bool _controlsVisible = true;
  BoxFit _videoFit = BoxFit.contain;
  Timer? _controlsTimer;
  late String _activeUrl;
  late String _activeTitle;
  late List<ArchiveVideoVariant> _activeVariants;
  String _activeAudioLanguage = 'auto';
  Map<String, String> _activeHttpHeaders = <String, String>{};
  bool _changingAudio = false;
  double? _scrubMs;
  bool _settingsVisible = false;
  bool _locked = false;

  ArchiveVideoVariant? _preferredVariant(List<ArchiveVideoVariant> variants, String preference) {
    if (variants.isEmpty || preference == 'auto') return null;
    final limit = int.tryParse(preference);
    if (limit == null) return null;
    final underLimit = variants.where((v) => v.height > 0 && v.height <= limit).toList()
      ..sort((a, b) => b.height.compareTo(a.height));
    if (underLimit.isNotEmpty) return underLimit.first;
    final available = variants.where((v) => v.height > 0).toList()
      ..sort((a, b) => a.height.compareTo(b.height));
    return available.isEmpty ? null : available.first;
  }

  @override
  void initState() {
    super.initState();
    _activeVariants = widget.variants;
    _activeUrl = _preferredVariant(_activeVariants, widget.preferredVideoQuality)?.url.toString() ?? widget.streamUrl;
    _activeTitle = widget.title;
    // Enter immersive landscape before starting any source lookup.
    // The first visible frame is the native KinoKino player, already fullscreen.
    _enterPlayerMode().then((_) {
      if (mounted) _initialize();
    });
    _scheduleControlsHide();
  }

  Future<void> _initialize({bool autoplay = true}) async {
    if (mounted) setState(() { _busy = true; _error = null; });
    VideoPlayerController? next;
    try {
      // The KinoKino player screen is already visible at this point.
      // Resolve the Kinopoisk → KinoKino.win source behind this native UI.
      if (_activeUrl.trim().isEmpty && widget.onResolveSiteStream != null) {
        try {
          final siteStream = await widget.onResolveSiteStream!()
              .timeout(const Duration(seconds: 65));
          if (!mounted) return;
          if (siteStream is String && siteStream.trim().isNotEmpty) {
            _activeUrl = siteStream.trim();
          } else if (siteStream is Map) {
            final rawUrl = siteStream['url']?.toString().trim() ?? '';
            final rawHeaders = siteStream['headers'];
            if (rawUrl.isNotEmpty) {
              _activeUrl = rawUrl;
              if (rawHeaders is Map) {
                _activeHttpHeaders = rawHeaders.map(
                  (key, value) => MapEntry(key.toString(), value.toString()),
                );
              }
            }
          }
        } catch (e) {
          debugPrint('[KinoKino] site source resolution failed; trying fallback: $e');
        }
      }
      // If the site did not expose a direct stream, continue with the
      // existing licensed fallback providers without closing the player UI.
      if (_activeUrl.trim().isEmpty && widget.onResolveInitialSource != null) {
        final source = await widget.onResolveInitialSource!()
            .timeout(const Duration(seconds: 55));
        if (!mounted) return;
        if (source == null) {
          setState(() {
            _busy = false;
            _error = 'Не удалось загрузить видео. Нажми «Повторить», чтобы попробовать снова.';
          });
          return;
        }
        _activeVariants = source.variants;
        _activeUrl = _preferredVariant(source.variants, widget.preferredVideoQuality)?.url.toString()
            ?? source.url.toString();
      }
      if (_activeUrl.trim().isEmpty) {
        throw StateError('Поток видео не получен');
      }
      final uri = LegalSourceService().validateAuthorizedStream(_activeUrl);
      next = VideoPlayerController.networkUrl(
        uri,
        httpHeaders: _activeHttpHeaders,
      );
      _controller = next;
      next.addListener(_onChanged);
      await next.initialize();
      await next.setLooping(false);
      if (!mounted) return;
      setState(() => _busy = false);
      if (autoplay) {
        await next.play();
        _scheduleControlsHide();
      }
    } catch (e) {
      next?.removeListener(_onChanged);
      await next?.dispose();
      if (identical(_controller, next)) _controller = null;
      if (mounted) setState(() { _error = _friendlyError(e); _busy = false; });
    }
  }

  void _onChanged() {
    if (!mounted) return;
    final value = _controller?.value;
    if (value?.hasError == true) {
      setState(() => _error = 'Не удалось воспроизвести видео во встроенном плеере.');
    } else {
      setState(() {});
    }
  }

  String _friendlyError(Object error) {
    final message = error.toString().toLowerCase();
    if (message.contains('https')) {
      return 'Источник видео не прошёл проверку безопасности.';
    }
    return 'Не удалось запустить видео во встроенном плеере. Возможно, формат или кодек не поддерживается.';
  }

  String _time(Duration d) {
    String two(int n) => n.toString().padLeft(2, '0');
    final h = d.inHours;
    final m = d.inMinutes.remainder(60);
    final s = d.inSeconds.remainder(60);
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }

  Future<void> _seek(Duration offset) async {
    final c = _controller;
    if (c == null || !c.value.isInitialized) return;
    final duration = c.value.duration;
    final target = c.value.position + offset;
    await c.seekTo(target < Duration.zero ? Duration.zero : target > duration ? duration : target);
  }

  Future<void> _selectQuality(ArchiveVideoVariant variant) async {
    if (variant.url.toString() == _activeUrl) return;
    final wasPlaying = _controller?.value.isPlaying ?? false;
    final previous = _controller;
    previous?.removeListener(_onChanged);
    _controller = null;
    await previous?.dispose();
    if (!mounted) return;
    setState(() {
      _activeUrl = variant.url.toString();
      _activeHttpHeaders = <String, String>{};
      _busy = true;
      _error = null;
    });
    await _initialize(autoplay: wasPlaying);
  }

  Future<void> _selectAudioLanguage(String language) async {
    final resolve = widget.onResolveAudio;
    if (resolve == null || language == _activeAudioLanguage || _changingAudio) return;
    setState(() => _changingAudio = true);
    try {
      final source = await resolve(language);
      if (!mounted) return;
      if (source == null) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Версия с выбранной озвучкой не найдена.')));
        return;
      }
      final wasPlaying = _controller?.value.isPlaying ?? true;
      final previous = _controller;
      previous?.removeListener(_onChanged);
      _controller = null;
      await previous?.dispose();
      if (!mounted) return;
      setState(() {
        _activeVariants = source.variants;
        _activeHttpHeaders = <String, String>{};
        _activeUrl = _preferredVariant(source.variants, widget.preferredVideoQuality)?.url.toString() ?? source.url.toString();
        _activeAudioLanguage = language;
        _busy = true;
        _error = null;
      });
      await _initialize(autoplay: wasPlaying);
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Не удалось переключить озвучку.')));
    } finally {
      if (mounted) setState(() => _changingAudio = false);
    }
  }
  Future<void> _selectEpisode() async {
    final choose = widget.onChooseEpisode;
    final resolve = widget.onResolveEpisode;
    if (choose == null || resolve == null) return;
    final episode = await choose();
    if (episode == null || !mounted) return;
    setState(() { _busy = true; _error = null; });
    final source = await resolve(episode);
    if (!mounted) return;
    if (source == null) {
      setState(() => _busy = false);
      return;
    }
    final wasPlaying = _controller?.value.isPlaying ?? true;
    final previous = _controller;
    previous?.removeListener(_onChanged);
    _controller = null;
    await previous?.dispose();
    if (!mounted) return;
    final season = (episode['season_number'] as num?)?.toInt() ?? 1;
    final number = (episode['episode_number'] as num?)?.toInt() ?? 1;
    final episodeName = (episode['name'] ?? 'Серия $number').toString();
    setState(() {
      _activeVariants = source.variants;
      _activeHttpHeaders = <String, String>{};
      _activeUrl = _preferredVariant(source.variants, widget.preferredVideoQuality)?.url.toString() ?? source.url.toString();
      _activeTitle = '${widget.title} · S${season.toString().padLeft(2, '0')}E${number.toString().padLeft(2, '0')} — $episodeName';
      _busy = true;
      _error = null;
    });
    await _initialize(autoplay: wasPlaying);
  }

  void _scheduleControlsHide() {
    _controlsTimer?.cancel();
    // Keep TV controls visible so D-pad focus never disappears.
    if (widget.tvMode) return;
    if (!_controlsVisible || _controller?.value.isPlaying != true) return;
    _controlsTimer = Timer(const Duration(milliseconds: 2500), () {
      if (mounted && _controller?.value.isPlaying == true) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _revealControls() {
    if (!_controlsVisible) setState(() => _controlsVisible = true);
    _scheduleControlsHide();
  }

  Future<void> _exitFullscreen() async {
    if (!_fullscreen) return;
    if (defaultTargetPlatform == TargetPlatform.windows) {
      await windowManager.setFullScreen(false);
    } else {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    if (mounted) {
      setState(() {
        _fullscreen = false;
        _controlsVisible = true;
      });
      _scheduleControlsHide();
    }
  }

  Future<void> _toggleFullscreen() async {
    final entering = !_fullscreen;
    if (defaultTargetPlatform == TargetPlatform.windows) {
      await windowManager.setFullScreen(entering);
    } else {
      await SystemChrome.setEnabledSystemUIMode(
        entering ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      );
    }
    if (mounted) {
      setState(() {
        _fullscreen = entering;
        _controlsVisible = true;
      });
      _scheduleControlsHide();
    }
  }

  Future<void> _enterPlayerMode() async {
    if (defaultTargetPlatform == TargetPlatform.android) {
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      if (mounted) setState(() => _fullscreen = true);
    } else if (defaultTargetPlatform == TargetPlatform.windows) {
      await windowManager.setFullScreen(true);
      if (mounted) setState(() => _fullscreen = true);
    }
  }

  @override
  void dispose() {
    _controlsTimer?.cancel();
    if (_fullscreen && defaultTargetPlatform == TargetPlatform.windows) {
      windowManager.setFullScreen(false);
    } else if (_fullscreen && defaultTargetPlatform == TargetPlatform.android) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
    }
    _controller?.removeListener(_onChanged);
    _controller?.dispose();
    super.dispose();
  }

  Widget _control(IconData icon, String tooltip, VoidCallback? action, {double size = 34}) {
    return IconButton(
      tooltip: tooltip,
      onPressed: action,
      iconSize: size,
      color: Colors.white,
      style: IconButton.styleFrom(
        backgroundColor: Colors.black54,
        shape: const CircleBorder(),
        focusColor: widget.tvMode ? const Color(0x99FFD21F) : null,
      ),
      icon: Icon(icon),
    );
  }

  KeyEventResult _handleRemoteKey(FocusNode node, KeyEvent event) {
    if (!widget.tvMode || event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.mediaPlayPause) {
      if (_controller?.value.isPlaying == true) {
        _controller?.pause();
      } else {
        _controller?.play();
      }
      _revealControls();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.mediaPlay) {
      _controller?.play();
      _revealControls();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.mediaPause) {
      _controller?.pause();
      _revealControls();
      return KeyEventResult.handled;
    }
    if (!_controlsVisible && key == LogicalKeyboardKey.arrowLeft) {
      _seek(const Duration(seconds: -10));
      _revealControls();
      return KeyEventResult.handled;
    }
    if (!_controlsVisible && key == LogicalKeyboardKey.arrowRight) {
      _seek(const Duration(seconds: 10));
      _revealControls();
      return KeyEventResult.handled;
    }
    if (!_controlsVisible &&
        (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.select)) {
      _revealControls();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    final value = c?.value;
    final ready = value?.isInitialized == true;
    final duration = ready ? value!.duration : Duration.zero;
    final position = ready ? value!.position : Duration.zero;
    final totalMs = duration.inMilliseconds;
    final currentMs = totalMs <= 0
        ? 0.0
        : (_scrubMs ?? position.inMilliseconds.toDouble()).clamp(0, totalMs).toDouble();
    final wide = MediaQuery.sizeOf(context).width > 700;

    Widget topIcon(IconData icon, String hint, VoidCallback action) => IconButton(
      tooltip: hint, onPressed: action, color: Colors.white, iconSize: wide ? 27 : 23,
      icon: Icon(icon),
    );

    Widget settingRow(IconData icon, String title, String subtitle, Widget trailing, {VoidCallback? onTap}) =>
      InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(children: [
            Icon(icon, color: Colors.white, size: 23),
            const SizedBox(width: 14),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(color: Colors.white, fontSize: 15)),
              const SizedBox(height: 3),
              Text(subtitle, style: const TextStyle(color: Colors.white60, fontSize: 13)),
            ])),
            trailing,
          ]),
        ),
      );

    final settingsPanel = AnimatedPositioned(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
      top: wide ? 22 : 12,
      right: _settingsVisible ? 14 : -360,
      bottom: wide ? 22 : 12,
      width: wide ? 320 : 286,
      child: IgnorePointer(
        ignoring: !_settingsVisible,
        child: AnimatedOpacity(
          opacity: _settingsVisible ? 1 : 0,
          duration: const Duration(milliseconds: 160),
          child: Material(
            color: const Color(0xF21A1B1F),
            borderRadius: BorderRadius.circular(20),
            clipBehavior: Clip.antiAlias,
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 8, 8),
                child: Row(children: [
                  const Expanded(child: Text('Настройки', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600))),
                  IconButton(onPressed: () => setState(() => _settingsVisible = false),
                    icon: const Icon(Icons.close, color: Colors.white70)),
                ]),
              ),
              const Divider(height: 1, color: Colors.white12),
              if (_activeVariants.isNotEmpty)
                settingRow(Icons.hd_outlined, 'Качество',
                  _activeVariants.firstWhere((v) => v.url.toString() == _activeUrl, orElse: () => _activeVariants.first).label,
                  const Icon(Icons.chevron_right, color: Colors.white70),
                  onTap: () => showModalBottomSheet<void>(
                    context: context, backgroundColor: const Color(0xFF202126),
                    builder: (ctx) => SafeArea(child: ListView(shrinkWrap: true, children: [
                      const ListTile(title: Text('Качество видео', style: TextStyle(color: Colors.white))),
                      ..._activeVariants.map((v) => ListTile(
                        leading: const Icon(Icons.hd_outlined, color: Colors.white70),
                        title: Text(v.label, style: const TextStyle(color: Colors.white)),
                        trailing: v.url.toString() == _activeUrl ? const Icon(Icons.check, color: Color(0xFFFF1744)) : null,
                        onTap: () { Navigator.pop(ctx); _selectQuality(v); },
                      )),
                    ])),
                  )),
              if (widget.onResolveAudio != null)
                settingRow(Icons.volume_up, 'Аудиодорожка',
                  _activeAudioLanguage == 'ru' ? 'Русский' : _activeAudioLanguage == 'original' ? 'Оригинал' : 'Автоматически',
                  const Icon(Icons.chevron_right, color: Colors.white70),
                  onTap: () => showModalBottomSheet<void>(
                    context: context, backgroundColor: const Color(0xFF202126),
                    builder: (ctx) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const ListTile(title: Text('Аудиодорожка', style: TextStyle(color: Colors.white))),
                      for (final item in const [('auto', 'Автоматически'), ('ru', 'Русский'), ('original', 'Оригинал')])
                        ListTile(title: Text(item.$2, style: const TextStyle(color: Colors.white)),
                          trailing: _activeAudioLanguage == item.$1 ? const Icon(Icons.check, color: Color(0xFFFF1744)) : null,
                          onTap: () { Navigator.pop(ctx); _selectAudioLanguage(item.$1); }),
                    ])),
                  )),
              settingRow(Icons.subtitles_outlined, 'Субтитры', 'Недоступны для этого источника',
                const Icon(Icons.chevron_right, color: Colors.white70),
                onTap: () => ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Этот источник не передаёт дорожки субтитров.')))),
              settingRow(Icons.speed, 'Скорость воспроизведения', '${_speed.toStringAsFixed(1)}x',
                const Icon(Icons.chevron_right, color: Colors.white70),
                onTap: () => showModalBottomSheet<void>(
                  context: context, backgroundColor: const Color(0xFF202126),
                  builder: (ctx) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const ListTile(title: Text('Скорость воспроизведения', style: TextStyle(color: Colors.white))),
                    for (final speed in [0.5, 0.75, 1.0, 1.25, 1.5, 2.0])
                      ListTile(title: Text('${speed}x', style: const TextStyle(color: Colors.white)),
                        trailing: _speed == speed ? const Icon(Icons.check, color: Color(0xFFFF1744)) : null,
                        onTap: () async { Navigator.pop(ctx); await c?.setPlaybackSpeed(speed); if (mounted) setState(() => _speed = speed); }),
                  ])),
                )),
              const Spacer(),
              const Divider(height: 1, color: Colors.white12),
              settingRow(Icons.flag_outlined, 'Пожаловаться', 'Сообщить о проблеме',
                const SizedBox.shrink(), onTap: () => ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Форма жалобы появится в следующем обновлении.')))),
            ]),
          ),
        ),
      ),
    );

    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        top: false, bottom: false,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            if (_locked) return;
            if (_settingsVisible) {
              setState(() => _settingsVisible = false);
            } else {
              _revealControls();
            }
          },
          child: Stack(fit: StackFit.expand, children: [
            if (ready && c != null)
              Center(child: FittedBox(
                fit: _videoFit,
                child: SizedBox(
                  width: value!.size.width > 0 ? value.size.width : 1280,
                  height: value.size.height > 0 ? value.size.height : 720,
                  child: VideoPlayer(c),
                ),
              ))
            else
              const ColoredBox(color: Color(0xFF050608)),
            if (!ready && _error == null)
              Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.movie_creation_outlined, color: Colors.white24, size: 54),
                const SizedBox(height: 18),
                const SizedBox(width: 34, height: 34,
                  child: CircularProgressIndicator(strokeWidth: 2.5, color: Color(0xFFFF1744))),
                const SizedBox(height: 14),
                Text(_activeUrl.isEmpty ? 'Поиск источников видео…' : 'Подключаем видеопоток…',
                  style: const TextStyle(color: Colors.white70, fontSize: 14)),
              ])),
            if (ready && value!.isBuffering)
              const Center(child: SizedBox(width: 34, height: 34,
                child: CircularProgressIndicator(strokeWidth: 2.5, color: Color(0xFFFF1744)))),
            if (_error != null)
              Center(child: Container(
                constraints: const BoxConstraints(maxWidth: 420),
                margin: const EdgeInsets.all(24), padding: const EdgeInsets.all(22),
                decoration: BoxDecoration(color: const Color(0xEE17181C), borderRadius: BorderRadius.circular(18)),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.error_outline, color: Colors.orange, size: 44),
                  const SizedBox(height: 12),
                  Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white)),
                  const SizedBox(height: 14),
                  FilledButton.icon(onPressed: _initialize, icon: const Icon(Icons.refresh), label: const Text('Повторить')),
                ]),
              )),
            if (_controlsVisible && !_locked) ...[
              Positioned(top: 0, left: 0, right: 0, child: IgnorePointer(
                ignoring: false,
                child: DecoratedBox(
                  decoration: const BoxDecoration(gradient: LinearGradient(
                    begin: Alignment.topCenter, end: Alignment.bottomCenter,
                    colors: [Colors.black87, Colors.black45, Colors.transparent])),
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(wide ? 26 : 12, 12, wide ? 26 : 12, 34),
                    child: Row(children: [
                      topIcon(Icons.arrow_back, 'Назад', () => Navigator.of(context).maybePop()),
                      const SizedBox(width: 12),
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(_activeTitle, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600)),
                        const SizedBox(height: 2),
                        const Text('Воспроизведение', style: TextStyle(color: Colors.white70, fontSize: 13)),
                      ])),
                      topIcon(Icons.cast, 'Трансляция', () => ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Трансляция пока не поддерживается.')))),
                      topIcon(Icons.subtitles_outlined, 'Субтитры', () => setState(() => _settingsVisible = true)),
                      topIcon(Icons.settings_outlined, 'Настройки', () => setState(() => _settingsVisible = !_settingsVisible)),
                      topIcon(Icons.fullscreen, 'Полный экран', _toggleFullscreen),
                    ]),
                  ),
                ),
              )),
              Positioned(left: 0, right: 0, bottom: 0, child: DecoratedBox(
                decoration: const BoxDecoration(gradient: LinearGradient(
                  begin: Alignment.bottomCenter, end: Alignment.topCenter,
                  colors: [Colors.black87, Colors.black54, Colors.transparent])),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(wide ? 28 : 12, 38, wide ? 28 : 12, 14),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Align(alignment: Alignment.centerLeft, child: Text(
                      ready ? '${_time(position)} / ${_time(duration)}' : '00:00 / --:--',
                      style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w500))),
                    SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 4,
                        activeTrackColor: const Color(0xFFFF1744),
                        inactiveTrackColor: Colors.white38,
                        thumbColor: const Color(0xFFFF1744),
                        overlayColor: const Color(0x33FF1744),
                        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                        overlayShape: const RoundSliderOverlayShape(overlayRadius: 14)),
                      child: Slider(
                        min: 0, max: totalMs > 0 ? totalMs.toDouble() : 1,
                        value: totalMs > 0 ? currentMs : 0,
                        onChanged: totalMs <= 0 ? null : (ms) {
                          setState(() => _scrubMs = ms); _revealControls();
                        },
                        onChangeEnd: totalMs <= 0 ? null : (ms) async {
                          await c?.seekTo(Duration(milliseconds: ms.round()));
                          if (mounted) setState(() => _scrubMs = null);
                        },
                      ),
                    ),
                    Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                      IconButton(onPressed: () => setState(() => _locked = true),
                        color: Colors.white, icon: const Icon(Icons.lock_open_outlined)),
                      IconButton(onPressed: () => _seek(const Duration(seconds: -10)),
                        color: Colors.white, iconSize: wide ? 34 : 28, icon: const Icon(Icons.replay_10)),
                      IconButton(onPressed: !ready ? null : () async {
                        if (value!.isPlaying) { await c?.pause(); } else { await c?.play(); }
                        _revealControls();
                      }, color: Colors.white, iconSize: wide ? 54 : 44,
                        icon: Icon(value?.isPlaying == true ? Icons.pause : Icons.play_arrow)),
                      IconButton(onPressed: () => _seek(const Duration(seconds: 10)),
                        color: Colors.white, iconSize: wide ? 34 : 28, icon: const Icon(Icons.forward_10)),
                      IconButton(onPressed: () => setState(() => _settingsVisible = !_settingsVisible),
                        color: Colors.white, icon: const Icon(Icons.tune)),
                    ]),
                  ]),
                ),
              )),
            ],
            if (_locked)
              Positioned(left: 14, bottom: 18, child: IconButton(
                onPressed: () => setState(() { _locked = false; _controlsVisible = true; }),
                color: Colors.white, iconSize: 30, icon: const Icon(Icons.lock_outline))),
            settingsPanel,
          ]),
        ),
      ),
    );
  }
}
