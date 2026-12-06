import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:http/http.dart' as http;

import 'models.dart';

/// Public channel sources.
class Sources {
  static const iptvOrgApi = 'https://iptv-org.github.io/api';
  static const freeTv =
      'https://raw.githubusercontent.com/Free-TV/IPTV/master/playlist.m3u8';
  static const famelack =
      'https://raw.githubusercontent.com/famelack/famelack-channels/main/tv/categories';

  /// FreetuxTV database: WebTV (type 1) with status "Working" (2).
  static String freetuxtv(int page) =>
      'https://database.freetuxtv.net/WebStream/index'
      '?WebStreamSearchForm%5BType%5D=1&WebStreamSearchForm%5BStatus%5D=2'
      '${page > 1 ? '&WebStream_page=$page' : ''}';

  /// Free ad-supported TV (FAST) of smart-TV makers and streaming services,
  /// collected by apsattv.com: LG Channels and Samsung TV Plus per country,
  /// Xumo, TCL, Vizio, Tablo, Local Now, Distro TV, Vidaa.
  static const fastBase = 'https://www.apsattv.com';

  /// (file, country, geo-blocked outside that country)
  static const fastLists = <(String, String?, bool)>[
    ('arlg', 'AR', false), ('atlg', 'AT', false), ('aulg', 'AU', false),
    ('belg', 'BE', false), ('brlg', 'BR', false), ('calg', 'CA', false),
    ('chlg', 'CH', false), ('cllg', 'CL', false), ('colg', 'CO', false),
    ('delg', 'DE', false), ('dklg', 'DK', false), ('eslg', 'ES', false),
    ('filg', 'FI', false), ('frlg', 'FR', false), ('gblg', 'UK', false),
    ('ielg', 'IE', false), ('inlg', 'IN', false), ('itlg', 'IT', false),
    ('jplg', 'JP', false), ('krlg', 'KR', false), ('lulg', 'LU', false),
    ('mxlg', 'MX', false), ('nllg', 'NL', false), ('nolg', 'NO', false),
    ('nzlg', 'NZ', false), ('pelg', 'PE', false), ('ptlg', 'PT', false),
    ('sglg', 'SG', false), ('selg', 'SE', false), ('uslg', 'US', true),
    ('ssungph', 'PH', false), ('ssungth', 'TH', false),
    ('ssungsg', 'SG', false), ('ssungnz', 'NZ', false),
    ('xumo', 'US', true), ('tclplus', 'US', true), ('vizio', 'US', true),
    ('tablo', 'US', true), ('localnow', 'US', true), ('distro', 'US', true),
    // Several countries: the country is in the name, e.g. "... (GB)".
    ('vidaa', null, false),
  ];
}

/// Categories SlaxxTV offers as filters (iptv-org category ids).
const kCategories = ['movies', 'series', 'documentary', 'news', 'music'];

/// How long streams may take to answer.
enum TestMode {
  /// Streams must answer quickly (about 3-4 seconds).
  quick,

  /// Streams get more time (up to about 15 seconds).
  intensive,
}

class _Timing {
  const _Timing(this.connect, this.response, this.data, this.parallel);
  final Duration connect, response, data;
  final int parallel;

  static _Timing of(TestMode m) => m == TestMode.quick
      ? const _Timing(Duration(seconds: 3), Duration(seconds: 4),
          Duration(seconds: 3), 48)
      : const _Timing(Duration(seconds: 10), Duration(seconds: 15),
          Duration(seconds: 12), 24);
}

enum ScanPhase { downloading, checking, done }

/// Snapshot of a running channel search / channel test.
class ScanProgress {
  const ScanProgress({
    this.phase = ScanPhase.downloading,
    this.message = 'Downloading channel lists...',
    this.total = 0,
    this.checked = 0,
    this.found = 0,
    this.vpn = 0,
    this.recent = const [],
    this.duplicates = 0,
  });

  /// Channels removed by the clean up (same stream address).
  final int duplicates;

  final ScanPhase phase;
  final String message;
  final int total;
  final int checked;

  /// Working channels so far.
  final int found;
  final int vpn;

  /// The last working channels, newest first.
  final List<Channel> recent;

  /// Streams that did not answer.
  int get dead => checked - found;
}

enum _Result { ok, vpn, dead }

/// Downloads the public channel lists and tests streams,
/// like the channel search of a real TV.
class ChannelScanner {
  ChannelScanner({this.mode = TestMode.quick});

