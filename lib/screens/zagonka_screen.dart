import 'dart:async';
import 'dart:convert';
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
    this.imdbId,
    this.year,
    this.isSeries = false,
  });

  final String title;
  final int? kinopoiskId;
  final String? imdbId;
  final int? year;
  final bool isSeries;

  @override
  State<ZagonkaScreen> createState() => _ZagonkaScreenState();
}

class _ZagonkaScreenState extends State<ZagonkaScreen> {
  InAppWebViewController? _bootstrapController;
  bool _pageLoaded = false;
  bool _playerLoading = false;
  bool _playerWindowOpened = false;
  bool _showInlinePlayer = false;
  bool _showPopupPlayer = false;
  int? _playerWindowId;
  bool _isFullscreen = false;
  int _sourceAttemptIndex = 0;
  int _playerCheckToken = 0;
  String? _error;
  final Expando<String> _sourceUrlByController = Expando<String>('kinoSourceUrl');

  @override
  void initState() {
    super.initState();
    // Without a Kinopoisk ID, only KinoBox supports direct IMDb/title search.
    if (widget.kinopoiskId == null || widget.kinopoiskId! <= 0) {
      _sourceAttemptIndex = _playerSourceHosts.indexOf('kinobox.tv');
    }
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
    if (id == null || id <= 0) {
      return WebUri('https://kinobox.tv/');
    }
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
      _playerWindowId = null;
      _playerWindowOpened = false;
      _showInlinePlayer = false;
      _showPopupPlayer = false;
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
        _playerWindowId = null;
        _playerWindowOpened = false;
        _showInlinePlayer = false;
        _showPopupPlayer = false;
        _playerLoading = false;
        _error = 'На доступных источниках плеер не найден. Попробуй позже.';
      });
      return;
    }
    debugPrint('[KinoKino] player missing (' + reason + '), switching to ' + _playerSourceHosts[nextIndex]);
    setState(() {
      _sourceAttemptIndex = nextIndex;
      _pageLoaded = false;
      _playerWindowId = null;
      _playerWindowOpened = false;
      _showInlinePlayer = false;
      _showPopupPlayer = false;
      _playerLoading = true;
      _error = null;
    });
    await _bootstrapController?.loadUrl(
      urlRequest: URLRequest(url: _urlForSource(nextIndex)),
    );
  }

  void _schedulePlayerCheck(InAppWebViewController controller, Duration delay, {bool popup = false}) {
    final token = ++_playerCheckToken;
    Future<void>.delayed(delay, () async {
      if (!mounted || token != _playerCheckToken || (!popup && _playerWindowOpened)) return;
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
          return hasPlayer ? 2 : 0;
        })();
      """;
      try {
        final result = await controller.evaluateJavascript(source: probe);
        final state = int.tryParse(result.toString()) ?? -1;
        if (state == 2) {
          if (mounted) setState(() {
            _playerLoading = false;
            if (popup) { _showPopupPlayer = true; } else { _showInlinePlayer = true; }
          });
          return;
        }
        if (state == 0) {
          await _tryNextPlayerSource(popup
              ? 'popup opened but contains no playable video'
              : 'no video or player iframe detected');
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

  // Do not globally disable window.open or target=_blank: legitimate
  // catalogue sources launch playback in a new window. Native callbacks below
  // filter advertising URLs while preserving the real player window.
  UnmodifiableListView<UserScript> get _popupGuardScripts =>
      UnmodifiableListView<UserScript>(const <UserScript>[]);

  InAppWebViewSettings get _webSettings => InAppWebViewSettings(
        javaScriptEnabled: true,
        javaScriptCanOpenWindowsAutomatically: true,
        mediaPlaybackRequiresUserGesture: false,
        allowsInlineMediaPlayback: true,
        domStorageEnabled: true,
        databaseEnabled: true,
        thirdPartyCookiesEnabled: true,
        hardwareAcceleration: true,
        enableEncryptedMedia: true,
        enableMedia: true,
        isElementFullscreenEnabled: true,
        supportMultipleWindows: true,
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
  Future<void> _initializeKinoboxTitleSearch(
    InAppWebViewController controller,
  ) async {
    final imdb = (widget.imdbId ?? '').trim();
    final title = widget.title.trim();
    final year = widget.year ?? 0;
    final script = '''
      (() => {
        if (window.__kinoTitleSearchStarted) return;
        window.__kinoTitleSearchStarted = true;
        document.documentElement.style.cssText = 'background:#000!important;height:100%;margin:0';
        document.body.innerHTML = '<div id="kino-title-search-player" style="width:100vw;height:100vh;background:#000"></div>';
        const loader = document.createElement('script');
        loader.src = 'https://kinobox.tv/kinobox.js';
        loader.onload = () => {
          try {
            const container = document.getElementById('kino-title-search-player');
            const runSearch = (search) => {
              container.innerHTML = '';
              const player = new Kinobox('#kino-title-search-player', {search});
              player.init();
              console.log('[KinoKino] KinoBox search initialized', search);
            };
            if (${jsonEncode(imdb)}) {
              runSearch({imdb: ${jsonEncode(imdb)}});
              // Some source indexes know the title before they know its IMDb ID.
              // Retry by title/year if the exact IMDb lookup did not create a player.
              setTimeout(() => {
                const hasEmbed = Array.from(document.querySelectorAll('#kino-title-search-player iframe, #kino-title-search-player video'))
                  .some((node) => {
                    const rect = node.getBoundingClientRect();
                    return rect.width > 100 && rect.height > 60;
                  });
                if (!hasEmbed) runSearch({title: ${jsonEncode(title)}, year: $year});
              }, 12000);
            } else {
              runSearch({title: ${jsonEncode(title)}, year: $year});
            }
          } catch (error) {
            console.error('[KinoKino] KinoBox search init failed', error);
          }
        };
        loader.onerror = () => console.error('[KinoKino] kinobox.js failed to load');
        document.head.appendChild(loader);
      })();
    ''';
    try {
      await controller.evaluateJavascript(source: script);
    } catch (e) {
      debugPrint('[KinoKino] title/IMDb player initialization failed: $e');
    }
  }

  Future<void> _activateSitePlayer(InAppWebViewController controller) async {
    // Keep source pages hidden. Launch the site's play control and expose only
    // the actual video/iframe; a popup is attached as a child WebView.
    const script = r"""
      (() => {
        if (window.__kinoPlayerEngineInstalled) return;
        window.__kinoPlayerEngineInstalled = true;
        let ready = false, clicked = false;
        const notify = state => { try { window.flutter_inappwebview.callHandler('playerState',{state}); } catch (_) {} };
        const visible = el => {
          const r=el.getBoundingClientRect(), s=getComputedStyle(el);
          return r.width>100 && r.height>60 && s.display!=='none' && s.visibility!=='hidden' && Number(s.opacity)>0;
        };
        const visibleControl = el => {
          const r=el.getBoundingClientRect(), s=getComputedStyle(el);
          return r.width>24 && r.height>20 && s.display!=='none' && s.visibility!=='hidden' && Number(s.opacity)>0;
        };
        const isAd = raw => /doubleclick|googlesyndication|googleadservices|adservice|analytics|metrika|captcha|banner|reklam|advert|popunder|taboola|outbrain|mgid|popads|exoclick/i.test(raw||'');
        const findPlayer = () => {
          const frames=Array.from(document.querySelectorAll('iframe')).filter(f=>{
            if(!f.src || !visible(f) || isAd(f.src) || /^(about:blank|javascript:)/i.test(f.src)) return false;
            const meta=[f.src,f.title||'',f.id||'',typeof f.className==='string'?f.className:''].join(' ').toLowerCase();
            const r=f.getBoundingClientRect();
            return /player|video|embed|stream|kodik|alloha|collaps|videocdn|kinogo|movie|watch/i.test(meta) ||
              (r.width>=Math.min(280,innerWidth*.5) && r.height>=Math.min(150,innerHeight*.3));
          });
          frames.sort((a,b)=>{
            const score=f=>(/player|video|embed|stream|kodik|alloha|collaps|videocdn/i.test([f.src,f.title||'',f.id||'',f.className||''].join(' '))?100:0)+
              Math.min(50,Math.round(f.getBoundingClientRect().width/Math.max(1,innerWidth)*50));
            return score(b)-score(a);
          });
          if(frames.length) return {node:frames[0],frame:true};
          const v=Array.from(document.querySelectorAll('video')).find(x=>visible(x)&&(x.videoWidth>0||x.readyState>=2));
          return v?{node:v,frame:false}:null;
        };
        const expose = target => {
          let branch=target;
          while(branch&&branch!==document.body&&branch.parentElement){
            const parent=branch.parentElement;
            for(const sibling of Array.from(parent.children)) if(sibling!==branch) sibling.style.setProperty('display','none','important');
            branch=parent;
          }
          document.documentElement.style.cssText+=';background:#000!important;overflow:hidden!important;width:100%!important;height:100%!important';
          document.body.style.cssText+=';background:#000!important;overflow:hidden!important;margin:0!important;padding:0!important;width:100%!important;height:100%!important';
          Object.entries({position:'fixed',inset:'0',width:'100vw',height:'100dvh',maxWidth:'100vw',maxHeight:'100dvh',zIndex:'2147483647',border:'0',margin:'0',display:'block',visibility:'visible',opacity:'1'})
            .forEach(([k,v])=>target.style.setProperty(k.replace(/[A-Z]/g,m=>'-'+m.toLowerCase()),v,'important'));
        };
        const detect=()=>{
          if(ready) return true;
          const found=findPlayer(); if(!found) return false;
          ready=true; expose(found.node);
          let sent=false; const done=()=>{if(!sent){sent=true;notify('ready');}};
          if(found.frame){found.node.addEventListener('load',done,{once:true});setTimeout(done,1800);}
          else if(found.node.readyState>=2&&found.node.videoWidth>0) done();
          else {found.node.addEventListener('loadeddata',done,{once:true});found.node.addEventListener('canplay',done,{once:true});setTimeout(done,4000);}
          return true;
        };
        const findLaunch=()=>{
          const nodes=Array.from(document.querySelectorAll('a,button,[role="button"],input[type="button"],input[type="submit"],.play,.play-btn,.watch,.watch-btn,[class*="play"],[class*="watch"]'));
          return nodes.find(n=>{
            if(!visibleControl(n)) return false;
            const label=((n.innerText||n.value||n.getAttribute('aria-label')||'')+' '+(n.getAttribute('title')||'')+' '+(typeof n.className==='string'?n.className:'')).toLowerCase();
            const href=n.href||n.getAttribute('href')||'';
            return /смотреть|watch|play|воспроизвести|запустить|start/.test(label)&&!isAd(href);
          });
        };
        const scan=()=>{
          if(detect()) return;
          if(!clicked){
            const button=findLaunch();
            if(button){clicked=true;notify('loading');try{button.click();}catch(e){console.warn('[KinoKino] play click failed',e);}
              setTimeout(detect,300);setTimeout(detect,1200);setTimeout(detect,3000);
            }
          }
        };
        new MutationObserver(scan).observe(document.documentElement,{childList:true,subtree:true,attributes:true,attributeFilter:['src','style','class']});
        scan(); const timer=setInterval(scan,500);
        setTimeout(()=>{scan();if(!ready){clearInterval(timer);notify('missing');}},17000);
      })();
    """;
    try { await controller.evaluateJavascript(source: script); }
    catch (e) { debugPrint('[KinoKino] automatic player launch failed: $e'); }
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

  void _registerPlayerStateHandler(InAppWebViewController controller) {
    controller.addJavaScriptHandler(handlerName: 'playerState', callback: (args) {
      final state=args.isNotEmpty&&args.first is Map?(args.first as Map)['state']?.toString():null;
      if(!mounted) return {'accepted':true};
      if(state=='loading') setState(()=>_playerLoading=true);
      else if(state=='ready'){
        _playerCheckToken++;
        setState((){
          _playerLoading=false;
          if(identical(controller,_bootstrapController)) _showInlinePlayer=true;
          else _showPopupPlayer=true;
        });
      } else if(state=='missing'){
        if(identical(controller,_bootstrapController)&&_playerWindowOpened) return {'accepted':true};
        unawaited(_tryNextPlayerSource('no playable player found after automatic launch'));
      }
      return {'accepted':true};
    });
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

  @override
  void dispose() {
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
              ignoring: !_showInlinePlayer || _playerWindowId != null,
              child: Opacity(
                opacity: _showInlinePlayer && _playerWindowId == null ? 1 : 0,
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
                  _registerPlayerStateHandler(controller);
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
                    if (widget.kinopoiskId == null || widget.kinopoiskId! <= 0) {
                      await _initializeKinoboxTitleSearch(controller);
                    }
                    await _activateSitePlayer(controller);
                    if (mounted) setState(() {});
                    _schedulePlayerCheck(
                      controller,
                      Duration(seconds: widget.kinopoiskId == null || widget.kinopoiskId! <= 0 ? 28 : 18),
                    );
                  }
                },
                // Attach the original popup WebView in this screen. It
                // retains opener/session/referrer state and the site's user gesture.
                onCreateWindow: (_, action) async {
                  final target = action.request.url?.toString() ?? '';
                  if (_isAdvertisingUrl(target)) {
                    debugPrint('[KinoKino] blocked advertising popup: $target');
                    return false;
                  }
                  debugPrint('[KinoKino] opening source/player window: $target');
                  if (!mounted) return false;
                  setState(() {
                    _playerWindowId = action.windowId;
                    _playerWindowOpened = true;
                    _showInlinePlayer = false;
                    _showPopupPlayer = false;
                    _playerLoading = true;
                    _error = null;
                  });
                  return true;
                },
                onReceivedError: (controller, request, error) {
                  debugPrint(
                    '[KinoKino bootstrap] error main=${request.isForMainFrame}: ${error.description}; ${request.url}',
                  );
                  if (request.isForMainFrame == true && mounted) {
                    // A source can be offline or redirect to an unreachable
                    // destination. Try the next configured source automatically
                    // instead of leaving the user on a permanent error screen.
                    unawaited(_tryNextPlayerSource(error.description));
                  }
                },
                onReceivedHttpError: (controller, request, response) {
                  if (request.isForMainFrame == true &&
                      (response.statusCode ?? 0) >= 400 && mounted) {
                    debugPrint(
                      '[KinoKino bootstrap] HTTP ${response.statusCode}: ${request.url}',
                    );
                    unawaited(_tryNextPlayerSource(
                      'HTTP ${response.statusCode}',
                    ));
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
                onLoadStart: (controller, url) {
                  if (url != null) _sourceUrlByController[controller] = url.toString();
                  debugPrint('[KinoKino player] loading: $url');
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
                    debugPrint('[KinoKino player] blocked ad navigation: $target');
                    return NavigationActionPolicy.CANCEL;
                  }
                  return NavigationActionPolicy.ALLOW;
                },
                onWebViewCreated: (controller) { _registerPlayerStateHandler(controller); },
                onLoadStop: (controller, url) async {
                  debugPrint('[KinoKino player] loaded: $url');
                  await _installAdHiding(controller);
                  await _installStreamBridge(controller);
                  await _activateSitePlayer(controller);
                  _schedulePlayerCheck(controller, const Duration(seconds: 18), popup: true);
                  _probePlayerWindow(controller);
                },
                onReceivedError: (_, request, error) {
                  debugPrint('[KinoKino player] error main=${request.isForMainFrame}: ${error.description}; ${request.url}');
                  if(request.isForMainFrame==true&&mounted) unawaited(_tryNextPlayerSource('player window failed: ${error.description}'));
                },
                onReceivedHttpError: (_, request, response) {
                  debugPrint('[KinoKino player] HTTP ${response.statusCode} main=${request.isForMainFrame}: ${request.url}');
                  if (request.isForMainFrame == true &&
                      (response.statusCode ?? 0) >= 400 && mounted) {
                    unawaited(_tryNextPlayerSource('player window HTTP ${response.statusCode}'));
                  }
                },
                onCloseWindow: (_) {
                  if (mounted) setState(() {
                    _playerWindowId = null;
                    _playerWindowOpened = false;
                    _showPopupPlayer = false;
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
          if ((_showInlinePlayer || _showPopupPlayer) && !_playerLoading && _error == null)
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
          if (!_showInlinePlayer && !_showPopupPlayer && (!_pageLoaded || _playerLoading))
            const Positioned.fill(
              child: ColoredBox(color: Colors.black),
            ),
          if (!_showInlinePlayer && !_showPopupPlayer && (!_pageLoaded || _playerLoading))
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
                            _playerWindowId = null;
                            _playerWindowOpened = false;
                            _showInlinePlayer = false;
                            _showPopupPlayer = false;
                            _playerLoading = true;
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
