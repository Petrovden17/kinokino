import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview_forge/flutter_inappwebview_forge.dart';

import '../services/ad_filter_engine.dart';

class TvZagonkaScreen extends StatefulWidget {
  const TvZagonkaScreen({
    super.key,
    required this.title,
    this.kinopoiskId,
    this.isSeries = false,
    this.tvMode = true,
  });

  final String title;
  final int? kinopoiskId;
  final bool isSeries;
  final bool tvMode;

  @override
  State<TvZagonkaScreen> createState() => _TvZagonkaScreenState();
}

class _TvZagonkaScreenState extends State<TvZagonkaScreen> {
  bool get _isAndroidTv =>
      defaultTargetPlatform == TargetPlatform.android && widget.tvMode;

  InAppWebViewController? _bootstrapController;
  InAppWebViewController? _playerController;
  bool _pageLoaded = false;
  bool _playerLoading = false;
  bool _playerWindowOpened = false;
  int? _playerWindowId;
  bool _isFullscreen = false;
  int _sourceAttemptIndex = 0;
  int _playerCheckToken = 0;
  Timer? _tvCursorTimer;
  Offset _tvCursorPosition = Offset.zero;
  bool _tvCursorVisible = false;
  final FocusNode _tvRemoteFocusNode =
      FocusNode(debugLabel: 'KinoKino TV player remote');
  bool _tvPlayerReady = false;
  String? _error;
  final Expando<String> _sourceUrlByController = Expando<String>('kinoSourceUrl');

  @override
  void initState() {
    super.initState();
    AdFilterEngine.instance.initialize().then((_) {
      debugPrint('[KinoKino] network filter engine ready: ${AdFilterEngine.instance.ruleCount} rules');
    }).catchError((Object error) {
      debugPrint('[KinoKino] filter-list initialization failed: $error');
    });
  }

