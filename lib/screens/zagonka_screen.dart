import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview_forge/flutter_inappwebview_forge.dart';

import '../services/ad_filter_engine.dart';

class ZagonkaScreen extends StatefulWidget {
  const ZagonkaScreen({
    super.key,
    required this.title,
    this.kinopoiskId,
    this.isSeries = false,
    this.tvMode = false,
  });

  final String title;
  final int? kinopoiskId;
  final bool isSeries;
  final bool tvMode;

  @override
  State<ZagonkaScreen> createState() => _ZagonkaScreenState();
}

class _ZagonkaScreenState extends State<ZagonkaScreen> {
  InAppWebViewController? _bootstrapController;
  InAppWebViewController? _activePlayerController;
  Timer? _tvControlsTimer;
  Timer? _tvPointerTimer;
  Timer? _connectionWatchdog;
  Timer? _kinopoiskRedirectTimer;
  Timer? _resolverDeadlineTimer;
  bool _fixtyFluxFallbackUsed = false;
  bool _tvControlsVisible = true;
  bool _tvPlayerReady = false;
  double _tvPlaybackSpeed = 1.0;
  bool _tvPointerVisible = false;
  Offset _tvPointerPosition = const Offset(0.5, 0.5);
  bool _pageLoaded = false;
  bool _redirectedFromKinopoisk = false;
  bool _playerLoading = false;
  bool _nativeStreamCaptured = false;
  bool _sitePlayerVisible = false;
  bool _playerWindowOpened = false;
  int? _playerWindowId;
  bool _isFullscreen = false;
  int _sourceAttemptIndex = 0;
  int _playerCheckToken = 0;
  String? _error;
  final Expando<String> _sourceUrlByController = Expando<String>('kinoSourceUrl');

  @override
  void initState() {
    super.initState();
    // Keep the resolver alive while the provider builds its player. Some
    // redirect/player pages take longer than a fixed timeout; never close the
    // native player or reset its orientation just because detection is late.
    _connectionWatchdog = Timer.periodic(const Duration(seconds: 35), (_) {
      if (!mounted || _nativeStreamCaptured || _sitePlayerVisible) return;
      final controller = _bootstrapController;
      if (controller != null && _pageLoaded) {
        debugPrint('[KinoKino] player still not exposed; continuing source detection');
        _schedulePlayerCheck(controller, Duration.zero);
      } else {
        debugPrint('[KinoKino] waiting for Kinopoisk redirect/page load');
      }
    });
    // Do not leave a transparent WebView route stacked above the native
    // player after PlayerScreen's own 45-second source-resolution timeout.
    _resolverDeadlineTimer = Timer(const Duration(seconds: 42), () {
      if (!mounted || _nativeStreamCaptured || _sitePlayerVisible) return;
      debugPrint('[KinoKino] resolver deadline reached; returning control to native source fallback');
      Navigator.of(context).maybePop(false);
    });
    AdFilterEngine.instance.initialize().then((_) {
      debugPrint('[KinoKino] network filter engine ready: ${AdFilterEngine.instance.ruleCount} rules');
    }).catchError((Object error) {
      debugPrint('[KinoKino] filter-list initialization failed: $error');
    });
  }

  // KinoKino.win is the only website-first source. If its player cannot be
  // detected, return to MediaDetailsScreen so the legal native providers run.
  static const List<String> _playerSourceHosts = <String>[
    'www.kinokino.win',
  ];

  WebUri _urlForSource(int index) {
    final id = widget.kinopoiskId;
    final host = _playerSourceHosts[index];
    if (id == null || id <= 0) return WebUri('https://$host/');
    if (host == 'kinobox.tv') {
      final type = widget.isSeries ? 'serials' : 'films';
      return WebUri('https://kinobox.tv/#/$type/$id');
    }
    final type = widget.isSeries ? 'series' : 'film';
    return WebUri('https://$host/$type/$id/');
  }

  WebUri get _pageUrl => _urlForSource(_sourceAttemptIndex);

  WebUri get _kinopoiskUrl {
    final id = widget.kinopoiskId;
    if (id == null || id <= 0) return _pageUrl;
    final type = widget.isSeries ? 'series' : 'film';
    return WebUri('https://www.kinopoisk.ru/$type/$id/');
  }

  bool _isKinopoiskUrl(WebUri? url) {
    final host = Uri.tryParse(url?.toString() ?? '')?.host ?? '';
    return host == 'kinopoisk.ru' || host.endsWith('.kinopoisk.ru');
  }

  Future<void> _redirectToKinoKino(InAppWebViewController controller) async {
    if (_redirectedFromKinopoisk || !mounted) return;
    _redirectedFromKinopoisk = true;
    _pageLoaded = false;
    debugPrint('[KinoKino] Kinopoisk ID resolved; opening $_pageUrl');
    await controller.loadUrl(urlRequest: URLRequest(url: _pageUrl));
  }

  // The expected Kinopoisk redirect normally leads to fixtyflux.cfd. If
  // Kinopoisk hangs or returns an HTTP/network error, use the same media path
  // directly instead of leaving the resolver waiting forever.
  Future<void> _fallbackFromKinopoisk(String reason) async {
    if (!mounted || _fixtyFluxFallbackUsed || _nativeStreamCaptured || _sitePlayerVisible) return;
    final id = widget.kinopoiskId;
    if (id == null || id <= 0) {
      await _tryNextPlayerSource('Kinopoisk failed: $reason');
      return;
    }
    _fixtyFluxFallbackUsed = true;
    _kinopoiskRedirectTimer?.cancel();
    final type = widget.isSeries ? 'series' : 'film';
    final current = await _bootstrapController?.getUrl();
    final currentUri = Uri.tryParse(current?.toString() ?? '');
    final query = currentUri != null && _isKinopoiskUrl(WebUri(currentUri.toString()))
        ? currentUri.hasQuery ? '?${currentUri.query}' : ''
        : '';
    final target = WebUri('https://fixtyflux.cfd/$type/$id/$query');
    debugPrint('[KinoKino] Kinopoisk redirect fallback ($reason) -> $target');
    _pageLoaded = false;
    await _bootstrapController?.loadUrl(urlRequest: URLRequest(url: target));
  }

  void _scheduleKinopoiskRedirectFallback() {
    _kinopoiskRedirectTimer?.cancel();
    _kinopoiskRedirectTimer = Timer(const Duration(seconds: 18), () {
      if (!mounted || _fixtyFluxFallbackUsed || _pageLoaded || _sitePlayerVisible) return;
      _fallbackFromKinopoisk('redirect timeout');
    });
  }

  Future<void> _selectPlayerSource(int index) async {
    if (!mounted || index < 0 || index >= _playerSourceHosts.length ||
        index == _sourceAttemptIndex) return;
    _playerCheckToken++;
    setState(() {
      _sitePlayerVisible = false;
      _sourceAttemptIndex = index;
      _playerWindowId = null;
      _playerWindowOpened = false;
      _activePlayerController = null;
      _pageLoaded = false;
      _playerLoading = false;
      _tvPlayerReady = false;
      _tvControlsVisible = true;
      _error = null;
    });
    await _leaveFullscreen();
    await _bootstrapController?.loadUrl(
      urlRequest: URLRequest(url: _urlForSource(index)),
    );
  }

  Future<void> _tryNextPlayerSource(String reason) async {
    if (!mounted) return;
    _playerCheckToken++;
    final nextIndex = _sourceAttemptIndex + 1;
    if (nextIndex >= _playerSourceHosts.length) {
      debugPrint('[KinoKino] KinoKino.win player unavailable: $reason; returning to legal providers');
      await _leaveFullscreen();
      if (mounted) Navigator.of(context).pop(false);
      return;
    }
    debugPrint('[KinoKino] player missing (' + reason + '), switching to ' + _playerSourceHosts[nextIndex]);
    setState(() {
      _sitePlayerVisible = false;
      _sourceAttemptIndex = nextIndex;
      _pageLoaded = false;
      _playerLoading = false;
      _tvPlayerReady = false;
      _tvControlsVisible = true;
      _playerWindowId = null;
      _playerWindowOpened = false;
      _error = null;
    });
    await _bootstrapController?.loadUrl(
      urlRequest: URLRequest(url: _urlForSource(nextIndex)),
    );
  }

  void _schedulePlayerCheck(InAppWebViewController controller, Duration delay) {
    final token = ++_playerCheckToken;
    Future<void>.delayed(delay, () async {
      if (!mounted || token != _playerCheckToken) return;
      const probe = r"""
        (() => {
          const visible = (el) => {
            const r = el.getBoundingClientRect();
            const s = getComputedStyle(el);
            return r.width > 100 && r.height > 60 && s.display !== 'none' &&
              s.visibility !== 'hidden' && Number(s.opacity) > 0;
          };
          const hasPlayer = Array.from(document.querySelectorAll('video,iframe')).some((el) => {
            if (!visible(el)) return false;
            if (el.tagName === 'VIDEO') {
              return !!(el.currentSrc || el.src) &&
                (el.readyState > 0 || el.videoWidth > 0 || el.videoHeight > 0);
            }
            const raw = el.src || '';
            if (!raw || /^(about:blank|javascript:)/i.test(raw)) return false;
            try {
              const u = new URL(raw, location.href);
              if (u.origin === location.origin ||
                  /(^|\\.)kinokino\\.win$/i.test(u.hostname)) return false;
              const hints = [u.hostname, u.pathname, u.search, el.title || '',
                el.id || '', typeof el.className === 'string' ? el.className : '']
                .join(' ').toLowerCase();
              if (/doubleclick|adservice|analytics|metrika|captcha|banner|reklam|advert|popunder|tracker|promo|sponsor/i.test(hints)) return false;
              const rect = el.getBoundingClientRect();
              const playerHint = /player|video|embed|stream|kodik|alloha|collaps|videocdn|kinogo|movie|watch/i.test(hints);
              const largeFrame = rect.width >= Math.min(320, innerWidth * 0.55) &&
                rect.height >= Math.min(180, innerHeight * 0.35);
              return playerHint || largeFrame;
            } catch (_) { return false; }
          });
          const text = (document.body?.innerText || '').toLowerCase();
          const notFound = /ничего не найдено|фильм не найден|сериал не найден|материал не найден|контент не найден|страница не найдена|404|not found|no results/i.test(text);
          const hasLaunch = Array.from(document.querySelectorAll('a,button,[role="button"],input[type="button"],input[type="submit"]')).some((el) => {
            const t = ((el.innerText || el.value || el.getAttribute('aria-label') || '') + ' ' + (el.getAttribute('title') || '')).toLowerCase();
            return visible(el) && /смотреть|watch|play|воспроизвести|запустить/.test(t);
          });
          return hasPlayer ? 2 : (notFound ? 0 : (hasLaunch ? 1 : 3));
        })();
      """;
      try {
        final result = await controller.evaluateJavascript(source: probe);
        final state = int.tryParse(result.toString()) ?? -1;
        if (state == 2) return;
        if (state == 0) {
          // A definitive "not found" response is different from a player
          // that is still being injected by the redirected site.
          await _tryNextPlayerSource('source reports no matching title');
        } else {
          // Do not abandon the source after one probe. The redirect target
          // may inject its launch button/player asynchronously.
          debugPrint('[KinoKino] player not ready yet (state=$state, loading=$_playerLoading); retrying detection');
          _schedulePlayerCheck(controller, const Duration(seconds: 8));
        }
      } catch (e) {
        debugPrint('[KinoKino] player availability check failed: $e');
      }
    });
  }