  final TestMode mode;

  static const _defaultUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0 Safari/537.36';

  /// Country code -> name.
  final Map<String, String> countryNames = {};

  bool _cancelled = false;
  bool get cancelled => _cancelled;

  /// Stops the search / test. Results so far are kept.
  void cancel() => _cancelled = true;

  // ===================================================================
  // Update: download the newest lists and test them
  // ===================================================================

  Future<ChannelDb> run(void Function(ScanProgress) onProgress) async {
    onProgress(const ScanProgress());

    final candidates = <Channel>[];
    final seenUrls = <String>{};
    var sourcesOk = 0;

    // ---- 1. iptv-org (main source, has geo-blocked label + categories) ----
    try {
      onProgress(const ScanProgress(message: 'Downloading iptv-org lists...'));
      final results = await Future.wait([
        _getJson('${Sources.iptvOrgApi}/countries.json'),
        _getJson('${Sources.iptvOrgApi}/channels.json'),
        _getJson('${Sources.iptvOrgApi}/streams.json'),
        _getJson('${Sources.iptvOrgApi}/blocklist.json'),
        _getJson('${Sources.iptvOrgApi}/logos.json')
            .catchError((_) => <dynamic>[]),
      ]);
      for (final c in results[0] as List) {
        final m = c as Map<String, dynamic>;
        countryNames[(m['code'] as String).toUpperCase()] = m['name'] as String;
      }
      final channelInfo = <String, Map<String, dynamic>>{};
      for (final c in results[1] as List) {
        final m = c as Map<String, dynamic>;
        channelInfo[m['id'] as String] = m;
      }
      // Channel logos - SVG cannot be shown, so they are skipped.
      final logos = <String, String>{};
      for (final l in results[4] as List) {
        final m = l as Map<String, dynamic>;
        final ch = m['channel'] as String?;
        final url = m['url'] as String?;
        if (ch == null || url == null) continue;
        if ((m['format'] as String?)?.toUpperCase() == 'SVG' ||
            url.toLowerCase().endsWith('.svg')) {
          continue;
        }
        // Prefer the logo without feed (the main logo).
        if (!logos.containsKey(ch) || m['feed'] == null) logos[ch] = url;
      }
      final blocked = <String>{
        for (final b in results[3] as List)
          (b as Map<String, dynamic>)['channel'] as String,
      };

      for (final s in results[2] as List) {
        final m = s as Map<String, dynamic>;
        final url = (m['url'] as String?)?.trim() ?? '';
        if (url.isEmpty || !seenUrls.add(url)) continue;

        final chId = m['channel'] as String?;
        final info = chId == null ? null : channelInfo[chId];
        if (chId != null && blocked.contains(chId)) continue;
        if (info != null) {
          if (info['is_nsfw'] == true) continue;
          if (info['closed'] != null) continue;
        }

        final labels = <String>[
          if (m['label'] is String) m['label'] as String,
          if (m['labels'] is List) ...(m['labels'] as List).cast<String>(),
        ];
        final title = (m['title'] as String?)?.trim();
        final name = (title != null && title.isNotEmpty)
            ? title
            : (info?['name'] as String?) ?? chId ?? 'Unknown';
        var country = (info?['country'] as String?)?.toUpperCase() ?? '';
        if (country.isEmpty && chId != null && chId.contains('.')) {
          // Channel ids look like "BBCOne.uk" - the suffix is the country.
          country = chId.split('.').last.split('@').first.toUpperCase();
        }
        final cats = ((info?['categories'] as List?) ?? const [])
            .whereType<String>()
            .where(kCategories.contains)
            .toList();

        candidates.add(Channel(
          name: name,
          countryCode: country.isEmpty ? 'XX' : country,
          url: url,
          referrer: m['referrer'] as String?,
          userAgent: m['user_agent'] as String?,
          quality: m['quality'] as String?,
          geoBlocked: labels.any((l) => l.toLowerCase().contains('geo')),
          notAlways: labels.any((l) => l.contains('24/7')),
          source: 'iptv-org',
          categories: cats,
          logo: chId == null ? null : logos[chId],
          channelId: chId,
        ));
      }
      sourcesOk++;
    } catch (_) {
      // Continue with the other source.
    }
    if (_cancelled) return _db([]);

    // ---- 2. Free-TV/IPTV (curated, smaller) ----
    try {
      onProgress(const ScanProgress(message: 'Downloading Free-TV list...'));
      final text = await _getText(Sources.freeTv);
      for (final c in _parseFreeTv(text)) {
        if (seenUrls.add(c.url)) candidates.add(c);
      }
      sourcesOk++;
    } catch (_) {
      // Ignore - iptv-org alone is fine.
    }
    if (_cancelled) return _db([]);

    // ---- 3. Famelack (ex tv.garden) ----
    try {
      onProgress(const ScanProgress(message: 'Downloading Famelack list...'));
      final all = await _getJson('${Sources.famelack}/all.json') as List;
      // Categories come from extra files (by channel id).
      final catOf = <String, Set<String>>{};
      for (final cat in kCategories) {
        try {
          final list = await _getJson('${Sources.famelack}/$cat.json') as List;
          for (final e in list) {
            final id = (e as Map)['nanoid'] as String?;
            if (id != null) catOf.putIfAbsent(id, () => {}).add(cat);
          }
        } catch (_) {}
      }
      for (final e in all) {
        final m = e as Map<String, dynamic>;
        final name = (m['name'] as String?)?.trim() ?? 'Unknown';
        var cc = ((m['country'] as String?) ?? '').toUpperCase();
        if (cc == 'GB') cc = 'UK';
        if (cc.length != 2) cc = 'XX';
        final src = (m['sources'] as Map?) ?? const {};
        final cats = (catOf[m['nanoid']] ?? const <String>{}).toList();
        // Only the first stream of a channel - the others are backups.
        final streams = ((src['streams'] as List?) ?? const []).whereType<String>();
        if (streams.isNotEmpty && seenUrls.add(streams.first)) {
          candidates.add(Channel(
            name: name,
            countryCode: cc,
            url: streams.first,
            geoBlocked: m['isGeoBlocked'] == true,
            source: 'Famelack',
            categories: cats,
          ));
        }
      }
      sourcesOk++;
    } catch (_) {
      // Ignore.
    }
    if (_cancelled) return _db([]);

    // ---- 4. FreetuxTV database (WebTV, status "Working") ----
    try {
      for (var page = 1; page <= 60 && !_cancelled; page++) {
        onProgress(ScanProgress(
            message: 'Downloading FreetuxTV list (page $page)...'));
        final html = await _getText(Sources.freetuxtv(page));
        final rows = parseFreetuxtv(html);
        for (final c in rows) {
          if (seenUrls.add(c.url)) candidates.add(c);
        }
        if (rows.isEmpty || !html.contains('WebStream_page=${page + 1}')) break;
      }
      sourcesOk++;
    } catch (_) {
      // Ignore.
    }

    // ---- 5. FAST channels (LG Channels, Samsung TV Plus, Xumo, ...) ----
    if (!_cancelled) {
      onProgress(const ScanProgress(
          message: 'Downloading FAST lists (LG, Samsung TV Plus, Xumo, ...)...'));
      var fastOk = 0;
      final lists = await Future.wait([
        for (final (file, cc, geo) in Sources.fastLists)
          _getText('${Sources.fastBase}/$file.m3u')
              .then((text) => parseFastM3u(text,
                  country: cc, geo: geo, source: 'FAST $file'))
              .catchError((_) => <Channel>[]),
      ]);
      for (final l in lists) {
        if (l.isNotEmpty) fastOk++;
        for (final c in l) {
          if (seenUrls.add(c.url)) candidates.add(c);
        }
      }
      if (fastOk > 0) sourcesOk++;
    }

    if (sourcesOk == 0) {
      throw Exception('Could not download any channel list. '
          'Please check your internet connection.');
    }
    if (_cancelled) return _db([]);

    // ---- 3. Clean up: only one channel per stream address ----
    onProgress(ScanProgress(
        message: 'Cleaning up: looking for double stream addresses...',
        total: candidates.length));
    final clean = dedupeChannels(candidates);
    final dups = clean.removed;
    candidates
      ..clear()
      ..addAll(clean.channels);

    // ---- 4. Read in the complete list (no test - use "Test" afterwards) ----
    // Counted up in steps, like the channel search of a TV.
    final recent = <Channel>[];
    var vpn = 0;
    const step = 250;
    for (var i = 0; i < candidates.length; i += step) {
      final end = (i + step).clamp(0, candidates.length);
      for (var j = i; j < end; j++) {
        if (candidates[j].needsVpn) vpn++;
      }
      recent
        ..clear()
        ..addAll(candidates.sublist((end - 8).clamp(0, end), end).reversed);
      onProgress(ScanProgress(
        phase: ScanPhase.checking,
        message: 'Reading in all channels...',
        total: candidates.length,
        checked: end,
        found: end,
        vpn: vpn,
        recent: List.unmodifiable(recent),
        duplicates: dups,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 15));
    }
    onProgress(ScanProgress(
      phase: ScanPhase.done,
      message: 'Complete list read in: ${candidates.length} channels, '
          '$dups duplicates removed. Use "Test" to keep only working channels.',
      total: candidates.length,
      checked: candidates.length,
      found: candidates.length,
      vpn: vpn,
      recent: List.unmodifiable(recent),
      duplicates: dups,
    ));
    return _db(candidates);
  }