  static const List<String> _playerSourceHosts = <String>[
    'www.kinokino.win',
    'ggpoisk.ru',
    'sspoisk.ru',
    'kinobox.tv',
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

  Future<void> _selectPlayerSource(int index) async {
    if (!mounted || index < 0 || index >= _playerSourceHosts.length ||
        index == _sourceAttemptIndex) return;
    _playerCheckToken++;
    setState(() {
      _sourceAttemptIndex = index;
      _tvPlayerReady = false;
      _tvCursorVisible = false;
      _playerWindowId = null;
      _playerWindowOpened = false;
      _pageLoaded = false;
      _playerLoading = true;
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
      debugPrint('[KinoKino] no player source left after ' + reason);
      setState(() {
        _pageLoaded = false;
        _playerLoading = false;
        _error = 'На доступных источниках плеер не найден. Попробуй позже.';
      });
      return;
    }
    debugPrint('[KinoKino] player missing (' + reason + '), switching to ' + _playerSourceHosts[nextIndex]);
    setState(() {
      _sourceAttemptIndex = nextIndex;
      _pageLoaded = false;
      _playerLoading = false;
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
            if (el.tagName === 'VIDEO') return true;
            const u = (el.src || '').toLowerCase();
            return !!u && !/doubleclick|adservice|analytics|metrika|captcha|banner|reklam|advert|popunder/i.test(u);
          });
          const text = (document.body?.innerText || '').toLowerCase();
          const notFound = /ничего не найдено|фильм не найден|сериал не найден|материал не найден|контент не найден|страница не найдена|404|not found|no results/i.test(text);
          const hasLaunch = Array.from(document.querySelectorAll('a,button,[role="button"],input[type="button"],input[type="submit"]')).some((el) => {
            const t = ((el.innerText || el.value || el.getAttribute('aria-label') || '') + ' ' + (el.getAttribute('title') || '')).toLowerCase();
            return visible(el) && /смотреть|watch|play|воспроизвести|запустить/.test(t);
          });
          return hasPlayer ? 2 : ((notFound || !hasLaunch) ? 0 : 1);
        })();
      """;
      try {
        final result = await controller.evaluateJavascript(source: probe);
        final state = int.tryParse(result.toString()) ?? -1;
        if (state == 2) return;
        if (state == 0 || _playerLoading) {
          await _tryNextPlayerSource(state == 0 ? 'no embedded player / not found page' : 'player launch timed out');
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
    // The catalog/bootstrap document may navigate only among our configured
    // source domains. Video providers are loaded inside iframes, not as a new
    // top-level page. This stops betting-site popunders and redirect chains.
    return _playerSourceHosts.any((source) {
      final domain = source.startsWith('www.') ? source.substring(4) : source;
      return host == domain || host.endsWith('.$domain');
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

    final rawUrl = request.url.toString();
    final sourceUrl = _sourceUrlByController[controller] ?? _pageUrl.toString();
    if (request.isForMainFrame == true) {
      // Track the active document, but do not restrict legitimate player
      // provider domains: some sources redirect through their own domains.
      _sourceUrlByController[controller] = rawUrl;
    }
    final builtInBlocked = _isAdvertisingUrl(rawUrl);
    final listBlocked = AdFilterEngine.instance.shouldBlock(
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
              // Relay cursor clicks into nested, including cross-origin, player frames.
              window.addEventListener('message', (event) => {
                const cursor = event.data;
                if (!cursor || cursor.channel !== 'kino-tv-cursor-click') return;
                const el = document.elementFromPoint(cursor.x, cursor.y);
                if (!el) return;
                if (el.tagName === 'IFRAME' && el.contentWindow) {
                  const r = el.getBoundingClientRect();
                  el.contentWindow.postMessage({
                    channel: 'kino-tv-cursor-click',
                    x: cursor.x - r.left,
                    y: cursor.y - r.top
                  }, '*');
                  return;
                }
                try { el.focus({preventScroll:true}); } catch (_) {}
                const opts = {bubbles:true, cancelable:true, composed:true, view:window,
                  clientX:cursor.x, clientY:cursor.y, button:0, buttons:1};
                try { el.dispatchEvent(new PointerEvent('pointermove',
                  {...opts, pointerId:1, pointerType:'mouse', isPrimary:true})); } catch (_) {}
                el.dispatchEvent(new MouseEvent('mousemove', opts));
                try { el.dispatchEvent(new PointerEvent('pointerdown',
                  {...opts, pointerId:1, pointerType:'mouse', isPrimary:true})); } catch (_) {}
                el.dispatchEvent(new MouseEvent('mousedown', opts));
                try { el.dispatchEvent(new PointerEvent('pointerup',
                  {...opts, buttons:0, pointerId:1, pointerType:'mouse', isPrimary:true})); } catch (_) {}
                el.dispatchEvent(new MouseEvent('mouseup', {...opts, buttons:0}));
                el.dispatchEvent(new MouseEvent('click', {...opts, buttons:0, detail:1}));
              });
              window.addEventListener('message', (event) => {
                const data = event.data;
                if (!data || data.channel !== 'kino-tv-player') return;
                document.querySelectorAll('video').forEach((video) => { try {
                  if (data.action === 'playPause') video.paused ? video.play() : video.pause();
                  if (data.action === 'seekBack') video.currentTime = Math.max(0, video.currentTime - 10);
                  if (data.action === 'seekForward') video.currentTime = Math.min(video.duration || Infinity, video.currentTime + 10);
                  if (data.action === 'speed' && Number.isFinite(data.value)) video.playbackRate = data.value;
                  if (data.action === 'subtitles') Array.from(video.textTracks || []).forEach(track => track.mode = data.value ? 'showing' : 'disabled');
                } catch (_) {} });
              });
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
    await SystemChrome.setPreferredOrientations(const []);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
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
    const script = r"""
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
          console.log('[KinoKino] embedded player isolated in the original page');
          return true;
        };
        let exposed = false;
        let waitingForPlayer = false;
        let launchNotified = false;
        const notify = (state) => {
          try { window.flutter_inappwebview.callHandler('playerState', {state}); } catch (_) {}
        };
        const revealWhenReady = (target, isFrame) => {
          if (waitingForPlayer) return;
          waitingForPlayer = true;
          exposed = exposeOnly(target);
          let finished = false;
          const ready = () => {
            if (finished) return;
            finished = true;
            setTimeout(() => notify('ready'), 500);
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
        const detect = () => {
          if (exposed) return;
          const frame = playerFrame();
          if (frame) { revealWhenReady(frame, true); return; }
          const video = Array.from(document.querySelectorAll('video')).find(isVisible);
          if (video) revealWhenReady(video, false);
        };
        const launch = () => {
          const nodes = Array.from(document.querySelectorAll(
            'a,button,[role="button"],input[type="button"],input[type="submit"]'
          ));
          const candidate = nodes.find((node) => {
            const text = ((node.innerText || node.value || node.getAttribute('aria-label') || '') + ' ' +
              (node.getAttribute('title') || '')).trim().toLowerCase();
            return isVisible(node) &&
              /смотреть онлайн|смотреть фильм|смотреть сери|смотреть|watch online|watch now|play|воспроизвести|запустить/.test(text);
          });
          if (!candidate) return false;
          // Isolate only the launch control until it is tapped. Once the actual
          // embedded player appears, detect() replaces this view with the player.
          let branch = candidate;
          while (branch && branch !== document.body && branch.parentElement) {
            const parent = branch.parentElement;
            for (const sibling of Array.from(parent.children)) {
              if (sibling !== branch) sibling.style.setProperty('visibility', 'hidden', 'important');
            }
            branch.style.setProperty('visibility', 'visible', 'important');
            branch = parent;
          }
          Object.entries({
            position:'fixed', left:'50%', top:'50%', transform:'translate(-50%, -50%)',
            'z-index':'2147483647', visibility:'visible', opacity:'1',
            'pointer-events':'auto', 'min-width':'220px', 'min-height':'52px',
            'font-size':'16px', padding:'14px 24px', 'border-radius':'12px',
            background:'#202020', color:'#fff', border:'1px solid #666'
          }).forEach(([key,value]) => candidate.style.setProperty(key,value,'important'));
          if (!launchNotified) {
            launchNotified = true;
            notify('launch');
          }
          return true;
        };
        document.addEventListener('click', (event) => {
          const clicked = event.target && event.target.closest
            ? event.target.closest('a,button,[role="button"],input[type="button"],input[type="submit"]')
            : null;
          if (!clicked) return;
          const text = ((clicked.innerText || clicked.value || clicked.getAttribute('aria-label') || '') + ' ' +
            (clicked.getAttribute('title') || '')).trim().toLowerCase();
          if (/смотреть онлайн|смотреть фильм|смотреть сери|смотреть|watch online|watch now|play|воспроизвести|запустить/.test(text)) notify('loading');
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
    """;
    try {
      await controller.evaluateJavascript(source: script);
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
    if (args.isEmpty || args.first is! Map) return;
    final data = Map<String, dynamic>.from(args.first as Map);
    final rawUrl = data['url']?.toString() ?? '';
    final kind = data['kind']?.toString() ?? '';
    debugPrint('[StreamBridge] detected $kind: $rawUrl');
    // Keep the source browsing context. A bare iframe URL in a new WebView
    // can lose the site's opener, referrer and session state.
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


  void _showTvCursor() {
    if (!_isAndroidTv || !_tvPlayerReady || !mounted) return;
    final size = MediaQuery.of(context).size;
    if (!_tvCursorVisible) {
      setState(() {
        _tvCursorVisible = true;
        _tvCursorPosition = Offset(size.width / 2, size.height / 2);
      });
    }
    _tvCursorTimer?.cancel();
    _tvCursorTimer = Timer(const Duration(seconds: 4), () {
      if (!mounted || !_tvCursorVisible) return;
      setState(() => _tvCursorVisible = false);
    });
  }

  void _moveTvCursor(LogicalKeyboardKey key) {
    if (!widget.tvMode || !_tvPlayerReady || !mounted) return;
    final size = MediaQuery.of(context).size;
    const step = 17.0;
    var current = _tvCursorVisible
        ? _tvCursorPosition
        : Offset(size.width / 2, size.height / 2);
    if (key == LogicalKeyboardKey.arrowLeft) current = current.translate(-step, 0);
    if (key == LogicalKeyboardKey.arrowRight) current = current.translate(step, 0);
    if (key == LogicalKeyboardKey.arrowUp) current = current.translate(0, -step);
    if (key == LogicalKeyboardKey.arrowDown) current = current.translate(0, step);
    setState(() {
      _tvCursorPosition = Offset(
        current.dx.clamp(12.0, size.width - 12.0).toDouble(),
        current.dy.clamp(12.0, size.height - 12.0).toDouble(),
      );
      _tvCursorVisible = true;
    });
    _tvCursorTimer?.cancel();
    _tvCursorTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _tvCursorVisible = false);
    });
  }

  Future<void> _clickTvCursor() async {
    final controller = _bootstrapController;
    if (!widget.tvMode || !_tvPlayerReady || controller == null) return;
    final viewSize = MediaQuery.of(context).size;
    final point = _tvCursorVisible
        ? _tvCursorPosition
        : Offset(viewSize.width / 2, viewSize.height / 2);
    final x = point.dx;
    final y = point.dy;
    final script = """
      (() => {
        const x = $x * window.innerWidth / \${viewSize.width};
        const y = $y * window.innerHeight / \${viewSize.height};
        const el = document.elementFromPoint(x, y);
        if (!el) return false;
        if (el.tagName === 'IFRAME' && el.contentWindow) {
          const r = el.getBoundingClientRect();
          el.contentWindow.postMessage({
            channel: 'kino-tv-cursor-click',
            x: x - r.left, y: y - r.top
          }, '*');
          try { el.focus(); } catch (_) {}
          return true;
        }
        try { el.focus({preventScroll:true}); } catch (_) {}
        const options = {bubbles:true, cancelable:true, composed:true,
          view:window, clientX:x, clientY:y, button:0, buttons:1};
        try { el.dispatchEvent(new PointerEvent('pointermove',
          {...options, pointerId:1, pointerType:'mouse', isPrimary:true})); } catch (_) {}
        el.dispatchEvent(new MouseEvent('mousemove', options));
        try { el.dispatchEvent(new PointerEvent('pointerdown',
          {...options, pointerId:1, pointerType:'mouse', isPrimary:true})); } catch (_) {}
        el.dispatchEvent(new MouseEvent('mousedown', options));
        try { el.dispatchEvent(new PointerEvent('pointerup',
          {...options, buttons:0, pointerId:1, pointerType:'mouse', isPrimary:true})); } catch (_) {}
        el.dispatchEvent(new MouseEvent('mouseup', {...options, buttons:0}));
        el.dispatchEvent(new MouseEvent('click', {...options, buttons:0, detail:1}));
        if (el.matches('button,[role="button"],input[type="button"],input[type="submit"]')) {
          try { el.click(); } catch (_) {}
        }
        return true;
      })();
    """;
    try {
      final result = await controller.evaluateJavascript(source: script);
      debugPrint('[KinoKino TV] cursor click dispatched to player: $result');
    } catch (e) {
      debugPrint('[KinoKino TV] cursor click failed: $e');
    }
    _showTvCursor();
  }

  KeyEventResult _handleTvRemoteKey(FocusNode node, KeyEvent event) {
    if (!widget.tvMode || event is! KeyDownEvent || !_tvPlayerReady) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      _moveTvCursor(key);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.gameButtonA ||
        key == LogicalKeyboardKey.mediaPlayPause) {
      _clickTvCursor();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    _tvCursorTimer?.cancel();
    _playerController = null;
    _tvRemoteFocusNode.dispose();
    SystemChrome.setPreferredOrientations(const []);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _playerWindowId == null,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && _playerWindowId != null) {
          setState(() {
            _playerWindowId = null;
            _playerWindowOpened = false;
          });
          _leaveFullscreen();
        }
      },
      child: Scaffold(
      backgroundColor: Colors.black,
      body: Focus(
        focusNode: _tvRemoteFocusNode,
        autofocus: true,
        onKeyEvent: _handleTvRemoteKey,
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: _showTvCursor,
          child: Stack(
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
              ignoring: _playerWindowId != null,
              child: Opacity(
                opacity: _playerWindowId == null ? 1 : 0,
                child: InAppWebView(
                initialUrlRequest: URLRequest(url: _pageUrl),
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
                          _tvPlayerReady = false;
                          _tvCursorVisible = false;
                        });
                        final current = _bootstrapController;
                        if (current != null) _schedulePlayerCheck(current, const Duration(seconds: 20));
                      } else if (mounted && state == 'launch') {
                        setState(() {
                          _playerLoading = false;
                        });
                      } else if (mounted && state == 'ready') {
                        _playerCheckToken++;
                        setState(() {
                          _playerLoading = false;
                          _tvPlayerReady = true;
                        });
                        _showTvCursor();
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
                  final listBlocked = target != null &&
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
                  if (url != null) _sourceUrlByController[controller] = url.toString();
                },
                onLoadStop: (controller, url) async {
                  if (url != null) _sourceUrlByController[controller] = url.toString();
                  debugPrint('[KinoKino bootstrap] loaded: $url');
                  await _installAdHiding(controller);
                  await _installStreamBridge(controller);
                  if (!_pageLoaded) {
                    _pageLoaded = true;
                    if (mounted) setState(() => _playerLoading = true);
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
                onReceivedError: (_, request, error) {
                  debugPrint(
                    '[KinoKino bootstrap] error main=${request.isForMainFrame}: ${error.description}; ${request.url}',
                  );
                  if (request.isForMainFrame == true && mounted) {
                    setState(() => _error =
                        'Не удалось подготовить плеер. Проверь подключение и попробуй ещё раз.');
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
                initialSettings: _webSettings,
                initialUserScripts: _popupGuardScripts,
                onWebViewCreated: (controller) {
                  _playerController = controller;
                },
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
                  _playerController = controller;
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
                onEnterFullscreen: (_) => _enterFullscreen(),
                onExitFullscreen: (_) => _leaveFullscreen(),
                onCreateWindow: (_, nested) async {
                  debugPrint('[KinoKino player] blocked nested popup: ${nested.request.url}');
                  return false;
                },
              ),
            ),
          if (_pageLoaded && !_playerLoading && _error == null)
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
          if (_isAndroidTv && _tvPlayerReady && _tvCursorVisible)
            Positioned(
              left: _tvCursorPosition.dx - 18,
              top: _tvCursorPosition.dy - 18,
              child: IgnorePointer(
                child: Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: const Color(0x22FFFFFF),
                    border: Border.all(color: const Color(0xFFFFD21F), width: 3),
                    boxShadow: const [BoxShadow(color: Color(0x99000000), blurRadius: 8)],
                  ),
                  child: const Center(
                    child: DecoratedBox(
                      decoration: BoxDecoration(color: Color(0xFFFFD21F), shape: BoxShape.circle),
                      child: SizedBox(width: 6, height: 6),
                    ),
                  ),
                ),
              ),
            ),
          if (!_playerWindowOpened && (!_pageLoaded || _playerLoading))
            const Positioned.fill(
              child: ColoredBox(color: Colors.black),
            ),
          if (!_playerWindowOpened && (!_pageLoaded || _playerLoading))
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
        ),
      ),
    );
  }
}