  bool _isAdvertisingUrl(String? rawUrl) {
    if (rawUrl == null || rawUrl.isEmpty) return false;
    final uri = Uri.tryParse(rawUrl);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) return false;
    final host = uri.host.toLowerCase();
    const adHosts = <String>[
      'doubleclick.net', 'googlesyndication.com', 'googleadservices.com',
      'adnxs.com', 'taboola.com', 'outbrain.com', 'mgid.com', 'popads.net',
      'popcash.net', 'exoclick.com', 'propellerads.com', 'trafficjunky.net',
      'adsterra.com', 'pushground.com', 'onclicka.com', 'clickadu.com',
      'hilltopads.com', 'admaven.com', 'juicyads.com', 'adf.ly',
      'trafficstars.com', 'adroll.com', 'criteo.com', 'smartadserver.com',
      'adfox.ru', 'adfox.yandex.ru', 'an.yandex.ru',
      'yandexadexchange.net', 'adriver.ru', 'adriver.com',
      'adriver-sync.com', 'adriver-serv.ru',
    ];
    if (adHosts.any((domain) => domain.trim().isNotEmpty &&
        (host == domain.trim() || host.endsWith('.${domain.trim()}')))) {
      return true;
    }
    final pathParts = uri.path.toLowerCase().split('/');
    const adPathParts = <String>{
      'ad', 'ads', 'adserver', 'adservice', 'banner', 'banners',
      'popunder', 'vast', 'vpaid',
    };
    if (pathParts.any(adPathParts.contains)) return true;
    const adQueryKeys = <String>{'adtag', 'ad_tag', 'vast', 'vpaid', 'advertising'};
    return uri.queryParameters.keys.any((key) => adQueryKeys.contains(key.toLowerCase()));
  }

  bool _isAllowedPlayerMainFrameUrl(String? rawUrl) {
    if (rawUrl == null || rawUrl.isEmpty) return false;
    final uri = Uri.tryParse(rawUrl);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return false;
    }
    final host = uri.host.toLowerCase();
    // KinoKino's current redirect destination. Keep the original URL redirect
    // chain intact instead of forcing navigation back to kinokino.win.
    if (host == 'fixtyflux.cfd' || host.endsWith('.fixtyflux.cfd')) {
      return true;
    }
    return _playerSourceHosts.any((source) {
      final domain = source.startsWith('www.') ? source.substring(4) : source;
      return host == domain || host.endsWith('.$domain');
    });
  }

  void _maybeCaptureDirectMediaRequest(WebResourceRequest request) {
    if (!mounted || _nativeStreamCaptured ||
        (!_playerLoading && !_sitePlayerVisible) ||
        request.isForMainFrame == true) return;
    final uri = Uri.tryParse(request.url.toString());
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty ||
        _isAdvertisingUrl(uri.toString())) return;
    final mediaPath = uri.path.toLowerCase();
    final mediaQuery = uri.query.toLowerCase();
    final isMedia = RegExp(r'\.(m3u8|mpd|mp4)  final Set<String> _loggedBlockedAdResources = <String>{};

  WebResourceResponse? _interceptAdResource(
    InAppWebViewController controller,
    WebResourceRequest request,
  ) {
    if (defaultTargetPlatform != TargetPlatform.android) return null;

    _maybeCaptureDirectMediaRequest(request);
    final rawUrl = request.url.toString();
    final sourceUrl = _sourceUrlByController[controller] ?? _pageUrl.toString();
    if (request.isForMainFrame == true) {
      // Track the active document, but do not restrict legitimate player
      // provider domains: some sources redirect through their own domains.
      _sourceUrlByController[controller] = rawUrl;
    }
    final builtInBlocked = _isAdvertisingUrl(rawUrl);
    final isTrustedRedirect = request.isForMainFrame == true &&
        _isAllowedPlayerMainFrameUrl(rawUrl);
    final listBlocked = !isTrustedRedirect && AdFilterEngine.instance.shouldBlock(
      rawUrl: rawUrl,
      sourceUrl: sourceUrl,
      isMainFrame: request.isForMainFrame ?? false,
      headers: request.headers,
    );
    if (!builtInBlocked && !listBlocked) return null;

    final uri = Uri.tryParse(rawUrl);
    if (uri != null && _loggedBlockedAdResources.length < 500) {
      final safePath =
          uri.path.length > 180 ? uri.path.substring(0, 180) : uri.path;
      final key = '${uri.host}$safePath';
      if (_loggedBlockedAdResources.add(key)) {
        debugPrint(listBlocked && !builtInBlocked
            ? '[KinoKino][FILTER_LIST_BLOCK] $key'
            : '[KinoKino][BLOCKED_AD] $key');
      }
    }

    return WebResourceResponse(
      contentType: '',
      contentEncoding: 'utf-8',
      data: Uint8List(0),
      statusCode: 204,
      reasonPhrase: 'No Content',
      headers: const <String, String>{
        'Cache-Control': 'no-store, max-age=0',
        'Content-Length': '0',
      },
    );
  }

  List<ContentBlocker> get _adContentBlockers => [
        // Block common ad networks, trackers and pop-under delivery hosts.
        ContentBlocker(
          trigger: ContentBlockerTrigger(
            urlFilter: r".*://([^/]*\.)?(doubleclick\.net|googlesyndication\.com|googleadservices\.com|adservice\.google\.[^/]+|adnxs\.com|taboola\.com|outbrain\.com|mgid\.com|popads\.net|popcash\.net|exoclick\.com|propellerads\.com|trafficjunky\.net|adsterra\.com|pushground\.com|onclicka\.com|clickadu\.com|hilltopads\.com|admaven\.com|adfox\.ru|adfox\.yandex\.ru|an\.yandex\.ru|yandexadexchange\.net|adriver\.ru|adriver\.com|adriver-sync\.com|adriver-serv\.ru)(/|$).*",
          ),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        // Common ad and tracking endpoints; deliberately avoid generic video/media URLs.
        ContentBlocker(
          trigger: ContentBlockerTrigger(
            urlFilter: r".*://[^/]+/(ads?|adserver|adservice|banner|popunder|track|pixel)(/|\?|$).*",
          ),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
      ];

  UnmodifiableListView<UserScript> get _popupGuardScripts =>
      UnmodifiableListView<UserScript>([
        UserScript(
          injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
          forMainFrameOnly: false,
          source: r"""
            (() => {
              const denyPopup = () => null;
              try {
                Object.defineProperty(window, 'open', {
                  configurable: false,
                  enumerable: true,
                  writable: false,
                  value: denyPopup
                });
              } catch (_) {
                try { window.open = denyPopup; } catch (_) {}
              }
              const blockBlankTarget = (event) => {
                const link = event.target && event.target.closest
                  ? event.target.closest('a[target="_blank"],area[target="_blank"]')
                  : null;
                if (!link) return;
                event.preventDefault();
                event.stopImmediatePropagation();
              };
              if (window.__kinoTvPointerBridgeInstalled !== true) {
                window.__kinoTvPointerBridgeInstalled = true;
                window.addEventListener('message', (event) => {
                  const data = event.data;
                  if (!data || data.channel !== 'kino-tv-pointer' ||
                      !Number.isFinite(data.x) || !Number.isFinite(data.y)) return;
                  const x = Math.max(0, Math.min(1, data.x)) * window.innerWidth;
                  const y = Math.max(0, Math.min(1, data.y)) * window.innerHeight;
                  const target = document.elementFromPoint(x, y);
                  if (!target) return;
                  const options = {bubbles:true, cancelable:true, view:window, clientX:x, clientY:y};
                  try { target.dispatchEvent(new PointerEvent('pointerdown', {...options, pointerId:1, pointerType:'mouse', isPrimary:true, buttons:1})); } catch (_) {}
                  try { target.dispatchEvent(new MouseEvent('mousedown', {...options, buttons:1})); } catch (_) {}
                  try { target.dispatchEvent(new PointerEvent('pointerup', {...options, pointerId:1, pointerType:'mouse', isPrimary:true, buttons:0})); } catch (_) {}
                  try { target.dispatchEvent(new MouseEvent('mouseup', {...options, buttons:0})); } catch (_) {}
                  target.dispatchEvent(new MouseEvent('click', options));
                });
              }
              if (window.__kinoTvControlBridgeInstalled !== true) {
                window.__kinoTvControlBridgeInstalled = true;
                window.addEventListener('message', (event) => {
                  const data = event.data; if (!data || data.channel !== 'kino-tv-player') return;
                  document.querySelectorAll('video').forEach((video) => { try {
                    if (data.action === 'playPause') video.paused ? video.play() : video.pause();
                    if (data.action === 'seekBack') video.currentTime = Math.max(0, video.currentTime - 10);
                    if (data.action === 'seekForward') video.currentTime = Math.min(video.duration || Infinity, video.currentTime + 10);
                    if (data.action === 'speed' && Number.isFinite(data.value)) video.playbackRate = data.value;
                  } catch (_) {} });
                });
                const style = document.createElement('style');
                style.textContent = 'video::-webkit-media-controls{display:none!important} video::-webkit-media-controls-enclosure{display:none!important} .vjs-control-bar,.plyr__controls,.jw-controlbar,.jw-controls,.fp-controls,.dplayer-controller,.art-video-player .art-control,.shaka-controls-container{display:none!important;opacity:0!important;visibility:hidden!important;pointer-events:none!important}';
                (document.head || document.documentElement).appendChild(style);
                document.querySelectorAll('video').forEach((video) => { video.controls = false; });
              }
              document.addEventListener('click', blockBlankTarget, true);
              document.addEventListener('auxclick', blockBlankTarget, true);
              document.addEventListener('submit', (event) => {
                const form = event.target;
                if (form && form.target === '_blank') {
                  event.preventDefault();
                  event.stopImmediatePropagation();
                }
              }, true);
            })();
          """,
        ),
      ]);

  InAppWebViewSettings get _webSettings => InAppWebViewSettings(
        javaScriptEnabled: true,
        javaScriptCanOpenWindowsAutomatically: false,
        mediaPlaybackRequiresUserGesture: false,
        allowsInlineMediaPlayback: true,
        domStorageEnabled: true,
        databaseEnabled: true,
        thirdPartyCookiesEnabled: true,
        hardwareAcceleration: true,
        enableEncryptedMedia: true,
        enableMedia: true,
        isElementFullscreenEnabled: true,
        supportMultipleWindows: false,
        useHybridComposition: defaultTargetPlatform == TargetPlatform.android,
        mixedContentMode: MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
        transparentBackground: false,
        supportZoom: false,
        useShouldInterceptRequest: defaultTargetPlatform == TargetPlatform.android,
        contentBlockers: _adContentBlockers,
      );

  Future<void> _enterFullscreen() async {
    if (!mounted || _isFullscreen) return;
    _isFullscreen = true;
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    await SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  }

  Future<void> _leaveFullscreen() async {
    if (!_isFullscreen) return;
    _isFullscreen = false;
    // ZagonkaScreen is a resolver layered over the native PlayerScreen.
    // Returning from WebView fullscreen must not rotate that player to portrait.
    if (defaultTargetPlatform == TargetPlatform.android && !widget.tvMode) {
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      await SystemChrome.setPreferredOrientations(const []);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
  }

  // The catalogue page is only a hidden bootstrap. It is never presented to
  // the user. We ask it to activate the site's own "watch/play" control;
  // Android's onCreateWindow then hands the real player window to this screen.
  // Keep the real site's launch control, but visually isolate it. The user
  // taps the original DOM element, preserving a trusted gesture and the site's
  // cookies/referrer/session checks. Never synthesize an automatic click.
  // KinoKino embeds its player in the film page itself. Do not wait for a
  // popup/new window: after the user taps the site's real play control, find
  // the newly-created video/iframe and expand that element in the same WebView.
  // This preserves the document, cookies, referrer and playback session.
  Future<void> _activateSitePlayer(InAppWebViewController controller) async {
    final script = r"""
      (() => {
        if (window.__kinoInlinePlayerWatcher) return;
        window.__kinoInlinePlayerWatcher = true;
        const isVisible = (node) => {
          const r = node.getBoundingClientRect();
          const s = getComputedStyle(node);
          return r.width > 100 && r.height > 60 &&
            s.display !== 'none' && s.visibility !== 'hidden' && Number(s.opacity) > 0;
        };
        const playerFrame = () => {
          const frames = Array.from(document.querySelectorAll('iframe')).filter((frame) => {
            if (!isVisible(frame) || !frame.src) return false;
            try {
              const u = new URL(frame.src, location.href);
              const hints = [u.hostname, u.pathname, u.search, frame.title || '',
                frame.id || '', typeof frame.className === 'string' ? frame.className : ''].join(' ').toLowerCase();
              if (u.origin === location.origin || /(^|\.)kinokino\.win$/i.test(u.hostname)) return false;
              // Reject ad/tracker frames using URL and DOM metadata, not URL alone.
              if (/doubleclick|adservice|analytics|metrika|captcha|banner|reklam|advert|\bads?\b|popunder|tracker|promo|sponsor/i.test(hints)) return false;
              if (/^(about:blank|javascript:)/i.test(frame.src)) return false;
              const rect = frame.getBoundingClientRect();
              const playerHint = /player|video|embed|stream|kodik|alloha|collaps|videocdn|kinogo|movie|watch/i.test(hints);
              const largeFrame = rect.width >= Math.min(320, innerWidth * 0.55) &&
                rect.height >= Math.min(180, innerHeight * 0.35);
              return playerHint || largeFrame;
            } catch (_) { return false; }
          });
          // Explicit player URLs win; large visible frames are a fallback.
          frames.sort((a, b) => {
            const score = (f) => {
              const meta = [f.src, f.title || '', f.id || '', typeof f.className === 'string' ? f.className : ''].join(' ');
              return (/player|video|embed|stream|kodik|alloha|collaps|videocdn|kinogo/i.test(meta) ? 100 : 0) +
                Math.min(50, Math.round(f.getBoundingClientRect().width / Math.max(1, innerWidth) * 50));
            };
            return score(b) - score(a);
          });
          return frames[0] || null;
        };
        const exposeOnly = (target) => {
          let branch = target;
          while (branch && branch !== document.body && branch.parentElement) {
            const parent = branch.parentElement;
            for (const sibling of Array.from(parent.children)) {
              if (sibling !== branch) sibling.style.setProperty('display', 'none', 'important');
            }
            branch = parent;
          }
          document.documentElement.style.cssText += ';background:#000!important;overflow:hidden!important;width:100%!important;height:100%!important';
          document.body.style.cssText += ';background:#000!important;overflow:hidden!important;margin:0!important;padding:0!important;width:100%!important;height:100%!important';
          target.style.setProperty('position', 'fixed', 'important');
          target.style.setProperty('inset', '0', 'important');
          target.style.setProperty('width', '100vw', 'important');
          target.style.setProperty('height', '100dvh', 'important');
          target.style.setProperty('max-width', '100vw', 'important');
          target.style.setProperty('max-height', '100dvh', 'important');
          target.style.setProperty('z-index', '2147483647', 'important');
          target.style.setProperty('border', '0', 'important');
          target.style.setProperty('margin', '0', 'important');
          target.style.setProperty('display', 'block', 'important');
          target.style.setProperty('visibility', 'visible', 'important');
          target.style.setProperty('opacity', '1', 'important');
          target.setAttribute('tabindex', '0');
          try { target.focus({preventScroll:true}); } catch (_) {}
          console.log('[KinoKino] embedded player isolated in the original page');
          return true;
        };
        let exposed = false;
        let waitingForPlayer = false;
        let launchNotified = false;
        let launchActivated = false;
        const autoLaunch = __KINO_TV_AUTO_LAUNCH__;
        const notify = (state) => {
          try { window.flutter_inappwebview.callHandler('playerState', {state}); } catch (_) {}
        };
        const revealWhenReady = (target, isFrame) => {
          if (waitingForPlayer) return;
          waitingForPlayer = true;
          exposed = exposeOnly(target);
          // Notify Android only after the actual video/iframe has been isolated
          // and expanded to fill the WebView. Never rotate on the site's
          // preliminary Watch-button/loading event.
          notify('player');
          let finished = false;
          const ready = () => {
            if (finished) return;
            finished = true;
            setTimeout(() => notify('ready'), 500);
            // Keep fullscreen under Flutter's control. WebView's native
            // requestFullscreen can suspend the hybrid-composition surface on
            // some Android devices after the orientation change.
          };
          if (isFrame) {
            target.addEventListener('load', ready, {once:true});
            setTimeout(() => { if (!finished) ready(); }, 5000);
          } else if (target.readyState >= 2 && target.videoWidth > 0) {
            ready();
          } else {
            target.addEventListener('loadeddata', ready, {once:true});
            target.addEventListener('canplay', ready, {once:true});
            setTimeout(() => { if (!finished) ready(); }, 5000);
          }
        };
        const hasLaunchControl = () => Array.from(document.querySelectorAll(
          'a,button,[role="button"],input[type="button"],input[type="submit"],[class*="play"],[class*="watch"],[id*="play"],[id*="watch"]'
        )).some((node) => {
          const text = ((node.innerText || node.value || node.getAttribute('aria-label') || '') + ' ' +
            (node.getAttribute('title') || '') + ' ' +
            (typeof node.className === 'string' ? node.className : '') + ' ' + (node.id || '')).trim().toLowerCase();
          return isVisible(node) &&
            /смотреть онлайн|смотреть фильм|смотреть сери|смотреть|watch online|watch now|play|воспроизвести|запустить|play-button|watch-button|player-button/.test(text);
        });
        const detect = () => {
          if (exposed) return;
          const frame = playerFrame();
          // Some providers create their player iframe immediately and have no
          // separate launch button. In that case expose only that iframe; its
          // own controls receive the user's tap, without showing the site page.
          if (frame && (launchActivated || !hasLaunchControl())) {
            revealWhenReady(frame, true);
            return;
          }
          const video = Array.from(document.querySelectorAll('video')).find(isVisible);
          if (video && (launchActivated || (!video.paused && video.readyState >= 2))) {
            revealWhenReady(video, false);
          }
        };
        const isolateLaunchSurface = (candidate) => {
          // Keep the source document alive for cookies/referrer, but show only
          // its real launch control while the embedded player is being created.
          document.documentElement.style.cssText += ';background:#000!important;overflow:hidden!important;width:100%!important;height:100%!important';
          document.body.style.cssText += ';background:#000!important;overflow:hidden!important;margin:0!important;padding:0!important;width:100%!important;height:100%!important';
          let branch = candidate;
          while (branch && branch !== document.body && branch.parentElement) {
            const parent = branch.parentElement;
            for (const sibling of Array.from(parent.children)) {
              if (sibling !== branch) sibling.style.setProperty('visibility', 'hidden', 'important');
            }
            branch = parent;
          }
          candidate.setAttribute('tabindex', '0');
          Object.entries({
            position:'fixed', left:'50%', top:'50%', transform:'translate(-50%, -50%)',
            'z-index':'2147483647', visibility:'visible', opacity:'1',
            'pointer-events':'auto', 'min-width':'220px', 'min-height':'52px',
            'font-size':'16px', padding:'14px 24px', 'border-radius':'12px',
            background:'#202020', color:'#fff', border:'1px solid #666'
          }).forEach(([key,value]) => candidate.style.setProperty(key,value,'important'));
          candidate.style.setProperty('outline', '3px solid #FFD21F', 'important');
          try { candidate.focus({preventScroll:true}); } catch (_) {}
        };
        const launch = () => {
          const nodes = Array.from(document.querySelectorAll(
            'a,button,[role="button"],input[type="button"],input[type="submit"],[class*="play"],[class*="watch"],[id*="play"],[id*="watch"]'
          ));
          const candidate = nodes.find((node) => {
            const text = ((node.innerText || node.value || node.getAttribute('aria-label') || '') + ' ' +
              (node.getAttribute('title') || '') + ' ' + (typeof node.className === 'string' ? node.className : '') + ' ' + (node.id || '')).trim().toLowerCase();
            return isVisible(node) &&
              /смотреть онлайн|смотреть фильм|смотреть сери|смотреть|watch online|watch now|play|воспроизвести|запустить|play-button|watch-button|player-button/.test(text);
          });
          if (!candidate) {
            // Do not expose the catalogue/article shell if the site has not
            // produced its launch control yet. Keep polling for it and for video.
            document.documentElement.style.cssText += ';background:#000!important;overflow:hidden!important';
            document.body.style.cssText += ';background:#000!important;overflow:hidden!important;margin:0!important;padding:0!important';
            // The whole WebView is already visually hidden by Flutter.
            // Do not hide DOM branches here: a later-inserted play button would
            // inherit visibility:hidden and could never be discovered/clicked.
            return false;
          }
          if (autoLaunch && launchActivated) return true;
          if (!launchNotified) {
            launchNotified = true;
            notify('launch');
          }
          if (autoLaunch && !launchActivated) {
            // Android TV opens the site's actual launch control automatically.
            // This preserves the source site's session and player initialization.
            launchActivated = true;
            notify('loading');
            setTimeout(() => {
              try { candidate.click(); } catch (_) {}
              setTimeout(detect, 350);
            }, 120);
            return true;
          }
          // Show only the original play/watch control, never the full site page.
          isolateLaunchSurface(candidate);
          return true;
        };
        document.addEventListener('click', (event) => {
          const clicked = event.target && event.target.closest
            ? event.target.closest('a,button,[role="button"],input[type="button"],input[type="submit"]')
            : null;
          if (!clicked) return;
          const text = ((clicked.innerText || clicked.value || clicked.getAttribute('aria-label') || '') + ' ' +
            (clicked.getAttribute('title') || '')).trim().toLowerCase();
          if (/смотреть онлайн|смотреть фильм|смотреть сери|смотреть|watch online|watch now|play|воспроизвести|запустить/.test(text)) {
            launchActivated = true;
            notify('loading');
            setTimeout(detect, 250);
          }
        }, true);
        const observer = new MutationObserver(() => {
          detect();
          if (!exposed) launch();
        });
        observer.observe(document.documentElement, {
          childList:true, subtree:true, attributes:true,
          attributeFilter:['src','style','class']
        });
        launch();
        detect();
        setInterval(detect, 700);
      })();
    """.replaceAll("__KINO_TV_AUTO_LAUNCH__", widget.tvMode ? "true" : "false");
    try {
      await controller.evaluateJavascript(source: script);
      if (widget.tvMode) {
        await controller.evaluateJavascript(
          source: "try { window.focus(); document.activeElement?.focus(); } catch (_) {}",
        );
      }
    } catch (e) {
      debugPrint('[KinoKino] embedded player isolation failed: $e');
    }
  }

  Future<void> _installAdHiding(InAppWebViewController controller) async {
    const script = r"""
      (() => {
        if (window.__kinoAdFilterInstalled) return;
        window.__kinoAdFilterInstalled = true;
        const selectors = [
          'iframe[src*="doubleclick"]','iframe[src*="googlesyndication"]',
          'iframe[src*="googleadservices"]','iframe[src*="adservice"]',
          'iframe[src*="adnxs"]','iframe[src*="taboola"]',
          'iframe[src*="outbrain"]','iframe[src*="mgid"]',
          'iframe[src*="popads"]','iframe[src*="popcash"]',
          'iframe[src*="exoclick"]','iframe[src*="propellerads"]',
          '[id*="google_ads"]','[id*="ad-container"]','[id*="ad_"]',
          '[class*="advert"]','[class*="banner-ad"]','[class*="ad-container"]',
          '[class*="adsbygoogle"]','[class*="popunder"]','[class*="popup-ad"]',
          '[class*="sponsor"]','[data-ad]','[data-advert]',
          'ins.adsbygoogle','amp-ad','div[id^="ad_"]'
        ];
        const removeAds = () => {
          for (const selector of selectors) {
            document.querySelectorAll(selector).forEach((el) => {
              // Never remove a video or an ancestor containing the actual player.
              if (el.matches('video') || el.querySelector('video') ||
                  el.querySelector('iframe[src*="player"],iframe[src*="video"],iframe[src*="embed"]')) return;
              el.remove();
            });
          }
        };
        // Block unsolicited popup attempts. The real inline player remains in-page.
        window.open = () => null;
        const style = document.createElement('style');
        style.textContent = [
          'iframe[src*="doubleclick"],iframe[src*="googlesyndication"],',
          'iframe[src*="adservice"],iframe[src*="taboola"],iframe[src*="outbrain"],',
          '[class*="banner-ad"],[class*="popup-ad"],[class*="popunder"],',
          '[class*="adsbygoogle"],[data-ad],amp-ad{display:none!important;visibility:hidden!important;pointer-events:none!important}'
        ].join('');
        (document.head || document.documentElement).appendChild(style);
        let queued = false;
        const scheduleCleanup = () => {
          if (queued) return;
          queued = true;
          requestAnimationFrame(() => { queued = false; removeAds(); });
        };
        removeAds();
        new MutationObserver(scheduleCleanup).observe(document.documentElement, {
          childList: true, subtree: true
        });
        console.log('[KinoKino] ad filtering enabled');
      })();
    """;
    try {
      await controller.evaluateJavascript(source: script);
    } catch (e) {
      debugPrint('[KinoKino] ad filter injection failed: $e');
    }
  }

  Future<void> _installStreamBridge(InAppWebViewController controller) async {
    const script = r"""
      (() => {
        if (window.__kinoStreamBridgeInstalled) return;
        window.__kinoStreamBridgeInstalled = true;
        const sent = new Set();
        const report = (url, hint) => {
          try {
            const parsed = new URL(url, location.href);
            if (!/^https?:$/.test(parsed.protocol) || parsed.href === location.href) return;
            const key = parsed.href;
            if (sent.has(key)) return;
            const text = (hint || '').toLowerCase();
            if (!/player|video|embed|stream|kodik|alloha|collaps|videocdn|kinogo|iframe|m3u8|mpd|mp4/i.test(key + ' ' + text)) return;
            sent.add(key);
            window.flutter_inappwebview.callHandler('streamBridge', {
              kind: /\.(m3u8|mpd|mp4)(?:$|[?#])/i.test(key) ? 'media' : 'player',
              url: key,
              hint: text
            });
          } catch (_) {}
        };
        const scan = () => {
          document.querySelectorAll('iframe').forEach((frame) => {
            const rect = frame.getBoundingClientRect();
            const style = getComputedStyle(frame);
            if (rect.width < 160 || rect.height < 90 || style.display === 'none' || style.visibility === 'hidden') return;
            const frameUrl = new URL(frame.src || '', location.href);
            // Never promote the catalogue/site page itself. Only a visible,
            // external embedded frame can become the standalone player view.
            if (frameUrl.origin === location.origin ||
                /(^|\.)kinokino\.win$/i.test(frameUrl.hostname) ||
                /doubleclick|adservice|analytics|metrika|captcha/i.test(frameUrl.hostname)) return;
            report(frameUrl.href, (frame.title || '') + ' ' + (frame.id || '') + ' ' + (frame.className || '') + ' iframe');
          });
          try {
            performance.getEntriesByType('resource').forEach((entry) => {
              if (/\.(m3u8|mpd|mp4)(?:$|[?#])/i.test(entry.name)) report(entry.name, 'media resource');
            });
          } catch (_) {}
        };
        new MutationObserver(scan).observe(document.documentElement, {
          childList: true, subtree: true, attributes: true, attributeFilter: ['src']
        });
        try { new PerformanceObserver(scan).observe({type:'resource', buffered:true}); } catch (_) {}
        scan();
        setInterval(scan, 1800);
      })();
    """;
    try {
      await controller.evaluateJavascript(source: script);
    } catch (e) {
      debugPrint('[StreamBridge] injection failed: $e');
    }
  }

  Future<void> _handleStreamBridgeCall(List<dynamic> args) async {
    if (args.isEmpty || args.first is! Map || _nativeStreamCaptured || !mounted) return;
    final data = Map<String, dynamic>.from(args.first as Map);
    final rawUrl = data['url']?.toString().trim() ?? '';
    final kind = data['kind']?.toString() ?? '';
    final uri = Uri.tryParse(rawUrl);
    // Only hand a real HTTPS media manifest/file to the native player.
    // A provider iframe URL is a web page, not a playable media stream.
    final isDirectMedia = uri != null &&
        uri.scheme == 'https' &&
        uri.host.isNotEmpty &&
        kind == 'media';
    if (!isDirectMedia) {
      debugPrint('[StreamBridge] ignored non-media resource ($kind): $rawUrl');
      return;
    }
    _nativeStreamCaptured = true;
    _connectionWatchdog?.cancel();
    debugPrint('[StreamBridge] handing direct media to KinoKino PlayerScreen: $rawUrl');
    _playerCheckToken++;
    await _leaveFullscreen();
    if (mounted) Navigator.of(context).pop<Map<String, dynamic>>({
      'url': rawUrl,
      'headers': <String, String>{},
    });
  }

  Future<void> _probePlayerWindow(InAppWebViewController controller) async {
    const script = r"""
      (() => {
        const videos = Array.from(document.querySelectorAll('video')).map((v) => ({
          src: v.currentSrc || v.src || '',
          readyState: v.readyState,
          networkState: v.networkState,
          paused: v.paused,
          width: v.videoWidth,
          height: v.videoHeight,
          visible: v.getBoundingClientRect().width > 0 &&
            v.getBoundingClientRect().height > 0
        }));
        const frames = Array.from(document.querySelectorAll('iframe')).map((f) => ({
          src: f.src || '',
          width: f.clientWidth,
          height: f.clientHeight
        }));
        const playerFrameCount = frames.filter((f) =>
          /player|video|embed|stream|kinogo|kodik|alloha|videocdn/i.test(f.src) && f.width > 0 && f.height > 0
        ).length;
        return JSON.stringify({
          url: location.href,
          title: document.title,
          readyState: document.readyState,
          videoCount: videos.length,
          videos,
          iframeCount: frames.length,
          playerFrameCount,
          frames
        });
      })();
    """;
    for (var attempt = 1; attempt <= 8 && mounted; attempt++) {
      try {
        final result = await controller.evaluateJavascript(source: script);
        debugPrint('[KinoKino PLAYER_PROBE] attempt=$attempt $result');
      } catch (e) {
        debugPrint('[KinoKino PLAYER_PROBE] attempt=$attempt error=$e');
      }
      if (attempt < 8) {
        await Future<void>.delayed(const Duration(seconds: 3));
      }
    }
  }

  void _showTvControls() { if (!mounted) return; setState(() => _tvControlsVisible = true); _scheduleTvControlsHide(); }
  void _scheduleTvPointerHide() {
    _tvPointerTimer?.cancel();
    if (!widget.tvMode || !_tvPointerVisible) return;
    _tvPointerTimer = Timer(const Duration(seconds: 5), () {
      if (mounted && _tvPointerVisible) setState(() => _tvPointerVisible = false);
    });
  }
  void _scheduleTvControlsHide() {
    _tvControlsTimer?.cancel();
    if (!_tvPlayerReady) return;
    _tvControlsTimer = Timer(const Duration(seconds: 5), () {
      if (mounted && _tvPlayerReady && _tvControlsVisible) {
        setState(() => _tvControlsVisible = false);
      }
    });
  }
  KeyEventResult _handleTvControlsKey(FocusNode node, KeyEvent event) {
    if (!widget.tvMode || (event is! KeyDownEvent && event is! KeyRepeatEvent)) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    // On Android TV, Back always leaves the player route and returns to the app.
    // Never delegate Back to WebView history or expose the source website.
    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.goBack ||
        key == LogicalKeyboardKey.browserBack) {
      _tvControlsTimer?.cancel();
      _tvPointerTimer?.cancel();
      Navigator.of(context).maybePop();
      return KeyEventResult.handled;
    }
    // Do not steal D-pad events from the visible Flutter player buttons.
    if (_tvPlayerReady && _tvControlsVisible) {
      _scheduleTvControlsHide();
      return KeyEventResult.ignored;
    }
    // First remote activity after auto-hide reveals the bar; its first button
    // receives autofocus and becomes the D-pad focus target.
    if (_tvPlayerReady && !_tvControlsVisible) {
      setState(() {
        _tvControlsVisible = true;
        _tvPointerVisible = false;
      });
      _scheduleTvControlsHide();
      return KeyEventResult.handled;
    }
    if (_tvPointerVisible) _scheduleTvPointerHide();
    if (key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.gameButtonA) {
      if (!_tvPointerVisible) {
        setState(() {
          _tvPointerVisible = true;
          _tvPointerPosition = const Offset(0.5, 0.5);
        });
        _scheduleTvPointerHide();
      } else {
        _clickTvPointerTarget();
        _scheduleTvPointerHide();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.goBack ||
        key == LogicalKeyboardKey.browserBack) {
      if (_tvPointerVisible) {
        _tvPointerTimer?.cancel();
        setState(() => _tvPointerVisible = false);
        return KeyEventResult.handled;
      }
      _showTvControls();
      return KeyEventResult.handled;
    }
    const step = 0.035;
    double dx = 0;
    double dy = 0;
    if (key == LogicalKeyboardKey.arrowLeft) dx = -step;
    if (key == LogicalKeyboardKey.arrowRight) dx = step;
    if (key == LogicalKeyboardKey.arrowUp) dy = -step;
    if (key == LogicalKeyboardKey.arrowDown) dy = step;
    if (dx != 0 || dy != 0) {
      setState(() {
        _tvPointerVisible = true;
        _tvPointerPosition = Offset(
          (_tvPointerPosition.dx + dx).clamp(0.015, 0.985).toDouble(),
          (_tvPointerPosition.dy + dy).clamp(0.015, 0.985).toDouble(),
        );
      });
      _scheduleTvPointerHide();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _clickTvPointerTarget() async {
    final controller = _activePlayerController ?? _bootstrapController;
    if (controller == null) return;
    final x = _tvPointerPosition.dx.toStringAsFixed(4);
    final y = _tvPointerPosition.dy.toStringAsFixed(4);
    const prefix = r"""
      (() => {
        const x = window.innerWidth * __X__;
        const y = window.innerHeight * __Y__;
        const target = document.elementFromPoint(x, y);
        if (!target) return false;
        if (target.tagName === 'IFRAME') {
          const rect = target.getBoundingClientRect();
          const nx = Math.max(0, Math.min(1, (x - rect.left) / Math.max(1, rect.width)));
          const ny = Math.max(0, Math.min(1, (y - rect.top) / Math.max(1, rect.height)));
          try { target.contentWindow.postMessage({channel:'kino-tv-pointer', x:nx, y:ny}, '*'); } catch (_) {}
          return true;
        }
        const options = {bubbles:true, cancelable:true, view:window, clientX:x, clientY:y};
        try { target.dispatchEvent(new PointerEvent('pointerdown', {...options, pointerId:1, pointerType:'mouse', isPrimary:true, buttons:1})); } catch (_) {}
        try { target.dispatchEvent(new MouseEvent('mousedown', {...options, buttons:1})); } catch (_) {}
        try { target.dispatchEvent(new PointerEvent('pointerup', {...options, pointerId:1, pointerType:'mouse', isPrimary:true, buttons:0})); } catch (_) {}
        try { target.dispatchEvent(new MouseEvent('mouseup', {...options, buttons:0})); } catch (_) {}
        target.dispatchEvent(new MouseEvent('click', options));
        return true;
      })();
    """;
    final script = prefix.replaceAll('__X__', x).replaceAll('__Y__', y);
    try {
      await controller.evaluateJavascript(source: script);
    } catch (error) {
      debugPrint('[KinoKino TV pointer] click failed: $error');
    }
  }

  Widget _buildTvPointer() {
    return Positioned.fill(
      child: IgnorePointer(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final left = constraints.maxWidth * _tvPointerPosition.dx - 13;
            final top = constraints.maxHeight * _tvPointerPosition.dy - 13;
            return Stack(
              children: [
                Positioned(
                  left: left,
                  top: top,
                  child: Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: const Color(0x33FFD21F),
                      border: Border.all(color: const Color(0xFFFFD21F), width: 2.5),
                      boxShadow: const [
                        BoxShadow(color: Colors.black87, blurRadius: 5, spreadRadius: 1),
                      ],
                    ),
                    child: Center(
                      child: Container(
                        width: 5,
                        height: 5,
                        decoration: const BoxDecoration(
                          shape: BoxShape.circle,
                          color: Color(0xFFFFD21F),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
  Future<void> _sendTvPlayerCommand(String action, {double? value}) async {
    final controller = _activePlayerController ?? _bootstrapController; if (controller == null) return;
    final valueLiteral = value == null ? 'null' : value.toStringAsFixed(2);
    final script = """(() => { const message = {channel:'kino-tv-player', action:'$action', value:$valueLiteral};
      document.querySelectorAll('video').forEach((video) => { try {
        if (message.action === 'playPause') video.paused ? video.play() : video.pause();
        if (message.action === 'seekBack') video.currentTime = Math.max(0, video.currentTime - 10);
        if (message.action === 'seekForward') video.currentTime = Math.min(video.duration || Infinity, video.currentTime + 10);
        if (message.action === 'speed') video.playbackRate = message.value;
      } catch (_) {} });
      document.querySelectorAll('iframe').forEach((frame) => { try { frame.contentWindow.postMessage(message, '*'); } catch (_) {} });
    })();""";
    try { await controller.evaluateJavascript(source: script); _showTvControls(); } catch (error) { debugPrint('[KinoKino TV controls] $action failed: $error'); }
  }
  Widget _tvControlButton({required IconData icon, required String label, required VoidCallback? onPressed, bool autofocus = false}) {
    final enabled = onPressed != null;
    return Padding(padding: const EdgeInsets.symmetric(horizontal: 5), child: IconButton(
      autofocus: autofocus, onPressed: onPressed, tooltip: label, iconSize: 27,
      color: enabled ? Colors.white : Colors.white30, focusColor: const Color(0x99FFD21F),
      style: IconButton.styleFrom(backgroundColor: enabled ? const Color(0x55333333) : const Color(0x22222222), shape: const CircleBorder(), side: BorderSide(color: enabled ? const Color(0x55FFFFFF) : Colors.white12), padding: const EdgeInsets.all(14)),
      icon: Icon(icon)));
  }
  Widget _buildTvPlayerControls() {
    return Positioned(left: 28, right: 28, bottom: 24, child: Focus(
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent || event is KeyRepeatEvent) _scheduleTvControlsHide();
        return KeyEventResult.ignored;
      },
      child: SafeArea(child: Material(
      color: const Color(0xE8171A20), borderRadius: BorderRadius.circular(22), elevation: 18,
      child: Padding(padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12), child: Column(mainAxisSize: MainAxisSize.min, children: [
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          _tvControlButton(icon: Icons.replay_10_rounded, label: 'Назад на 10 секунд', autofocus: true, onPressed: () => _sendTvPlayerCommand('seekBack')),
          _tvControlButton(icon: Icons.play_arrow_rounded, label: 'Пауза / воспроизведение', onPressed: () => _sendTvPlayerCommand('playPause')),
          _tvControlButton(icon: Icons.forward_10_rounded, label: 'Вперёд на 10 секунд', onPressed: () => _sendTvPlayerCommand('seekForward')),
          const SizedBox(width: 12),
          _tvControlButton(icon: Icons.speed_rounded, label: 'Скорость ' + _tvPlaybackSpeed.toString() + '×', onPressed: () { const speeds = <double>[1.0, 1.25, 1.5, 1.75, 2.0, 0.75]; final next = speeds[(speeds.indexOf(_tvPlaybackSpeed) + 1) % speeds.length]; setState(() => _tvPlaybackSpeed = next); _sendTvPlayerCommand('speed', value: next); }),
          _tvControlButton(icon: Icons.skip_previous_rounded, label: 'Предыдущая серия недоступна', onPressed: null),
          _tvControlButton(icon: Icons.skip_next_rounded, label: 'Следующая серия недоступна', onPressed: null),
          _tvControlButton(icon: Icons.subtitles_rounded, label: 'Субтитры недоступны', onPressed: null),
        ]),
        const SizedBox(height: 4),
        Text('← / → — выбор   •   OK — нажать   •   Скорость: ' + _tvPlaybackSpeed.toString() + '×', style: const TextStyle(color: Colors.white70, fontSize: 13)),
      ]))))));
  }

  @override
  void dispose() {
    _tvControlsTimer?.cancel();
    _tvPointerTimer?.cancel();
    _connectionWatchdog?.cancel();
    _kinopoiskRedirectTimer?.cancel();
    _resolverDeadlineTimer?.cancel();
    // The native PlayerScreen remains underneath this transparent resolver.
    // Keep its landscape/immersive mode when the resolver route is disposed.
    if (defaultTargetPlatform == TargetPlatform.android && !widget.tvMode) {
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      SystemChrome.setPreferredOrientations(const []);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // TV Back exits this screen to the app; it must never navigate WebView history.
      canPop: widget.tvMode || _playerWindowId == null,
      onPopInvokedWithResult: (didPop, result) {
        if (!widget.tvMode && !didPop && _playerWindowId != null) {
          setState(() {
            _playerWindowId = null;
            _playerWindowOpened = false;
            _activePlayerController = null;
          });
          _leaveFullscreen();
        }
      },
      child: Scaffold(
      backgroundColor: Colors.transparent,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // Keep the source page alive for cookies/session and popup creation,
          // but never expose its catalogue or film page on screen.
          // Keep the opener WebView alive for cookies/session and the native
          // windowId, but never let its catalogue page paint over the real player.
          // Opacity preserves the platform view; Offstage/removal can destroy the
          // WebView window relationship on Android.
          Positioned.fill(
            child: IgnorePointer(
              ignoring: !_sitePlayerVisible,
              child: Opacity(
                // The website is a hidden source resolver only. Its page and
                // embedded controls are never part of the visible app UI.
                opacity: _sitePlayerVisible ? 1 : 0,
                child: InAppWebView(
                initialUrlRequest: URLRequest(url: _kinopoiskUrl),
                initialSettings: _webSettings,
                initialUserScripts: _popupGuardScripts,
                onWebViewCreated: (controller) {
                  _bootstrapController = controller;
                  controller.addJavaScriptHandler(
                    handlerName: 'streamBridge',
                    callback: (args) {
                      _handleStreamBridgeCall(args);
                      return {'accepted': true};
                    },
                  );
                  controller.addJavaScriptHandler(
                    handlerName: 'playerState',
                    callback: (args) {
                      final state = args.isNotEmpty && args.first is Map
                          ? (args.first as Map)['state']?.toString()
                          : null;
                      if (mounted && state == 'loading') {
                        setState(() {
                          _playerLoading = true;
                        });
                        final current = _bootstrapController;
                        if (current != null) _schedulePlayerCheck(current, const Duration(seconds: 20));
                      } else if (mounted && state == 'launch') {
                        // On phones show only the site's isolated real launch
                        // control. The WebView must receive the user's trusted
                        // tap; the full catalogue page remains hidden.
                        setState(() {
                          _playerLoading = false;
                          _sitePlayerVisible = true;
                        });
                      } else if (mounted && state == 'player') {
                        // The site can report a player container before the
                        // actual video is ready. Do not rotate the whole app yet.
                        setState(() {
                          _playerLoading = true;
                          _sitePlayerVisible = true;
                        });
                      } else if (mounted && state == 'ready') {
                        _playerCheckToken++;
                        setState(() {
                          _playerLoading = false;
                          _sitePlayerVisible = true;
                          _tvPlayerReady = true;
                          _tvControlsVisible = true;
                        });
                        if (widget.tvMode ||
                            defaultTargetPlatform == TargetPlatform.android) {
                          _enterFullscreen();
                        }
                        _scheduleTvControlsHide();
                        // A cross-origin provider iframe is itself the playable
                        // surface. Keep it visible in the fullscreen WebView instead
                        // of incorrectly reporting "video unavailable" because its
                        // protected media URL is not readable by the parent page.
                      }
                      return {'accepted': true};
                    },
                  );
                },
                shouldInterceptRequest: (controller, request) =>
                    _interceptAdResource(controller, request),
                shouldOverrideUrlLoading: (controller, action) async {
                  final target = action.request.url?.toString();
                  final source = _sourceUrlByController[controller] ?? _pageUrl.toString();
                  final isTrustedRedirect = action.isForMainFrame == true &&
                      _isAllowedPlayerMainFrameUrl(target);
                  final listBlocked = target != null && !isTrustedRedirect &&
                      AdFilterEngine.instance.shouldBlock(
                        rawUrl: target,
                        sourceUrl: source,
                        isMainFrame: action.isForMainFrame,
                        headers: null,
                      );
                  if (_isAdvertisingUrl(target) || listBlocked) {
                    debugPrint('[KinoKino] blocked ad navigation: $target');
                    return NavigationActionPolicy.CANCEL;
                  }
                  return NavigationActionPolicy.ALLOW;
                },
                onLoadStart: (controller, url) {
                  if (url != null) {
                    _sourceUrlByController[controller] = url.toString();
                    if (_isKinopoiskUrl(url)) {
                      _scheduleKinopoiskRedirectFallback();
                    } else {
                      _kinopoiskRedirectTimer?.cancel();
                    }
                  }
                },
                // Ignore premature fullscreen requests from the page shell.
                // Android enters landscape only after playerState reports ready.
                onExitFullscreen: (_) {
                  // Ignore provider/WebView fullscreen exit notifications.
                  // The app-level native player owns orientation and bars.
                },
                onLoadStop: (controller, url) async {
                  if (url != null) _sourceUrlByController[controller] = url.toString();
                  debugPrint('[KinoKino bootstrap] loaded: $url');
                  // Do not replace the Kinopoisk URL with a guessed
                  // kinokino.win URL. The site's real redirect changes the
                  // address to fixtyflux.cfd while preserving /series|film/ID
                  // and its query parameters. Let WebView follow that chain.
                  if (_isKinopoiskUrl(url)) {
                    debugPrint("[KinoKino bootstrap] waiting for the site redirect from Kinopoisk");
                    _scheduleKinopoiskRedirectFallback();
                    return;
                  }
                  await _installAdHiding(controller);
                  await _installStreamBridge(controller);
                  if (!_pageLoaded) {
                    _pageLoaded = true;
                    _scheduleTvControlsHide();
                    if (mounted) setState(() {
                      _playerLoading = false;
                      _tvPlayerReady = false;
                      _tvControlsVisible = true;
                    });
                    await _activateSitePlayer(controller);
                    if (mounted) setState(() {});
                    _schedulePlayerCheck(controller, const Duration(seconds: 12));
                  }
                },
                // Attach the original popup WebView in this screen. It
                // retains opener/session/referrer state and the site's user gesture.
                onCreateWindow: (_, action) async {
                  // The desired KinoKino player is embedded in the current page.
                  // Reject all new windows so ad pop-ups/pop-unders never load.
                  debugPrint('[KinoKino] blocked new window: ${action.request.url}');
                  return false;
                },
                onReceivedError: (controller, request, error) async {
                  debugPrint(
                    '[KinoKino bootstrap] error main=${request.isForMainFrame}: ${error.description}; ${request.url}',
                  );
                  if (request.isForMainFrame == true && mounted) {
                    final failedUri = Uri.tryParse(request.url.toString());
                    if (failedUri != null &&
                        (failedUri.host == 'kinopoisk.ru' || failedUri.host.endsWith('.kinopoisk.ru'))) {
                      debugPrint('[KinoKino bootstrap] Kinopoisk navigation failed before redirect: ${error.description}');
                      _fallbackFromKinopoisk('network error: ${error.description}');
                      return;
                    }
                    final currentUri = Uri.parse(_pageUrl.toString());
                    if (failedUri?.host == currentUri.host) {
                      _tryNextPlayerSource('network error: ${error.description}');
                    }
                  }
                },
                onReceivedHttpError: (controller, request, response) async {
                  if (request.isForMainFrame == true &&
                      (response.statusCode ?? 0) >= 400 &&
                      mounted) {
                    final failedUri = Uri.tryParse(request.url.toString());
                    if (failedUri != null &&
                        (failedUri.host == 'kinopoisk.ru' || failedUri.host.endsWith('.kinopoisk.ru'))) {
                      debugPrint('[KinoKino bootstrap] Kinopoisk HTTP error before site redirect: ${response.statusCode}');
                      _fallbackFromKinopoisk('HTTP ${response.statusCode}');
                      return;
                    }
                    final currentUri = Uri.parse(_pageUrl.toString());
                    if (failedUri?.host == currentUri.host) {
                      _tryNextPlayerSource('HTTP ${response.statusCode}');
                    }
                  }
                },
                  onConsoleMessage: (_, message) =>
                      debugPrint('[KinoKino bootstrap console] ${message.message}'),
                ),
              ),
            ),
          ),
          if (_playerWindowId != null)
            Positioned.fill(
              child: InAppWebView(
                key: ValueKey('kino-inline-player-$_playerWindowId'),
                windowId: _playerWindowId,
                onWebViewCreated: (controller) { _activePlayerController = controller; },
                initialSettings: _webSettings,
                initialUserScripts: _popupGuardScripts,
                onLoadStart: (controller, url) {
                  if (url != null) _sourceUrlByController[controller] = url.toString();
                  debugPrint('[KinoKino player] loading: $url');
                },
                shouldInterceptRequest: (controller, request) =>
                    _interceptAdResource(controller, request),
                shouldOverrideUrlLoading: (controller, action) async {
                  final target = action.request.url?.toString();
                  if (defaultTargetPlatform == TargetPlatform.android &&
                      action.isForMainFrame &&
                      !_isAllowedPlayerMainFrameUrl(target)) {
                    debugPrint('[KinoKino] blocked top-level redirect: $target');
                    return NavigationActionPolicy.CANCEL;
                  }
                  final source = _sourceUrlByController[controller] ?? _pageUrl.toString();
                  final listBlocked = target != null &&
                      AdFilterEngine.instance.shouldBlock(
                        rawUrl: target,
                        sourceUrl: source,
                        isMainFrame: action.isForMainFrame,
                        headers: null,
                      );
                  if (_isAdvertisingUrl(target) || listBlocked) {
                    debugPrint('[KinoKino player] blocked ad navigation: $target');
                    return NavigationActionPolicy.CANCEL;
                  }
                  return NavigationActionPolicy.ALLOW;
                },
                onLoadStop: (controller, url) async {
                  debugPrint('[KinoKino player] loaded: $url');
                  await _installAdHiding(controller);
                  await _installStreamBridge(controller);
                  _probePlayerWindow(controller);
                },
                onReceivedError: (_, request, error) => debugPrint(
                  '[KinoKino player] error main=${request.isForMainFrame}: ${error.description}; ${request.url}',
                ),
                onReceivedHttpError: (_, request, response) => debugPrint(
                  '[KinoKino player] HTTP ${response.statusCode} main=${request.isForMainFrame}: ${request.url}',
                ),
                onCloseWindow: (_) {
                  if (mounted) setState(() {
                    _playerWindowId = null;
                    _playerWindowOpened = false;
                  });
                  _leaveFullscreen();
                },
                // Do not enter Android's native WebView fullscreen mode.
                // The Flutter screen owns orientation and system-bar handling.
                onExitFullscreen: (_) {
                  // Ignore provider/WebView fullscreen exit notifications.
                  // The app-level native player owns orientation and bars.
                },
                onCreateWindow: (_, nested) async {
                  debugPrint('[KinoKino player] blocked nested popup: ${nested.request.url}');
                  return false;
                },
              ),
            ),
          if (_playerSourceHosts.length > 1 && _pageLoaded && !_playerLoading && _error == null)
            Positioned(
              top: 12,
              right: 12,
              child: SafeArea(
                child: PopupMenuButton<int>(
                  tooltip: 'Сменить плеер',
                  onSelected: _selectPlayerSource,
                  color: const Color(0xFF202124),
                  icon: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    decoration: BoxDecoration(
                      color: const Color(0xDD202124),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: const Color(0x66FFD21F)),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.swap_horiz_rounded, color: Color(0xFFFFD21F), size: 19),
                        SizedBox(width: 5),
                        Text('Сменить плеер', style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700)),
                      ],
                    ),
                  ),
                  itemBuilder: (context) => [
                    for (var i = 0; i < _playerSourceHosts.length; i++)
                      PopupMenuItem<int>(
                        value: i,
                        child: Row(
                          children: [
                            Icon(
                              i == _sourceAttemptIndex ? Icons.radio_button_checked : Icons.radio_button_off,
                              color: const Color(0xFFFFD21F),
                              size: 18,
                            ),
                            const SizedBox(width: 10),
                            Text('Плеер ${i + 1}', style: const TextStyle(color: Colors.white)),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          // On phones this route is a transparent resolver above PlayerScreen.
          // Never cover the native player's initial loading UI with a black page.
          if (widget.tvMode && !_pageLoaded && !_playerWindowOpened)
            const Positioned.fill(
              child: ColoredBox(color: Colors.black),
            ),
          if (widget.tvMode && _pageLoaded && _error == null &&
              (!_tvPlayerReady || !_tvControlsVisible))
            Positioned.fill(
              child: Focus(
                autofocus: true,
                onKeyEvent: _handleTvControlsKey,
                child: const IgnorePointer(child: SizedBox.expand()),
              ),
            ),
          if (widget.tvMode && _pageLoaded && _error == null && _tvPointerVisible) _buildTvPointer(),
          if (_tvPlayerReady && _pageLoaded && _error == null && _tvControlsVisible) _buildTvPlayerControls(),
          // The phone's native PlayerScreen already displays 'Поиск источников…'.
          // Keep this separate loading overlay only for the standalone TV flow.
          if (widget.tvMode && !_nativeStreamCaptured)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(
                      width: 34,
                      height: 34,
                      child: CircularProgressIndicator(
                        color: Colors.white,
                        strokeWidth: 2.5,
                      ),
                    ),
                    const SizedBox(height: 18),
                    Text(
                      _error ??
                          (_playerLoading
                              ? 'Загружаем видеоплеер…'
                              : (_pageLoaded
                                  ? 'Плеер готовится к запуску…'
                                  : 'Подключаем плеер…')),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 14,
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 16),
                      TextButton.icon(
                        onPressed: () async {
                          setState(() {
                            _error = null;
                            _pageLoaded = false;
                            _playerLoading = false;
                            _tvPlayerReady = false;
                            _tvControlsVisible = true;
                            _sourceAttemptIndex = 0;
                          });
                          _playerCheckToken++;
                          await _bootstrapController?.loadUrl(
                            urlRequest: URLRequest(url: _urlForSource(0)),
                          );
                        },
                        icon: const Icon(Icons.refresh, color: Colors.white),
                        label: const Text(
                          'Повторить',
                          style: TextStyle(color: Colors.white),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
        ],
      ),
      ),
    );
  }
}
).hasMatch(mediaPath) ||
        RegExp(r'(?:format|type|mime|output)=(?:[^&]*)(?:m3u8|mpegurl|dash|mpd|mp4)',
          caseSensitive: false).hasMatch(mediaQuery);
    if (!isMedia) return;

    // Keep only headers that a native HTTP media client may need. WebView's
    // request interceptor can see cross-origin iframe resource requests on
    // Android, unlike a parent-page PerformanceObserver.
    final sourceHeaders = request.headers ?? const <String, String>{};
    const allowed = <String>{
      'accept', 'authorization', 'cookie', 'origin', 'referer',
      'user-agent', 'x-auth-token', 'x-api-key',
    };
    final headers = <String, String>{};
    for (final entry in sourceHeaders.entries) {
      if (allowed.contains(entry.key.toLowerCase()) ||
          entry.key.toLowerCase().startsWith('x-')) {
        headers[entry.key] = entry.value;
      }
    }

    _nativeStreamCaptured = true;
    _connectionWatchdog?.cancel();
    _kinopoiskRedirectTimer?.cancel();
    _resolverDeadlineTimer?.cancel();
    _playerCheckToken++;
    debugPrint('[StreamBridge] captured direct media request: ${uri.host}${uri.path}');
    Future<void>(() async {
      await _leaveFullscreen();
      if (!mounted) return;
      Navigator.of(context).pop<Map<String, dynamic>>({
        'url': uri.toString(),
        'headers': headers,
      });
    });
  }

  // Android's native interceptor sees subresources loaded by the page and
  // cross-origin player iframes. Keep the callback synchronous and lightweight.
  final Set<String> _loggedBlockedAdResources = <String>{};

  WebResourceResponse? _interceptAdResource(
    InAppWebViewController controller,
    WebResourceRequest request,
  ) {
    if (defaultTargetPlatform != TargetPlatform.android) return null;

    _maybeCaptureDirectMediaRequest(request);
    final rawUrl = request.url.toString();
    final sourceUrl = _sourceUrlByController[controller] ?? _pageUrl.toString();
    if (request.isForMainFrame == true) {
      // Track the active document, but do not restrict legitimate player
      // provider domains: some sources redirect through their own domains.
      _sourceUrlByController[controller] = rawUrl;
    }
    final builtInBlocked = _isAdvertisingUrl(rawUrl);
    final isTrustedRedirect = request.isForMainFrame == true &&
        _isAllowedPlayerMainFrameUrl(rawUrl);
    final listBlocked = !isTrustedRedirect && AdFilterEngine.instance.shouldBlock(
      rawUrl: rawUrl,
      sourceUrl: sourceUrl,
      isMainFrame: request.isForMainFrame ?? false,
      headers: request.headers,
    );
    if (!builtInBlocked && !listBlocked) return null;

    final uri = Uri.tryParse(rawUrl);
    if (uri != null && _loggedBlockedAdResources.length < 500) {
      final safePath =
          uri.path.length > 180 ? uri.path.substring(0, 180) : uri.path;
      final key = '${uri.host}$safePath';
      if (_loggedBlockedAdResources.add(key)) {
        debugPrint(listBlocked && !builtInBlocked
            ? '[KinoKino][FILTER_LIST_BLOCK] $key'
            : '[KinoKino][BLOCKED_AD] $key');
      }
    }

    return WebResourceResponse(
      contentType: '',
      contentEncoding: 'utf-8',
      data: Uint8List(0),
      statusCode: 204,
      reasonPhrase: 'No Content',
      headers: const <String, String>{
        'Cache-Control': 'no-store, max-age=0',
        'Content-Length': '0',
      },
    );
  }

  List<ContentBlocker> get _adContentBlockers => [
        // Block common ad networks, trackers and pop-under delivery hosts.
        ContentBlocker(
          trigger: ContentBlockerTrigger(
            urlFilter: r".*://([^/]*\.)?(doubleclick\.net|googlesyndication\.com|googleadservices\.com|adservice\.google\.[^/]+|adnxs\.com|taboola\.com|outbrain\.com|mgid\.com|popads\.net|popcash\.net|exoclick\.com|propellerads\.com|trafficjunky\.net|adsterra\.com|pushground\.com|onclicka\.com|clickadu\.com|hilltopads\.com|admaven\.com|adfox\.ru|adfox\.yandex\.ru|an\.yandex\.ru|yandexadexchange\.net|adriver\.ru|adriver\.com|adriver-sync\.com|adriver-serv\.ru)(/|$).*",
          ),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
        // Common ad and tracking endpoints; deliberately avoid generic video/media URLs.
        ContentBlocker(
          trigger: ContentBlockerTrigger(
            urlFilter: r".*://[^/]+/(ads?|adserver|adservice|banner|popunder|track|pixel)(/|\?|$).*",
          ),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
      ];

  UnmodifiableListView<UserScript> get _popupGuardScripts =>
      UnmodifiableListView<UserScript>([
        UserScript(
          injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
          forMainFrameOnly: false,
          source: r"""
            (() => {
              const denyPopup = () => null;
              try {
                Object.defineProperty(window, 'open', {
                  configurable: false,
                  enumerable: true,
                  writable: false,
                  value: denyPopup
                });
              } catch (_) {
                try { window.open = denyPopup; } catch (_) {}
              }
              const blockBlankTarget = (event) => {
                const link = event.target && event.target.closest
                  ? event.target.closest('a[target="_blank"],area[target="_blank"]')
                  : null;
                if (!link) return;
                event.preventDefault();
                event.stopImmediatePropagation();
              };
              if (window.__kinoTvPointerBridgeInstalled !== true) {
                window.__kinoTvPointerBridgeInstalled = true;
                window.addEventListener('message', (event) => {
                  const data = event.data;
                  if (!data || data.channel !== 'kino-tv-pointer' ||
                      !Number.isFinite(data.x) || !Number.isFinite(data.y)) return;
                  const x = Math.max(0, Math.min(1, data.x)) * window.innerWidth;
                  const y = Math.max(0, Math.min(1, data.y)) * window.innerHeight;
                  const target = document.elementFromPoint(x, y);
                  if (!target) return;
                  const options = {bubbles:true, cancelable:true, view:window, clientX:x, clientY:y};
                  try { target.dispatchEvent(new PointerEvent('pointerdown', {...options, pointerId:1, pointerType:'mouse', isPrimary:true, buttons:1})); } catch (_) {}
                  try { target.dispatchEvent(new MouseEvent('mousedown', {...options, buttons:1})); } catch (_) {}
                  try { target.dispatchEvent(new PointerEvent('pointerup', {...options, pointerId:1, pointerType:'mouse', isPrimary:true, buttons:0})); } catch (_) {}
                  try { target.dispatchEvent(new MouseEvent('mouseup', {...options, buttons:0})); } catch (_) {}
                  target.dispatchEvent(new MouseEvent('click', options));
                });
              }
              if (window.__kinoTvControlBridgeInstalled !== true) {
                window.__kinoTvControlBridgeInstalled = true;
                window.addEventListener('message', (event) => {
                  const data = event.data; if (!data || data.channel !== 'kino-tv-player') return;
                  document.querySelectorAll('video').forEach((video) => { try {
                    if (data.action === 'playPause') video.paused ? video.play() : video.pause();
                    if (data.action === 'seekBack') video.currentTime = Math.max(0, video.currentTime - 10);
                    if (data.action === 'seekForward') video.currentTime = Math.min(video.duration || Infinity, video.currentTime + 10);
                    if (data.action === 'speed' && Number.isFinite(data.value)) video.playbackRate = data.value;
                  } catch (_) {} });
                });
                const style = document.createElement('style');
                style.textContent = 'video::-webkit-media-controls{display:none!important} video::-webkit-media-controls-enclosure{display:none!important} .vjs-control-bar,.plyr__controls,.jw-controlbar,.jw-controls,.fp-controls,.dplayer-controller,.art-video-player .art-control,.shaka-controls-container{display:none!important;opacity:0!important;visibility:hidden!important;pointer-events:none!important}';
                (document.head || document.documentElement).appendChild(style);
                document.querySelectorAll('video').forEach((video) => { video.controls = false; });
              }
              document.addEventListener('click', blockBlankTarget, true);
              document.addEventListener('auxclick', blockBlankTarget, true);
              document.addEventListener('submit', (event) => {
                const form = event.target;
                if (form && form.target === '_blank') {
                  event.preventDefault();
                  event.stopImmediatePropagation();
                }
              }, true);
            })();
          """,
        ),
      ]);

  InAppWebViewSettings get _webSettings => InAppWebViewSettings(
        javaScriptEnabled: true,
        javaScriptCanOpenWindowsAutomatically: false,
        mediaPlaybackRequiresUserGesture: false,
        allowsInlineMediaPlayback: true,
        domStorageEnabled: true,
        databaseEnabled: true,
        thirdPartyCookiesEnabled: true,
        hardwareAcceleration: true,
        enableEncryptedMedia: true,
        enableMedia: true,
        isElementFullscreenEnabled: true,
        supportMultipleWindows: false,
        useHybridComposition: defaultTargetPlatform == TargetPlatform.android,
        mixedContentMode: MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
        transparentBackground: false,
        supportZoom: false,
        useShouldInterceptRequest: defaultTargetPlatform == TargetPlatform.android,
        contentBlockers: _adContentBlockers,
      );

  Future<void> _enterFullscreen() async {
    if (!mounted || _isFullscreen) return;
    _isFullscreen = true;
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    await SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  }

  Future<void> _leaveFullscreen() async {
    if (!_isFullscreen) return;
    _isFullscreen = false;
    // ZagonkaScreen is a resolver layered over the native PlayerScreen.
    // Returning from WebView fullscreen must not rotate that player to portrait.
    if (defaultTargetPlatform == TargetPlatform.android && !widget.tvMode) {
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      await SystemChrome.setPreferredOrientations(const []);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
  }

  // The catalogue page is only a hidden bootstrap. It is never presented to
  // the user. We ask it to activate the site's own "watch/play" control;
  // Android's onCreateWindow then hands the real player window to this screen.
  // Keep the real site's launch control, but visually isolate it. The user
  // taps the original DOM element, preserving a trusted gesture and the site's
  // cookies/referrer/session checks. Never synthesize an automatic click.
  // KinoKino embeds its player in the film page itself. Do not wait for a
  // popup/new window: after the user taps the site's real play control, find
  // the newly-created video/iframe and expand that element in the same WebView.
  // This preserves the document, cookies, referrer and playback session.
  Future<void> _activateSitePlayer(InAppWebViewController controller) async {
    final script = r"""
      (() => {
        if (window.__kinoInlinePlayerWatcher) return;
        window.__kinoInlinePlayerWatcher = true;
        const isVisible = (node) => {
          const r = node.getBoundingClientRect();
          const s = getComputedStyle(node);
          return r.width > 100 && r.height > 60 &&
            s.display !== 'none' && s.visibility !== 'hidden' && Number(s.opacity) > 0;
        };
        const playerFrame = () => {
          const frames = Array.from(document.querySelectorAll('iframe')).filter((frame) => {
            if (!isVisible(frame) || !frame.src) return false;
            try {
              const u = new URL(frame.src, location.href);
              const hints = [u.hostname, u.pathname, u.search, frame.title || '',
                frame.id || '', typeof frame.className === 'string' ? frame.className : ''].join(' ').toLowerCase();
              if (u.origin === location.origin || /(^|\.)kinokino\.win$/i.test(u.hostname)) return false;
              // Reject ad/tracker frames using URL and DOM metadata, not URL alone.
              if (/doubleclick|adservice|analytics|metrika|captcha|banner|reklam|advert|\bads?\b|popunder|tracker|promo|sponsor/i.test(hints)) return false;
              if (/^(about:blank|javascript:)/i.test(frame.src)) return false;
              const rect = frame.getBoundingClientRect();
              const playerHint = /player|video|embed|stream|kodik|alloha|collaps|videocdn|kinogo|movie|watch/i.test(hints);
              const largeFrame = rect.width >= Math.min(320, innerWidth * 0.55) &&
                rect.height >= Math.min(180, innerHeight * 0.35);
              return playerHint || largeFrame;
            } catch (_) { return false; }
          });
          // Explicit player URLs win; large visible frames are a fallback.
          frames.sort((a, b) => {
            const score = (f) => {
              const meta = [f.src, f.title || '', f.id || '', typeof f.className === 'string' ? f.className : ''].join(' ');
              return (/player|video|embed|stream|kodik|alloha|collaps|videocdn|kinogo/i.test(meta) ? 100 : 0) +
                Math.min(50, Math.round(f.getBoundingClientRect().width / Math.max(1, innerWidth) * 50));
            };
            return score(b) - score(a);
          });
          return frames[0] || null;
        };
        const exposeOnly = (target) => {
          let branch = target;
          while (branch && branch !== document.body && branch.parentElement) {
            const parent = branch.parentElement;
            for (const sibling of Array.from(parent.children)) {
              if (sibling !== branch) sibling.style.setProperty('display', 'none', 'important');
            }
            branch = parent;
          }
          document.documentElement.style.cssText += ';background:#000!important;overflow:hidden!important;width:100%!important;height:100%!important';
          document.body.style.cssText += ';background:#000!important;overflow:hidden!important;margin:0!important;padding:0!important;width:100%!important;height:100%!important';
          target.style.setProperty('position', 'fixed', 'important');
          target.style.setProperty('inset', '0', 'important');
          target.style.setProperty('width', '100vw', 'important');
          target.style.setProperty('height', '100dvh', 'important');
          target.style.setProperty('max-width', '100vw', 'important');
          target.style.setProperty('max-height', '100dvh', 'important');
          target.style.setProperty('z-index', '2147483647', 'important');
          target.style.setProperty('border', '0', 'important');
          target.style.setProperty('margin', '0', 'important');
          target.style.setProperty('display', 'block', 'important');
          target.style.setProperty('visibility', 'visible', 'important');
          target.style.setProperty('opacity', '1', 'important');
          target.setAttribute('tabindex', '0');
          try { target.focus({preventScroll:true}); } catch (_) {}
          console.log('[KinoKino] embedded player isolated in the original page');
          return true;
        };
        let exposed = false;
        let waitingForPlayer = false;
        let launchNotified = false;
        let launchActivated = false;
        const autoLaunch = __KINO_TV_AUTO_LAUNCH__;
        const notify = (state) => {
          try { window.flutter_inappwebview.callHandler('playerState', {state}); } catch (_) {}
        };
        const revealWhenReady = (target, isFrame) => {
          if (waitingForPlayer) return;
          waitingForPlayer = true;
          exposed = exposeOnly(target);
          // Notify Android only after the actual video/iframe has been isolated
          // and expanded to fill the WebView. Never rotate on the site's
          // preliminary Watch-button/loading event.
          notify('player');
          let finished = false;
          const ready = () => {
            if (finished) return;
            finished = true;
            setTimeout(() => notify('ready'), 500);
            // Keep fullscreen under Flutter's control. WebView's native
            // requestFullscreen can suspend the hybrid-composition surface on
            // some Android devices after the orientation change.
          };
          if (isFrame) {
            target.addEventListener('load', ready, {once:true});
            setTimeout(() => { if (!finished) ready(); }, 5000);
          } else if (target.readyState >= 2 && target.videoWidth > 0) {
            ready();
          } else {
            target.addEventListener('loadeddata', ready, {once:true});
            target.addEventListener('canplay', ready, {once:true});
            setTimeout(() => { if (!finished) ready(); }, 5000);
          }
        };
        const hasLaunchControl = () => Array.from(document.querySelectorAll(
          'a,button,[role="button"],input[type="button"],input[type="submit"],[class*="play"],[class*="watch"],[id*="play"],[id*="watch"]'
        )).some((node) => {
          const text = ((node.innerText || node.value || node.getAttribute('aria-label') || '') + ' ' +
            (node.getAttribute('title') || '') + ' ' +
            (typeof node.className === 'string' ? node.className : '') + ' ' + (node.id || '')).trim().toLowerCase();
          return isVisible(node) &&
            /смотреть онлайн|смотреть фильм|смотреть сери|смотреть|watch online|watch now|play|воспроизвести|запустить|play-button|watch-button|player-button/.test(text);
        });
        const detect = () => {
          if (exposed) return;
          const frame = playerFrame();
          // Some providers create their player iframe immediately and have no
          // separate launch button. In that case expose only that iframe; its
          // own controls receive the user's tap, without showing the site page.
          if (frame && (launchActivated || !hasLaunchControl())) {
            revealWhenReady(frame, true);
            return;
          }
          const video = Array.from(document.querySelectorAll('video')).find(isVisible);
          if (video && (launchActivated || (!video.paused && video.readyState >= 2))) {
            revealWhenReady(video, false);
          }
        };
        const isolateLaunchSurface = (candidate) => {
          // Keep the source document alive for cookies/referrer, but show only
          // its real launch control while the embedded player is being created.
          document.documentElement.style.cssText += ';background:#000!important;overflow:hidden!important;width:100%!important;height:100%!important';
          document.body.style.cssText += ';background:#000!important;overflow:hidden!important;margin:0!important;padding:0!important;width:100%!important;height:100%!important';
          let branch = candidate;
          while (branch && branch !== document.body && branch.parentElement) {
            const parent = branch.parentElement;
            for (const sibling of Array.from(parent.children)) {
              if (sibling !== branch) sibling.style.setProperty('visibility', 'hidden', 'important');
            }
            branch = parent;
          }
          candidate.setAttribute('tabindex', '0');
          Object.entries({
            position:'fixed', left:'50%', top:'50%', transform:'translate(-50%, -50%)',
            'z-index':'2147483647', visibility:'visible', opacity:'1',
            'pointer-events':'auto', 'min-width':'220px', 'min-height':'52px',
            'font-size':'16px', padding:'14px 24px', 'border-radius':'12px',
            background:'#202020', color:'#fff', border:'1px solid #666'
          }).forEach(([key,value]) => candidate.style.setProperty(key,value,'important'));
          candidate.style.setProperty('outline', '3px solid #FFD21F', 'important');
          try { candidate.focus({preventScroll:true}); } catch (_) {}
        };
        const launch = () => {
          const nodes = Array.from(document.querySelectorAll(
            'a,button,[role="button"],input[type="button"],input[type="submit"],[class*="play"],[class*="watch"],[id*="play"],[id*="watch"]'
          ));
          const candidate = nodes.find((node) => {
            const text = ((node.innerText || node.value || node.getAttribute('aria-label') || '') + ' ' +
              (node.getAttribute('title') || '') + ' ' + (typeof node.className === 'string' ? node.className : '') + ' ' + (node.id || '')).trim().toLowerCase();
            return isVisible(node) &&
              /смотреть онлайн|смотреть фильм|смотреть сери|смотреть|watch online|watch now|play|воспроизвести|запустить|play-button|watch-button|player-button/.test(text);
          });
          if (!candidate) {
            // Do not expose the catalogue/article shell if the site has not
            // produced its launch control yet. Keep polling for it and for video.
            document.documentElement.style.cssText += ';background:#000!important;overflow:hidden!important';
            document.body.style.cssText += ';background:#000!important;overflow:hidden!important;margin:0!important;padding:0!important';
            // The whole WebView is already visually hidden by Flutter.
            // Do not hide DOM branches here: a later-inserted play button would
            // inherit visibility:hidden and could never be discovered/clicked.
            return false;
          }
          if (autoLaunch && launchActivated) return true;
          if (!launchNotified) {
            launchNotified = true;
            notify('launch');
          }
          if (autoLaunch && !launchActivated) {
            // Android TV opens the site's actual launch control automatically.
            // This preserves the source site's session and player initialization.
            launchActivated = true;
            notify('loading');
            setTimeout(() => {
              try { candidate.click(); } catch (_) {}
              setTimeout(detect, 350);
            }, 120);
            return true;
          }
          // Show only the original play/watch control, never the full site page.
          isolateLaunchSurface(candidate);
          return true;
        };
        document.addEventListener('click', (event) => {
          const clicked = event.target && event.target.closest
            ? event.target.closest('a,button,[role="button"],input[type="button"],input[type="submit"]')
            : null;
          if (!clicked) return;
          const text = ((clicked.innerText || clicked.value || clicked.getAttribute('aria-label') || '') + ' ' +
            (clicked.getAttribute('title') || '')).trim().toLowerCase();
          if (/смотреть онлайн|смотреть фильм|смотреть сери|смотреть|watch online|watch now|play|воспроизвести|запустить/.test(text)) {
            launchActivated = true;
            notify('loading');
            setTimeout(detect, 250);
          }
        }, true);
        const observer = new MutationObserver(() => {
          detect();
          if (!exposed) launch();
        });
        observer.observe(document.documentElement, {
          childList:true, subtree:true, attributes:true,
          attributeFilter:['src','style','class']
        });
        launch();
        detect();
        setInterval(detect, 700);
      })();
    """.replaceAll("__KINO_TV_AUTO_LAUNCH__", widget.tvMode ? "true" : "false");
    try {
      await controller.evaluateJavascript(source: script);
      if (widget.tvMode) {
        await controller.evaluateJavascript(
          source: "try { window.focus(); document.activeElement?.focus(); } catch (_) {}",
        );
      }
    } catch (e) {
      debugPrint('[KinoKino] embedded player isolation failed: $e');
    }
  }

  Future<void> _installAdHiding(InAppWebViewController controller) async {
    const script = r"""
      (() => {
        if (window.__kinoAdFilterInstalled) return;
        window.__kinoAdFilterInstalled = true;
        const selectors = [
          'iframe[src*="doubleclick"]','iframe[src*="googlesyndication"]',
          'iframe[src*="googleadservices"]','iframe[src*="adservice"]',
          'iframe[src*="adnxs"]','iframe[src*="taboola"]',
          'iframe[src*="outbrain"]','iframe[src*="mgid"]',
          'iframe[src*="popads"]','iframe[src*="popcash"]',
          'iframe[src*="exoclick"]','iframe[src*="propellerads"]',
          '[id*="google_ads"]','[id*="ad-container"]','[id*="ad_"]',
          '[class*="advert"]','[class*="banner-ad"]','[class*="ad-container"]',
          '[class*="adsbygoogle"]','[class*="popunder"]','[class*="popup-ad"]',
          '[class*="sponsor"]','[data-ad]','[data-advert]',
          'ins.adsbygoogle','amp-ad','div[id^="ad_"]'
        ];
        const removeAds = () => {
          for (const selector of selectors) {
            document.querySelectorAll(selector).forEach((el) => {
              // Never remove a video or an ancestor containing the actual player.
              if (el.matches('video') || el.querySelector('video') ||
                  el.querySelector('iframe[src*="player"],iframe[src*="video"],iframe[src*="embed"]')) return;
              el.remove();
            });
          }
        };
        // Block unsolicited popup attempts. The real inline player remains in-page.
        window.open = () => null;
        const style = document.createElement('style');
        style.textContent = [
          'iframe[src*="doubleclick"],iframe[src*="googlesyndication"],',
          'iframe[src*="adservice"],iframe[src*="taboola"],iframe[src*="outbrain"],',
          '[class*="banner-ad"],[class*="popup-ad"],[class*="popunder"],',
          '[class*="adsbygoogle"],[data-ad],amp-ad{display:none!important;visibility:hidden!important;pointer-events:none!important}'
        ].join('');
        (document.head || document.documentElement).appendChild(style);
        let queued = false;
        const scheduleCleanup = () => {
          if (queued) return;
          queued = true;
          requestAnimationFrame(() => { queued = false; removeAds(); });
        };
        removeAds();
        new MutationObserver(scheduleCleanup).observe(document.documentElement, {
          childList: true, subtree: true
        });
        console.log('[KinoKino] ad filtering enabled');
      })();
    """;
    try {
      await controller.evaluateJavascript(source: script);
    } catch (e) {
      debugPrint('[KinoKino] ad filter injection failed: $e');
    }
  }

  Future<void> _installStreamBridge(InAppWebViewController controller) async {
    const script = r"""
      (() => {
        if (window.__kinoStreamBridgeInstalled) return;
        window.__kinoStreamBridgeInstalled = true;
        const sent = new Set();
        const report = (url, hint) => {
          try {
            const parsed = new URL(url, location.href);
            if (!/^https?:$/.test(parsed.protocol) || parsed.href === location.href) return;
            const key = parsed.href;
            if (sent.has(key)) return;
            const text = (hint || '').toLowerCase();
            if (!/player|video|embed|stream|kodik|alloha|collaps|videocdn|kinogo|iframe|m3u8|mpd|mp4/i.test(key + ' ' + text)) return;
            sent.add(key);
            window.flutter_inappwebview.callHandler('streamBridge', {
              kind: /\.(m3u8|mpd|mp4)(?:$|[?#])/i.test(key) ? 'media' : 'player',
              url: key,
              hint: text
            });
          } catch (_) {}
        };
        const scan = () => {
          document.querySelectorAll('iframe').forEach((frame) => {
            const rect = frame.getBoundingClientRect();
            const style = getComputedStyle(frame);
            if (rect.width < 160 || rect.height < 90 || style.display === 'none' || style.visibility === 'hidden') return;
            const frameUrl = new URL(frame.src || '', location.href);
            // Never promote the catalogue/site page itself. Only a visible,
            // external embedded frame can become the standalone player view.
            if (frameUrl.origin === location.origin ||
                /(^|\.)kinokino\.win$/i.test(frameUrl.hostname) ||
                /doubleclick|adservice|analytics|metrika|captcha/i.test(frameUrl.hostname)) return;
            report(frameUrl.href, (frame.title || '') + ' ' + (frame.id || '') + ' ' + (frame.className || '') + ' iframe');
          });
          try {
            performance.getEntriesByType('resource').forEach((entry) => {
              if (/\.(m3u8|mpd|mp4)(?:$|[?#])/i.test(entry.name)) report(entry.name, 'media resource');
            });
          } catch (_) {}
        };
        new MutationObserver(scan).observe(document.documentElement, {
          childList: true, subtree: true, attributes: true, attributeFilter: ['src']
        });
        try { new PerformanceObserver(scan).observe({type:'resource', buffered:true}); } catch (_) {}
        scan();
        setInterval(scan, 1800);
      })();
    """;
    try {
      await controller.evaluateJavascript(source: script);
    } catch (e) {
      debugPrint('[StreamBridge] injection failed: $e');
    }
  }

  Future<void> _handleStreamBridgeCall(List<dynamic> args) async {
    if (args.isEmpty || args.first is! Map || _nativeStreamCaptured || !mounted) return;
    final data = Map<String, dynamic>.from(args.first as Map);
    final rawUrl = data['url']?.toString().trim() ?? '';
    final kind = data['kind']?.toString() ?? '';
    final uri = Uri.tryParse(rawUrl);
    // Only hand a real HTTPS media manifest/file to the native player.
    // A provider iframe URL is a web page, not a playable media stream.
    final isDirectMedia = uri != null &&
        uri.scheme == 'https' &&
        uri.host.isNotEmpty &&
        kind == 'media';
    if (!isDirectMedia) {
      debugPrint('[StreamBridge] ignored non-media resource ($kind): $rawUrl');
      return;
    }
    _nativeStreamCaptured = true;
    _connectionWatchdog?.cancel();
    debugPrint('[StreamBridge] handing direct media to KinoKino PlayerScreen: $rawUrl');
    _playerCheckToken++;
    await _leaveFullscreen();
    if (mounted) Navigator.of(context).pop<String>(rawUrl);
  }

  Future<void> _probePlayerWindow(InAppWebViewController controller) async {
    const script = r"""
      (() => {
        const videos = Array.from(document.querySelectorAll('video')).map((v) => ({
          src: v.currentSrc || v.src || '',
          readyState: v.readyState,
          networkState: v.networkState,
          paused: v.paused,
          width: v.videoWidth,
          height: v.videoHeight,
          visible: v.getBoundingClientRect().width > 0 &&
            v.getBoundingClientRect().height > 0
        }));
        const frames = Array.from(document.querySelectorAll('iframe')).map((f) => ({
          src: f.src || '',
          width: f.clientWidth,
          height: f.clientHeight
        }));
        const playerFrameCount = frames.filter((f) =>
          /player|video|embed|stream|kinogo|kodik|alloha|videocdn/i.test(f.src) && f.width > 0 && f.height > 0
        ).length;
        return JSON.stringify({
          url: location.href,
          title: document.title,
          readyState: document.readyState,
          videoCount: videos.length,
          videos,
          iframeCount: frames.length,
          playerFrameCount,
          frames
        });
      })();
    """;
    for (var attempt = 1; attempt <= 8 && mounted; attempt++) {
      try {
        final result = await controller.evaluateJavascript(source: script);
        debugPrint('[KinoKino PLAYER_PROBE] attempt=$attempt $result');
      } catch (e) {
        debugPrint('[KinoKino PLAYER_PROBE] attempt=$attempt error=$e');
      }
      if (attempt < 8) {
        await Future<void>.delayed(const Duration(seconds: 3));
      }
    }
  }

  void _showTvControls() { if (!mounted) return; setState(() => _tvControlsVisible = true); _scheduleTvControlsHide(); }
  void _scheduleTvPointerHide() {
    _tvPointerTimer?.cancel();
    if (!widget.tvMode || !_tvPointerVisible) return;
    _tvPointerTimer = Timer(const Duration(seconds: 5), () {
      if (mounted && _tvPointerVisible) setState(() => _tvPointerVisible = false);
    });
  }
  void _scheduleTvControlsHide() {
    _tvControlsTimer?.cancel();
    if (!_tvPlayerReady) return;
    _tvControlsTimer = Timer(const Duration(seconds: 5), () {
      if (mounted && _tvPlayerReady && _tvControlsVisible) {
        setState(() => _tvControlsVisible = false);
      }
    });
  }
  KeyEventResult _handleTvControlsKey(FocusNode node, KeyEvent event) {
    if (!widget.tvMode || (event is! KeyDownEvent && event is! KeyRepeatEvent)) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    // On Android TV, Back always leaves the player route and returns to the app.
    // Never delegate Back to WebView history or expose the source website.
    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.goBack ||
        key == LogicalKeyboardKey.browserBack) {
      _tvControlsTimer?.cancel();
      _tvPointerTimer?.cancel();
      Navigator.of(context).maybePop();
      return KeyEventResult.handled;
    }
    // Do not steal D-pad events from the visible Flutter player buttons.
    if (_tvPlayerReady && _tvControlsVisible) {
      _scheduleTvControlsHide();
      return KeyEventResult.ignored;
    }
    // First remote activity after auto-hide reveals the bar; its first button
    // receives autofocus and becomes the D-pad focus target.
    if (_tvPlayerReady && !_tvControlsVisible) {
      setState(() {
        _tvControlsVisible = true;
        _tvPointerVisible = false;
      });
      _scheduleTvControlsHide();
      return KeyEventResult.handled;
    }
    if (_tvPointerVisible) _scheduleTvPointerHide();
    if (key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.gameButtonA) {
      if (!_tvPointerVisible) {
        setState(() {
          _tvPointerVisible = true;
          _tvPointerPosition = const Offset(0.5, 0.5);
        });
        _scheduleTvPointerHide();
      } else {
        _clickTvPointerTarget();
        _scheduleTvPointerHide();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.goBack ||
        key == LogicalKeyboardKey.browserBack) {
      if (_tvPointerVisible) {
        _tvPointerTimer?.cancel();
        setState(() => _tvPointerVisible = false);
        return KeyEventResult.handled;
      }
      _showTvControls();
      return KeyEventResult.handled;
    }
    const step = 0.035;
    double dx = 0;
    double dy = 0;
    if (key == LogicalKeyboardKey.arrowLeft) dx = -step;
    if (key == LogicalKeyboardKey.arrowRight) dx = step;
    if (key == LogicalKeyboardKey.arrowUp) dy = -step;
    if (key == LogicalKeyboardKey.arrowDown) dy = step;
    if (dx != 0 || dy != 0) {
      setState(() {
        _tvPointerVisible = true;
        _tvPointerPosition = Offset(
          (_tvPointerPosition.dx + dx).clamp(0.015, 0.985).toDouble(),
          (_tvPointerPosition.dy + dy).clamp(0.015, 0.985).toDouble(),
        );
      });
      _scheduleTvPointerHide();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _clickTvPointerTarget() async {
    final controller = _activePlayerController ?? _bootstrapController;
    if (controller == null) return;
    final x = _tvPointerPosition.dx.toStringAsFixed(4);
    final y = _tvPointerPosition.dy.toStringAsFixed(4);
    const prefix = r"""
      (() => {
        const x = window.innerWidth * __X__;
        const y = window.innerHeight * __Y__;
        const target = document.elementFromPoint(x, y);
        if (!target) return false;
        if (target.tagName === 'IFRAME') {
          const rect = target.getBoundingClientRect();
          const nx = Math.max(0, Math.min(1, (x - rect.left) / Math.max(1, rect.width)));
          const ny = Math.max(0, Math.min(1, (y - rect.top) / Math.max(1, rect.height)));
          try { target.contentWindow.postMessage({channel:'kino-tv-pointer', x:nx, y:ny}, '*'); } catch (_) {}
          return true;
        }
        const options = {bubbles:true, cancelable:true, view:window, clientX:x, clientY:y};
        try { target.dispatchEvent(new PointerEvent('pointerdown', {...options, pointerId:1, pointerType:'mouse', isPrimary:true, buttons:1})); } catch (_) {}
        try { target.dispatchEvent(new MouseEvent('mousedown', {...options, buttons:1})); } catch (_) {}
        try { target.dispatchEvent(new PointerEvent('pointerup', {...options, pointerId:1, pointerType:'mouse', isPrimary:true, buttons:0})); } catch (_) {}
        try { target.dispatchEvent(new MouseEvent('mouseup', {...options, buttons:0})); } catch (_) {}
        target.dispatchEvent(new MouseEvent('click', options));
        return true;
      })();
    """;
    final script = prefix.replaceAll('__X__', x).replaceAll('__Y__', y);
    try {
      await controller.evaluateJavascript(source: script);
    } catch (error) {
      debugPrint('[KinoKino TV pointer] click failed: $error');
    }
  }

  Widget _buildTvPointer() {
    return Positioned.fill(
      child: IgnorePointer(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final left = constraints.maxWidth * _tvPointerPosition.dx - 13;
            final top = constraints.maxHeight * _tvPointerPosition.dy - 13;
            return Stack(
              children: [
                Positioned(
                  left: left,
                  top: top,
                  child: Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: const Color(0x33FFD21F),
                      border: Border.all(color: const Color(0xFFFFD21F), width: 2.5),
                      boxShadow: const [
                        BoxShadow(color: Colors.black87, blurRadius: 5, spreadRadius: 1),
                      ],
                    ),
                    child: Center(
                      child: Container(
                        width: 5,
                        height: 5,
                        decoration: const BoxDecoration(
                          shape: BoxShape.circle,
                          color: Color(0xFFFFD21F),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
  Future<void> _sendTvPlayerCommand(String action, {double? value}) async {
    final controller = _activePlayerController ?? _bootstrapController; if (controller == null) return;
    final valueLiteral = value == null ? 'null' : value.toStringAsFixed(2);
    final script = """(() => { const message = {channel:'kino-tv-player', action:'$action', value:$valueLiteral};
      document.querySelectorAll('video').forEach((video) => { try {
        if (message.action === 'playPause') video.paused ? video.play() : video.pause();
        if (message.action === 'seekBack') video.currentTime = Math.max(0, video.currentTime - 10);
        if (message.action === 'seekForward') video.currentTime = Math.min(video.duration || Infinity, video.currentTime + 10);
        if (message.action === 'speed') video.playbackRate = message.value;
      } catch (_) {} });
      document.querySelectorAll('iframe').forEach((frame) => { try { frame.contentWindow.postMessage(message, '*'); } catch (_) {} });
    })();""";
    try { await controller.evaluateJavascript(source: script); _showTvControls(); } catch (error) { debugPrint('[KinoKino TV controls] $action failed: $error'); }
  }
  Widget _tvControlButton({required IconData icon, required String label, required VoidCallback? onPressed, bool autofocus = false}) {
    final enabled = onPressed != null;
    return Padding(padding: const EdgeInsets.symmetric(horizontal: 5), child: IconButton(
      autofocus: autofocus, onPressed: onPressed, tooltip: label, iconSize: 27,
      color: enabled ? Colors.white : Colors.white30, focusColor: const Color(0x99FFD21F),
      style: IconButton.styleFrom(backgroundColor: enabled ? const Color(0x55333333) : const Color(0x22222222), shape: const CircleBorder(), side: BorderSide(color: enabled ? const Color(0x55FFFFFF) : Colors.white12), padding: const EdgeInsets.all(14)),
      icon: Icon(icon)));
  }
  Widget _buildTvPlayerControls() {
    return Positioned(left: 28, right: 28, bottom: 24, child: Focus(
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent || event is KeyRepeatEvent) _scheduleTvControlsHide();
        return KeyEventResult.ignored;
      },
      child: SafeArea(child: Material(
      color: const Color(0xE8171A20), borderRadius: BorderRadius.circular(22), elevation: 18,
      child: Padding(padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12), child: Column(mainAxisSize: MainAxisSize.min, children: [
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          _tvControlButton(icon: Icons.replay_10_rounded, label: 'Назад на 10 секунд', autofocus: true, onPressed: () => _sendTvPlayerCommand('seekBack')),
          _tvControlButton(icon: Icons.play_arrow_rounded, label: 'Пауза / воспроизведение', onPressed: () => _sendTvPlayerCommand('playPause')),
          _tvControlButton(icon: Icons.forward_10_rounded, label: 'Вперёд на 10 секунд', onPressed: () => _sendTvPlayerCommand('seekForward')),
          const SizedBox(width: 12),
          _tvControlButton(icon: Icons.speed_rounded, label: 'Скорость ' + _tvPlaybackSpeed.toString() + '×', onPressed: () { const speeds = <double>[1.0, 1.25, 1.5, 1.75, 2.0, 0.75]; final next = speeds[(speeds.indexOf(_tvPlaybackSpeed) + 1) % speeds.length]; setState(() => _tvPlaybackSpeed = next); _sendTvPlayerCommand('speed', value: next); }),
          _tvControlButton(icon: Icons.skip_previous_rounded, label: 'Предыдущая серия недоступна', onPressed: null),
          _tvControlButton(icon: Icons.skip_next_rounded, label: 'Следующая серия недоступна', onPressed: null),
          _tvControlButton(icon: Icons.subtitles_rounded, label: 'Субтитры недоступны', onPressed: null),
        ]),
        const SizedBox(height: 4),
        Text('← / → — выбор   •   OK — нажать   •   Скорость: ' + _tvPlaybackSpeed.toString() + '×', style: const TextStyle(color: Colors.white70, fontSize: 13)),
      ]))))));
  }

  @override
  void dispose() {
    _tvControlsTimer?.cancel();
    _tvPointerTimer?.cancel();
    _connectionWatchdog?.cancel();
    _kinopoiskRedirectTimer?.cancel();
    _resolverDeadlineTimer?.cancel();
    // The native PlayerScreen remains underneath this transparent resolver.
    // Keep its landscape/immersive mode when the resolver route is disposed.
    if (defaultTargetPlatform == TargetPlatform.android && !widget.tvMode) {
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      SystemChrome.setPreferredOrientations(const []);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // TV Back exits this screen to the app; it must never navigate WebView history.
      canPop: widget.tvMode || _playerWindowId == null,
      onPopInvokedWithResult: (didPop, result) {
        if (!widget.tvMode && !didPop && _playerWindowId != null) {
          setState(() {
            _playerWindowId = null;
            _playerWindowOpened = false;
            _activePlayerController = null;
          });
          _leaveFullscreen();
        }
      },
      child: Scaffold(
      backgroundColor: Colors.transparent,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // Keep the source page alive for cookies/session and popup creation,
          // but never expose its catalogue or film page on screen.
          // Keep the opener WebView alive for cookies/session and the native
          // windowId, but never let its catalogue page paint over the real player.
          // Opacity preserves the platform view; Offstage/removal can destroy the
          // WebView window relationship on Android.
          Positioned.fill(
            child: IgnorePointer(
              ignoring: !_sitePlayerVisible,
              child: Opacity(
                // The website is a hidden source resolver only. Its page and
                // embedded controls are never part of the visible app UI.
                opacity: _sitePlayerVisible ? 1 : 0,
                child: InAppWebView(
                initialUrlRequest: URLRequest(url: _kinopoiskUrl),
                initialSettings: _webSettings,
                initialUserScripts: _popupGuardScripts,
                onWebViewCreated: (controller) {
                  _bootstrapController = controller;
                  controller.addJavaScriptHandler(
                    handlerName: 'streamBridge',
                    callback: (args) {
                      _handleStreamBridgeCall(args);
                      return {'accepted': true};
                    },
                  );
                  controller.addJavaScriptHandler(
                    handlerName: 'playerState',
                    callback: (args) {
                      final state = args.isNotEmpty && args.first is Map
                          ? (args.first as Map)['state']?.toString()
                          : null;
                      if (mounted && state == 'loading') {
                        setState(() {
                          _playerLoading = true;
                        });
                        final current = _bootstrapController;
                        if (current != null) _schedulePlayerCheck(current, const Duration(seconds: 20));
                      } else if (mounted && state == 'launch') {
                        // On phones show only the site's isolated real launch
                        // control. The WebView must receive the user's trusted
                        // tap; the full catalogue page remains hidden.
                        setState(() {
                          _playerLoading = false;
                          _sitePlayerVisible = true;
                        });
                      } else if (mounted && state == 'player') {
                        // The site can report a player container before the
                        // actual video is ready. Do not rotate the whole app yet.
                        setState(() {
                          _playerLoading = true;
                          _sitePlayerVisible = true;
                        });
                      } else if (mounted && state == 'ready') {
                        _playerCheckToken++;
                        setState(() {
                          _playerLoading = false;
                          _sitePlayerVisible = true;
                          _tvPlayerReady = true;
                          _tvControlsVisible = true;
                        });
                        if (widget.tvMode ||
                            defaultTargetPlatform == TargetPlatform.android) {
                          _enterFullscreen();
                        }
                        _scheduleTvControlsHide();
                        // A cross-origin provider iframe is itself the playable
                        // surface. Keep it visible in the fullscreen WebView instead
                        // of incorrectly reporting "video unavailable" because its
                        // protected media URL is not readable by the parent page.
                      }
                      return {'accepted': true};
                    },
                  );
                },
                shouldInterceptRequest: (controller, request) =>
                    _interceptAdResource(controller, request),
                shouldOverrideUrlLoading: (controller, action) async {
                  final target = action.request.url?.toString();
                  final source = _sourceUrlByController[controller] ?? _pageUrl.toString();
                  final isTrustedRedirect = action.isForMainFrame == true &&
                      _isAllowedPlayerMainFrameUrl(target);
                  final listBlocked = target != null && !isTrustedRedirect &&
                      AdFilterEngine.instance.shouldBlock(
                        rawUrl: target,
                        sourceUrl: source,
                        isMainFrame: action.isForMainFrame,
                        headers: null,
                      );
                  if (_isAdvertisingUrl(target) || listBlocked) {
                    debugPrint('[KinoKino] blocked ad navigation: $target');
                    return NavigationActionPolicy.CANCEL;
                  }
                  return NavigationActionPolicy.ALLOW;
                },
                onLoadStart: (controller, url) {
                  if (url != null) {
                    _sourceUrlByController[controller] = url.toString();
                    if (_isKinopoiskUrl(url)) {
                      _scheduleKinopoiskRedirectFallback();
                    } else {
                      _kinopoiskRedirectTimer?.cancel();
                    }
                  }
                },
                // Ignore premature fullscreen requests from the page shell.
                // Android enters landscape only after playerState reports ready.
                onExitFullscreen: (_) {
                  // Ignore provider/WebView fullscreen exit notifications.
                  // The app-level native player owns orientation and bars.
                },
                onLoadStop: (controller, url) async {
                  if (url != null) _sourceUrlByController[controller] = url.toString();
                  debugPrint('[KinoKino bootstrap] loaded: $url');
                  // Do not replace the Kinopoisk URL with a guessed
                  // kinokino.win URL. The site's real redirect changes the
                  // address to fixtyflux.cfd while preserving /series|film/ID
                  // and its query parameters. Let WebView follow that chain.
                  if (_isKinopoiskUrl(url)) {
                    debugPrint("[KinoKino bootstrap] waiting for the site redirect from Kinopoisk");
                    _scheduleKinopoiskRedirectFallback();
                    return;
                  }
                  await _installAdHiding(controller);
                  await _installStreamBridge(controller);
                  if (!_pageLoaded) {
                    _pageLoaded = true;
                    _scheduleTvControlsHide();
                    if (mounted) setState(() {
                      _playerLoading = false;
                      _tvPlayerReady = false;
                      _tvControlsVisible = true;
                    });
                    await _activateSitePlayer(controller);
                    if (mounted) setState(() {});
                    _schedulePlayerCheck(controller, const Duration(seconds: 12));
                  }
                },
                // Attach the original popup WebView in this screen. It
                // retains opener/session/referrer state and the site's user gesture.
                onCreateWindow: (_, action) async {
                  // The desired KinoKino player is embedded in the current page.
                  // Reject all new windows so ad pop-ups/pop-unders never load.
                  debugPrint('[KinoKino] blocked new window: ${action.request.url}');
                  return false;
                },
                onReceivedError: (controller, request, error) async {
                  debugPrint(
                    '[KinoKino bootstrap] error main=${request.isForMainFrame}: ${error.description}; ${request.url}',
                  );
                  if (request.isForMainFrame == true && mounted) {
                    final failedUri = Uri.tryParse(request.url.toString());
                    if (failedUri != null &&
                        (failedUri.host == 'kinopoisk.ru' || failedUri.host.endsWith('.kinopoisk.ru'))) {
                      debugPrint('[KinoKino bootstrap] Kinopoisk navigation failed before redirect: ${error.description}');
                      _fallbackFromKinopoisk('network error: ${error.description}');
                      return;
                    }
                    final currentUri = Uri.parse(_pageUrl.toString());
                    if (failedUri?.host == currentUri.host) {
                      _tryNextPlayerSource('network error: ${error.description}');
                    }
                  }
                },
                onReceivedHttpError: (controller, request, response) async {
                  if (request.isForMainFrame == true &&
                      (response.statusCode ?? 0) >= 400 &&
                      mounted) {
                    final failedUri = Uri.tryParse(request.url.toString());
                    if (failedUri != null &&
                        (failedUri.host == 'kinopoisk.ru' || failedUri.host.endsWith('.kinopoisk.ru'))) {
                      debugPrint('[KinoKino bootstrap] Kinopoisk HTTP error before site redirect: ${response.statusCode}');
                      _fallbackFromKinopoisk('HTTP ${response.statusCode}');
                      return;
                    }
                    final currentUri = Uri.parse(_pageUrl.toString());
                    if (failedUri?.host == currentUri.host) {
                      _tryNextPlayerSource('HTTP ${response.statusCode}');
                    }
                  }
                },
                  onConsoleMessage: (_, message) =>
                      debugPrint('[KinoKino bootstrap console] ${message.message}'),
                ),
              ),
            ),
          ),
          if (_playerWindowId != null)
            Positioned.fill(
              child: InAppWebView(
                key: ValueKey('kino-inline-player-$_playerWindowId'),
                windowId: _playerWindowId,
                onWebViewCreated: (controller) { _activePlayerController = controller; },
                initialSettings: _webSettings,
                initialUserScripts: _popupGuardScripts,
                onLoadStart: (controller, url) {
                  if (url != null) _sourceUrlByController[controller] = url.toString();
                  debugPrint('[KinoKino player] loading: $url');
                },
                shouldInterceptRequest: (controller, request) =>
                    _interceptAdResource(controller, request),
                shouldOverrideUrlLoading: (controller, action) async {
                  final target = action.request.url?.toString();
                  if (defaultTargetPlatform == TargetPlatform.android &&
                      action.isForMainFrame &&
                      !_isAllowedPlayerMainFrameUrl(target)) {
                    debugPrint('[KinoKino] blocked top-level redirect: $target');
                    return NavigationActionPolicy.CANCEL;
                  }
                  final source = _sourceUrlByController[controller] ?? _pageUrl.toString();
                  final listBlocked = target != null &&
                      AdFilterEngine.instance.shouldBlock(
                        rawUrl: target,
                        sourceUrl: source,
                        isMainFrame: action.isForMainFrame,
                        headers: null,
                      );
                  if (_isAdvertisingUrl(target) || listBlocked) {
                    debugPrint('[KinoKino player] blocked ad navigation: $target');
                    return NavigationActionPolicy.CANCEL;
                  }
                  return NavigationActionPolicy.ALLOW;
                },
                onLoadStop: (controller, url) async {
                  debugPrint('[KinoKino player] loaded: $url');
                  await _installAdHiding(controller);
                  await _installStreamBridge(controller);
                  _probePlayerWindow(controller);
                },
                onReceivedError: (_, request, error) => debugPrint(
                  '[KinoKino player] error main=${request.isForMainFrame}: ${error.description}; ${request.url}',
                ),
                onReceivedHttpError: (_, request, response) => debugPrint(
                  '[KinoKino player] HTTP ${response.statusCode} main=${request.isForMainFrame}: ${request.url}',
                ),
                onCloseWindow: (_) {
                  if (mounted) setState(() {
                    _playerWindowId = null;
                    _playerWindowOpened = false;
                  });
                  _leaveFullscreen();
                },
                // Do not enter Android's native WebView fullscreen mode.
                // The Flutter screen owns orientation and system-bar handling.
                onExitFullscreen: (_) {
                  // Ignore provider/WebView fullscreen exit notifications.
                  // The app-level native player owns orientation and bars.
                },
                onCreateWindow: (_, nested) async {
                  debugPrint('[KinoKino player] blocked nested popup: ${nested.request.url}');
                  return false;
                },
              ),
            ),
          if (_playerSourceHosts.length > 1 && _pageLoaded && !_playerLoading && _error == null)
            Positioned(
              top: 12,
              right: 12,
              child: SafeArea(
                child: PopupMenuButton<int>(
                  tooltip: 'Сменить плеер',
                  onSelected: _selectPlayerSource,
                  color: const Color(0xFF202124),
                  icon: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    decoration: BoxDecoration(
                      color: const Color(0xDD202124),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: const Color(0x66FFD21F)),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.swap_horiz_rounded, color: Color(0xFFFFD21F), size: 19),
                        SizedBox(width: 5),
                        Text('Сменить плеер', style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700)),
                      ],
                    ),
                  ),
                  itemBuilder: (context) => [
                    for (var i = 0; i < _playerSourceHosts.length; i++)
                      PopupMenuItem<int>(
                        value: i,
                        child: Row(
                          children: [
                            Icon(
                              i == _sourceAttemptIndex ? Icons.radio_button_checked : Icons.radio_button_off,
                              color: const Color(0xFFFFD21F),
                              size: 18,
                            ),
                            const SizedBox(width: 10),
                            Text('Плеер ${i + 1}', style: const TextStyle(color: Colors.white)),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          // On phones this route is a transparent resolver above PlayerScreen.
          // Never cover the native player's initial loading UI with a black page.
          if (widget.tvMode && !_pageLoaded && !_playerWindowOpened)
            const Positioned.fill(
              child: ColoredBox(color: Colors.black),
            ),
          if (widget.tvMode && _pageLoaded && _error == null &&
              (!_tvPlayerReady || !_tvControlsVisible))
            Positioned.fill(
              child: Focus(
                autofocus: true,
                onKeyEvent: _handleTvControlsKey,
                child: const IgnorePointer(child: SizedBox.expand()),
              ),
            ),
          if (widget.tvMode && _pageLoaded && _error == null && _tvPointerVisible) _buildTvPointer(),
          if (_tvPlayerReady && _pageLoaded && _error == null && _tvControlsVisible) _buildTvPlayerControls(),
          // The phone's native PlayerScreen already displays 'Поиск источников…'.
          // Keep this separate loading overlay only for the standalone TV flow.
          if (widget.tvMode && !_nativeStreamCaptured)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(
                      width: 34,
                      height: 34,
                      child: CircularProgressIndicator(
                        color: Colors.white,
                        strokeWidth: 2.5,
                      ),
                    ),
                    const SizedBox(height: 18),
                    Text(
                      _error ??
                          (_playerLoading
                              ? 'Загружаем видеоплеер…'
                              : (_pageLoaded
                                  ? 'Плеер готовится к запуску…'
                                  : 'Подключаем плеер…')),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 14,
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 16),
                      TextButton.icon(
                        onPressed: () async {
                          setState(() {
                            _error = null;
                            _pageLoaded = false;
                            _playerLoading = false;
                            _tvPlayerReady = false;
                            _tvControlsVisible = true;
                            _sourceAttemptIndex = 0;
                          });
                          _playerCheckToken++;
                          await _bootstrapController?.loadUrl(
                            urlRequest: URLRequest(url: _urlForSource(0)),
                          );
                        },
                        icon: const Icon(Icons.refresh, color: Colors.white),
                        label: const Text(
                          'Повторить',
                          style: TextStyle(color: Colors.white),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
        ],
      ),
      ),
    );
  }
}