  // ===================================================================
  // Test: check the channels of the current list
  // ===================================================================

  /// Tests [channels]. Streams that do not answer are left out.
  /// [keepUrls] are kept without testing (e.g. the channel you are watching).
  /// If the test is stopped, untested channels are kept.
  Future<ChannelDb> testExisting(
    List<Channel> channels,
    Map<String, String> names,
    void Function(ScanProgress) onProgress, {
    Set<String> keepUrls = const {},
  }) async {
    countryNames.addAll(names);
    final tested = <String>{};
    final found = await _testAll(channels, onProgress, 'Testing channels',
        keepUrls: keepUrls, testedUrls: tested);
    if (_cancelled) {
      // Keep everything that was not tested yet.
      final foundUrls = {for (final c in found) c.url};
      for (final c in channels) {
        if (!tested.contains(c.url) && !foundUrls.contains(c.url)) found.add(c);
      }
    }
    return _db(found);
  }

  // ===================================================================
  // Favorites check: which channels of My Channels do not answer?
  // ===================================================================

  /// Returns the channels of [list] that do not answer. Every channel that
  /// fails is tried a second time a few seconds later, so a short hiccup
  /// does not count. Channels that only answer with "blocked" (VPN) are not
  /// counted as broken. [onProgress] gets (checked, total).
  Future<List<Channel>> findDead(List<Channel> list,
      {void Function(int checked, int total)? onProgress}) async {
    final timing = _Timing.of(TestMode.intensive);
    final client = HttpClient()
      ..connectionTimeout = timing.connect
      ..idleTimeout = const Duration(seconds: 2);
    final dead = <Channel>[];
    var next = 0;
    var checked = 0;
    Future<void> worker() async {
      while (!_cancelled) {
        final i = next++;
        if (i >= list.length) return;
        final c = list[i];
        var r = await _check(client, c, timing);
        if (r == _Result.dead && !_cancelled) {
          await Future<void>.delayed(const Duration(seconds: 3));
          r = await _check(client, c, timing);
        }
        if (r == _Result.dead && !_cancelled) dead.add(c);
        checked++;
        onProgress?.call(checked, list.length);
      }
    }

    await Future.wait(List.generate(4, (_) => worker()));
    client.close(force: true);
    // Keep the order of the list.
    final order = {for (var i = 0; i < list.length; i++) list[i].url: i};
    dead.sort((a, b) => order[a.url]!.compareTo(order[b.url]!));
    return dead;
  }

  // ===================================================================

  ChannelDb _db(List<Channel> channels) => ChannelDb(
        channels: channels,
        countryNames: Map.of(countryNames),
        updated: DateTime.now(),
      );

  Future<List<Channel>> _testAll(
    List<Channel> candidates,
    void Function(ScanProgress) onProgress,
    String label, {
    Set<String> keepUrls = const {},
    Set<String>? testedUrls,
  }) async {
    final timing = _Timing.of(mode);
    final modeText = mode == TestMode.quick ? 'quick' : 'intensive';
    final found = <Channel>[];
    final recent = <Channel>[];
    var checked = 0;
    var vpnCount = 0;
    var next = 0;
    var lastEmit = DateTime.fromMillisecondsSinceEpoch(0);

    ScanProgress snapshot(ScanPhase phase, String msg) => ScanProgress(
          phase: phase,
          message: msg,
          total: candidates.length,
          checked: checked,
          found: found.length,
          vpn: vpnCount,
          recent: List.unmodifiable(recent),
        );

    void emit({bool force = false}) {
      final now = DateTime.now();
      if (!force && now.difference(lastEmit).inMilliseconds < 100) return;
      lastEmit = now;
      onProgress(snapshot(ScanPhase.checking, '$label ($modeText test)...'));
    }

    final client = HttpClient()
      ..connectionTimeout = timing.connect
      ..idleTimeout = const Duration(seconds: 2);

    Future<void> worker() async {
      while (!_cancelled) {
        final i = next++;
        if (i >= candidates.length) return;
        final c = candidates[i];
        final r = keepUrls.contains(c.url)
            ? (c.vpnLikely ? _Result.vpn : _Result.ok)
            : await _check(client, c, timing);
        checked++;
        testedUrls?.add(c.url);
        if (r != _Result.dead) {
          final ch = c.copyWith(vpnLikely: r == _Result.vpn);
          found.add(ch);
          if (ch.needsVpn) vpnCount++;
          recent.insert(0, ch);
          if (recent.length > 8) recent.removeLast();
        }
        emit();
      }
    }

    emit(force: true);
    await Future.wait(List.generate(timing.parallel, (_) => worker()));
    client.close(force: true);

    onProgress(snapshot(ScanPhase.done,
        _cancelled ? 'Stopped. Results so far are kept.' : 'Finished.'));
    return found;
  }

  /// Opens the stream like the player does: the address, and for HLS
  /// playlists also the first variant and the first video segment.
  /// Redirects are followed by hand so cookies are kept (like the
  /// compatibility mode of the player).
  Future<_Result> _check(HttpClient client, Channel c, _Timing t) async {
    try {
      final uri = Uri.parse(c.url);
      if (uri.scheme != 'http' && uri.scheme != 'https') {
        // rtmp/rtsp etc. cannot be tested with HTTP - let the player try.
        return _Result.ok;
      }
      final cookies = <String, String>{};
      var r = await _get(client, uri, c, t, cookies);
      if (r.code == 401 || r.code == 403 || r.code == 451) return _Result.vpn;
      if (r.code < 200 || r.code >= 400 || r.data.isEmpty) return _Result.dead;
      // HLS: follow master playlist -> media playlist -> segment.
      for (var depth = 0; depth < 3; depth++) {
        final text = utf8.decode(r.data, allowMalformed: true);
        if (!text.trimLeft().startsWith('#EXTM3U')) return _Result.ok;
        final next = _firstUri(text);
        if (next == null) return _Result.ok; // playlist still loading
        r = await _get(client, r.finalUri.resolve(next), c, t, cookies);
        if (r.code == 401 || r.code == 403 || r.code == 451) return _Result.vpn;
        if (r.code < 200 || r.code >= 400 || r.data.isEmpty) return _Result.dead;
      }
      return _Result.ok;
    } catch (_) {
      return _Result.dead;
    }
  }

  /// First variant / segment address of an HLS playlist.
  static String? _firstUri(String playlist) {
    for (final line in const LineSplitter().convert(playlist)) {
      final l = line.trim();
      if (l.isNotEmpty && !l.startsWith('#')) return l;
    }
    return null;
  }

  /// GET with redirects by hand; returns status, the first data chunk
  /// (up to ~64 KB for playlists) and the final address.
  Future<({int code, List<int> data, Uri finalUri})> _get(HttpClient client,
      Uri uri, Channel c, _Timing t, Map<String, String> cookies) async {
    var current = uri;
    for (var i = 0; i < 8; i++) {
      final req = await client.getUrl(current).timeout(t.connect);
      req.followRedirects = false;
      req.headers.set(HttpHeaders.userAgentHeader,
          (c.userAgent?.isNotEmpty ?? false) ? c.userAgent! : _defaultUserAgent);
      if (c.referrer?.isNotEmpty ?? false) {
        req.headers.set('Referer', c.referrer!);
      }
      if (cookies.isNotEmpty) {
        req.headers.set(HttpHeaders.cookieHeader,
            cookies.entries.map((e) => '${e.key}=${e.value}').join('; '));
      }
      final res = await req.close().timeout(t.response);
      try {
        for (final k in res.cookies) {
          cookies[k.name] = k.value;
        }
      } catch (_) {}
      final loc = res.headers.value(HttpHeaders.locationHeader);
      if (res.isRedirect && loc != null) {
        unawaited(res.drain<void>().catchError((_) {}));
        current = current.resolve(loc);
        continue;
      }
      if (res.statusCode >= 400) {
        unawaited(res.drain<void>().catchError((_) {}));
        return (code: res.statusCode, data: const <int>[], finalUri: current);
      }
      // Read a little (enough for a playlist), then stop.
      final data = <int>[];
      final done = Completer<void>();
      late StreamSubscription<List<int>> sub;
      sub = res.listen((chunk) {
        data.addAll(chunk);
        if (data.length > 65536) {
          sub.cancel();
          if (!done.isCompleted) done.complete();
        }
      }, onDone: () {
        if (!done.isCompleted) done.complete();
      }, onError: (_) {
        if (!done.isCompleted) done.complete();
      }, cancelOnError: true);
      try {
        await done.future.timeout(t.data);
      } catch (_) {
        await sub.cancel();
      }
      return (code: res.statusCode, data: data, finalUri: current);
    }
    return (code: 310, data: const <int>[], finalUri: current);
  }

  static Future<dynamic> _getJson(String url) async {
    final text = await _getText(url);
    return Isolate.run(() => jsonDecode(text));
  }

  static Future<String> _getText(String url) async {
    final res =
        await http.get(Uri.parse(url)).timeout(const Duration(seconds: 90));
    if (res.statusCode != 200) {
      throw HttpException('HTTP ${res.statusCode}', uri: Uri.parse(url));
    }
    return utf8.decode(res.bodyBytes, allowMalformed: true);
  }

  /// Parses the Free-TV M3U playlist.
  /// Name markers (Free-TV legend): Ⓖ = GeoIP-blocked, Ⓢ = not HD,
  /// Ⓨ = YouTube. YouTube/Twitch/Dailymotion entries are skipped
  /// (they need extra tools to play).
  static List<Channel> _parseFreeTv(String text) {
    final out = <Channel>[];
    String? info;
    for (final raw in const LineSplitter().convert(text)) {
      final line = raw.trim();
      if (line.startsWith('#EXTINF')) {
        info = line;
        continue;
      }
      if (line.isEmpty || line.startsWith('#') || info == null) continue;
      final url = line;
      final inf = info;
      info = null;

      final lower = url.toLowerCase();
      // YouTube / Twitch / Dailymotion cannot be played - skipped.
      if (isYouTubeUrl(url) ||
          lower.contains('twitch.tv') ||
          lower.contains('dailymotion.com')) {
        continue;
      }

      final q = inf.lastIndexOf('",');
      var name =
          q >= 0 ? inf.substring(q + 2) : inf.substring(inf.lastIndexOf(',') + 1);
      final geo = name.contains('Ⓖ');
      final sd = name.contains('Ⓢ');
      name = name.replaceAll(RegExp('[ⓎⓉⒹⓈⒼ]'), '').trim();
      if (name.isEmpty) name = _attr(inf, 'tvg-name') ?? 'Unknown';

      final country = (_attr(inf, 'tvg-country') ?? '').toUpperCase();
      out.add(Channel(
        name: name,
        countryCode: country.length == 2 ? country : 'XX',
        url: url,
        quality: sd ? 'SD' : null,
        geoBlocked: geo,
        source: 'Free-TV',
        channelId: _attr(inf, 'tvg-id'),
      ));
    }
    return out;
  }

  /// Rows of a FreetuxTV result page: name, stream address (after "=>")
  /// and the country code (alt text of the country flag).
  static List<Channel> parseFreetuxtv(String html) {
    final out = <Channel>[];
    final tdRe = RegExp(r'<td[^>]*>(.*?)</td>', dotAll: true);
    for (final row in html.split(RegExp(r'<tr[\s>]')).skip(1)) {
      final tds = tdRe.allMatches(row).map((m) => m.group(1)!).toList();
      if (tds.length < 3) continue;
      final first = tds[0];
      final url = RegExp(r'href="((?:https?|rtmp|rtsp|mms)://[^"]+)"')
          .allMatches(first)
          .map((m) => _unescapeHtml(m.group(1)!))
          .where((u) => !u.contains('freetuxtv.net'))
          .firstOrNull;
      if (url == null) continue;
      final nameHtml = first.split(RegExp(r'<br\s*/?>|=&gt;|=>')).first;
      final name =
          _unescapeHtml(nameHtml.replaceAll(RegExp(r'<[^>]*>'), '')).trim();
      var cc = (RegExp(r'alt="([^"]*)"').firstMatch(tds[2])?.group(1) ?? '')
          .trim()
          .toUpperCase();
      if (cc == 'GB') cc = 'UK';
      out.add(Channel(
        name: name.isEmpty ? url : name,
        countryCode: cc.length == 2 ? cc : 'XX',
        url: url,
        source: 'FreetuxTV',
      ));
    }
    return out;
  }

  static String _unescapeHtml(String s) => s
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#039;', "'");

  /// FAST playlist (apsattv.com style). [country] = country of the whole
  /// list, otherwise taken from "(XX)" at the end of the name.
  static List<Channel> parseFastM3u(String text,
      {String? country, bool geo = false, String source = 'FAST'}) {
    final out = <Channel>[];
    String? info;
    String? ua;
    String? ref;
    for (final raw in const LineSplitter().convert(text)) {
      final line = raw.trim();
      if (line.startsWith('#EXTINF')) {
        info = line;
        ua = null;
        ref = null;
        continue;
      }
      if (line.startsWith('#EXTVLCOPT:http-user-agent=')) {
        ua = line.substring(27).trim();
        continue;
      }
      if (line.startsWith('#EXTVLCOPT:http-referrer=')) {
        ref = line.substring(25).trim();
        continue;
      }
      if (line.isEmpty || line.startsWith('#') || info == null) continue;
      final inf = info;
      info = null;
      final url = line;
      if (!url.startsWith('http')) continue;
      if (url.toLowerCase().contains('.mpd')) continue; // DASH (DRM)
      final q = inf.lastIndexOf('",');
      var name =
          q >= 0 ? inf.substring(q + 2) : inf.substring(inf.lastIndexOf(',') + 1);
      name = name.trim();
      final low = name.toLowerCase();
      if (low.contains('no longer available') || low.contains('is closed')) {
        continue;
      }
      // "106 JOURNY Español" -> "JOURNY Español" (channel numbers).
      name = name.replaceFirst(RegExp(r'^\d{3,5}\s+'), '');
      var isGeo = geo;
      if (RegExp(r'\(geo\)', caseSensitive: false).hasMatch(name)) {
        isGeo = true;
        name = name.replaceAll(RegExp(r'\s*\(geo\)', caseSensitive: false), '');
      }
      var cc = country;
      final m = RegExp(r'\s*\(([A-Z]{2})\)\s*$').firstMatch(name);
      if (m != null) {
        cc ??= m.group(1);
        name = name.substring(0, m.start);
      }
      if (cc == 'GB') cc = 'UK';
      if (cc == null || cc == 'EU') cc = 'XX';
      name = name.trim();
      if (name.isEmpty) name = _attr(inf, 'tvg-name') ?? 'Unknown';
      final group = _attr(inf, 'group-title') ?? '';
      out.add(Channel(
        name: name,
        countryCode: cc,
        url: url,
        userAgent: _attr(inf, 'http-user-agent') ?? ua,
        referrer: _attr(inf, 'http-referrer') ?? ref,
        geoBlocked: isGeo,
        source: source,
        categories: guessCategories('$group $name'),
        logo: _attr(inf, 'tvg-logo'),
      ));
    }
    return out;
  }

  /// Categories from words in group title / name (lists without categories).
  static List<String> guessCategories(String text) {
    final t = text.toLowerCase();
    bool any(List<String> w) => w.any(t.contains);
    return [
      if (any(['movie', 'film', 'cinema', 'kino', 'cine', 'action', 'western',
          'thriller', 'horror'])) 'movies',
      if (any(['series', 'serien', 'drama', 'sitcom', 'tv shows', 'comedy'])) 'series',
      if (any(['docu', 'doku', 'history', 'nature', 'science', 'wildlife',
          'travel', 'discovery'])) 'documentary',
      if (any(['news', 'nachrichten', 'noticias', 'info'])) 'news',
      if (any(['music', 'musik', 'música', 'hits', 'mtv', 'radio', 'jazz',
          'concert'])) 'music',
    ];
  }

  static String? _attr(String info, String key) {
    final m = RegExp('$key="([^"]*)"').firstMatch(info);
    final v = m?.group(1)?.trim();
    return (v == null || v.isEmpty) ? null : v;
  }
}
