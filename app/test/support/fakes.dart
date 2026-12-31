import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:audio_service/audio_service.dart' show MediaItem;
import 'package:omnimusic/audio/audio_engine.dart';
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/platform_services.dart';
import 'package:omnimusic/core/secret_store.dart';
import 'package:omnimusic/core/vpn_secret_store.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;

rust.VpnStatus stoppedVpnStatus({
  rust.VpnMode mode = rust.VpnMode.auto,
  int port = 10808,
}) {
  return rust.VpnStatus(
    state: rust.VpnState.stopped,
    mode: mode,
    proxyHost: '127.0.0.1',
    proxyPort: port,
    nodeCount: BigInt.zero,
  );
}

rust.CanonicalTrack localTrack({
  String id = 'track-1',
  String title = 'Around The World',
  String? localPath = r'C:\Music\Homework\01 - Around The World.flac',
  rust.CueSlice? cue,
  int durationMs = 429000,
}) {
  return rust.CanonicalTrack(
    id: id,
    title: title,
    artists: const ['Daft Punk'],
    album: 'Homework',
    trackNumber: 1,
    durationMs: BigInt.from(durationMs),
    isExplicit: false,
    hasCleanVersion: false,
    localPath: localPath,
    cacheStatus: rust.CacheStatus.downloaded,
    bitrateKbps: 900,
    container: 'flac',
    codec: rust.AudioCodec.flac,
    addedAtMs: 1700000000000,
    sourceHints: const {'local': '01 - Around The World.flac'},
    cue: cue,
  );
}

rust.CanonicalTrack ytTrack({
  String id = 'yt-1',
  String title = 'Around The World',
  String videoId = 'K0HSD_i2DvA',
}) {
  return rust.CanonicalTrack(
    id: id,
    title: title,
    artists: const ['Daft Punk'],
    album: 'Homework',
    durationMs: BigInt.from(429000),
    isExplicit: false,
    hasCleanVersion: false,
    cacheStatus: rust.CacheStatus.metadata,
    addedAtMs: 1700000000000,
    sourceHints: {'youtube': videoId},
  );
}

rust.AudioStreamResult fakeStream({
  String url = 'https://rr1---sn-test.googlevideo.com/videoplayback?expire=2000000000&itag=251',
}) {
  return rust.AudioStreamResult(
    urlOrPath: url,
    codec: rust.AudioCodec.opus,
    container: 'webm',
    bitrateKbps: 160,
    sampleRateHz: 48000,
    sourceId: 'youtube',
    isLossless: false,
    sponsorblockSkipRanges: const [],
    headers: const {'User-Agent': 'OmniMusic/test'},
  );
}

class FakeCoreBridge extends CoreBridge {
  rust.VpnStatus status = stoppedVpnStatus();
  List<rust.VpnNodeSummary> nodes = [];
  List<rust.CanonicalTrack> searchResults = [];
  rust.AudioStreamResult streamResult = fakeStream();
  rust.LocalScanReport scanReport = rust.LocalScanReport(
    root: '',
    audioFiles: BigInt.zero,
    cueSheets: BigInt.zero,
    tracks: [],
    issues: [],
  );
  Object? startError;
  Object? resolveError;
  Object? searchError;
  String subscriptionPayload = '';
  final Map<String, String> logs = {};
  String? initializedBinaryPath;

  int startCalls = 0;
  int stopCalls = 0;
  int searchCalls = 0;
  int resolveCalls = 0;
  int fetchSubscriptionCalls = 0;
  int selectFastestCalls = 0;
  int scanCalls = 0;
  String? lastSearchQuery;
  rust.VpnMode? lastSearchMode;
  int? lastSearchSocksPort;
  String? lastResolveVideoId;
  rust.VpnMode? lastResolveMode;
  int? lastResolveSocksPort;
  String? lastScanRoot;
  String? lastStartPayload;
  rust.VpnMode? lastStartMode;

  @override
  Future<String> initCrashGuard(String logDir) async => logDir;

  @override
  Future<List<String>> listCrashLogs(String logDir) async =>
      logs.keys.toList()..sort();

  @override
  Future<String> readCrashLog(String logDir, String fileName) async {
    final content = logs[fileName];
    if (content == null) throw StateError('log not found');
    return content;
  }

  @override
  String coreVersion() => '0.1.0-test';

  @override
  rust.RouteDecision classifyRoute(String hostOrUrl, rust.VpnMode mode) {
    final host = hostOrUrl
        .replaceFirst(RegExp(r'^https?://'), '')
        .split('/')
        .first;
    if (host.endsWith('.ru') || host == 'vk.com') {
      return rust.RouteDecision(
        host: host,
        routeClass: rust.RouteClass.rfDirect,
        viaProxy: mode == rust.VpnMode.vpnOnly,
        reason: 'rf direct',
      );
    }
    return rust.RouteDecision(
      host: host,
      routeClass: rust.RouteClass.euProxy,
      viaProxy: mode != rust.VpnMode.directOnly,
      reason: 'eu proxy',
    );
  }

  @override
  Future<rust.LocalScanReport> scanLocalLibrary(String root) async {
    scanCalls++;
    lastScanRoot = root;
    return scanReport;
  }

  @override
  Future<List<rust.CanonicalTrack>> ytmSearch({
    required String query,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    searchCalls++;
    lastSearchQuery = query;
    lastSearchMode = mode;
    lastSearchSocksPort = socksPort;
    if (searchError != null) throw searchError!;
    return searchResults;
  }

  @override
  Future<rust.AudioStreamResult> ytmResolve({
    required String videoId,
    required rust.VpnMode mode,
    int? socksPort,
    int? maxBitrateKbps,
  }) async {
    resolveCalls++;
    lastResolveVideoId = videoId;
    lastResolveMode = mode;
    lastResolveSocksPort = socksPort;
    if (resolveError != null) throw resolveError!;
    return streamResult;
  }

  @override
  String? vpnResolveBinary() => r'C:\OmniMusic\sing-box.exe';

  @override
  Future<rust.VpnStatus> vpnInitialize({String? binaryPath}) async {
    initializedBinaryPath = binaryPath;
    status = rust.VpnStatus(
      state: status.state,
      mode: status.mode,
      proxyHost: status.proxyHost,
      proxyPort: status.proxyPort,
      activeNode: status.activeNode,
      latencyMs: status.latencyMs,
      nodeCount: BigInt.from(nodes.length),
      lastError: status.lastError,
    );
    return status;
  }

  @override
  Future<rust.VpnStatus> vpnStart({
    required rust.VpnMode mode,
    required int port,
    String? nodePayload,
  }) async {
    startCalls++;
    lastStartMode = mode;
    lastStartPayload = nodePayload;
    if (startError != null) throw startError!;
    status = rust.VpnStatus(
      state: rust.VpnState.running,
      mode: mode,
      proxyHost: '127.0.0.1',
      proxyPort: port,
      activeNode: nodes.isEmpty ? null : nodes.first.label,
      latencyMs: nodes.isEmpty ? null : (nodes.first.latencyMs ?? 42),
      nodeCount: BigInt.from(nodes.length),
    );
    return status;
  }

  @override
  Future<rust.VpnStatus> vpnStop() async {
    stopCalls++;
    status = stoppedVpnStatus(mode: status.mode, port: status.proxyPort);
    return status;
  }

  @override
  rust.VpnStatus vpnStatus() => status;

  @override
  Future<List<rust.VpnNodeSummary>> vpnSetNodes(String payload) async {
    if (payload.trim() == 'bad' || payload.trim().isEmpty) {
      throw Exception('no supported VPN nodes found');
    }
    nodes = [
      const rust.VpnNodeSummary(
        id: 'node-1',
        label: 'Test Node',
        protocol: 'vless',
        host: 'vpn.example.org',
        port: 443,
      ),
    ];
    status = stoppify(status, nodes.length);
    return nodes;
  }

  rust.VpnStatus stoppify(rust.VpnStatus s, int nodeCount) {
    return rust.VpnStatus(
      state: s.state,
      mode: s.mode,
      proxyHost: s.proxyHost,
      proxyPort: s.proxyPort,
      activeNode: s.activeNode,
      latencyMs: s.latencyMs,
      nodeCount: BigInt.from(nodeCount),
      lastError: s.lastError,
    );
  }

  @override
  List<rust.VpnNodeSummary> vpnNodes() => nodes;

  @override
  Future<List<rust.VpnNodeSummary>> vpnRefreshNodes(
    String subscriptionUrl,
  ) async {
    return vpnSetNodes(subscriptionPayload);
  }

  @override
  Future<String> vpnFetchSubscription(String subscriptionUrl) async {
    fetchSubscriptionCalls++;
    if (subscriptionPayload.isEmpty) throw Exception('empty subscription');
    return subscriptionPayload;
  }

  @override
  Future<rust.VpnNodeSummary?> vpnSelectFastestNode() async {
    selectFastestCalls++;
    if (nodes.isEmpty) return null;
    nodes = [
      for (final n in nodes)
        rust.VpnNodeSummary(
          id: n.id,
          label: n.label,
          protocol: n.protocol,
          host: n.host,
          port: n.port,
          latencyMs: 37,
        ),
    ];
    status = rust.VpnStatus(
      state: status.state,
      mode: status.mode,
      proxyHost: status.proxyHost,
      proxyPort: status.proxyPort,
      activeNode: status.activeNode,
      latencyMs: 37,
      nodeCount: BigInt.from(nodes.length),
    );
    return nodes.first;
  }

  @override
  void vpnValidateConfig(String jsonConfig) {
    if (jsonConfig.contains('"tun"')) throw Exception('TUN is forbidden');
  }

  // ---- Sprint 2-7 test doubles -----------------------------------------------------------
  rust.DspConfig dspConfig = _fakeDspConfig();
  List<rust.AutoEqModel> autoEqModels = const [
    rust.AutoEqModel(
      modelId: 'sennheiser hd 600',
      name: 'Sennheiser HD 600',
      path: 'oratory1990/over-ear/Sennheiser HD 600',
      source: 'oratory1990',
      rig: 'GRAS 45CA',
    ),
  ];
  final List<int> dspFilterCalls = [];

  static rust.DspConfig _fakeDspConfig() => rust.DspConfig(
    replayGainEnabled: true,
    targetLufs: -14,
    preampDb: 0,
    eqBandsDb: Float32List(10),
    autoEqBands: const [],
    drcEnabled: false,
    drcThresholdDb: -6,
    drcRatio: 4,
    skipSilenceEnabled: false,
    silenceThresholdDb: -50,
    vocalRemoverEnabled: false,
    monoDownmix: false,
    balance: 0,
    microFadeMs: 180,
    crossfadeMs: 0,
    gapless: true,
    speed: 1,
    pitchSemitones: 0,
    bitPerfect: false,
    usbDacDirect: false,
  );

  @override
  rust.DspConfig dspDefaultConfig() => dspConfig;

  @override
  String dspBuildFilter({required rust.DspConfig config}) {
    dspFilterCalls.add(config.eqBandsDb.length);
    final parts = <String>[];
    if (config.replayGainEnabled) {
      parts.add('loudnorm=I=${config.targetLufs}:TP=-1');
    }
    if (config.eqBandsDb.any((v) => v.abs() > 0.01)) {
      parts.add('equalizer=f=1000:t=q:w=1:g=${config.eqBandsDb[5]}');
    }
    return parts.join(',');
  }

  @override
  List<String> dspBuildProperties({required rust.DspConfig config}) => [
    'gapless-audio=${config.gapless ? 'yes' : 'no'}',
  ];

  @override
  List<rust.AutoEqModel> autoeqSearch({
    required String query,
    required int limit,
  }) {
    final q = query.toLowerCase().trim();
    if (q.isEmpty) return autoEqModels;
    return autoEqModels
        .where(
          (m) =>
              m.name.toLowerCase().contains(q) ||
              m.modelId.toLowerCase().contains(q),
        )
        .take(limit)
        .toList();
  }

  @override
  Future<rust.AutoEqProfile> autoeqFetchProfile({
    required String modelId,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    return rust.AutoEqProfile(
      modelId: modelId,
      preampDb: -6.2,
      bands: const [
        rust.AutoEqBand(freqHz: 105, gainDb: 4.2, q: 0.71, kind: 'LSQ'),
        rust.AutoEqBand(freqHz: 3200, gainDb: -2.1, q: 1.4, kind: 'PK'),
      ],
      raw: 'Preamp: -6.2 dB',
    );
  }

  String? lastCatalogQuery;
  bool? lastCatalogIncludeYtm;
  List<rust.ArtistRelease> artistReleases = [
    const rust.ArtistRelease(
      artist: 'Daft Punk',
      title: 'Random Access Memories (Drumless Edition)',
      album: 'Random Access Memories',
      releaseDate: '2023-11-17',
      coverUrl: 'https://example.org/cover.jpg',
      sourceId: 'deezer',
      remoteId: '123456',
    ),
  ];

  @override
  Future<List<rust.ArtistRelease>> catalogArtistReleases({
    required String artist,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => artistReleases.where((r) => r.artist == artist).toList();

  @override
  Future<rust.CatalogSearchResponse> catalogSearch({
    required String query,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
    required bool includeYtm,
  }) async {
    lastCatalogQuery = query;
    lastCatalogIncludeYtm = includeYtm;
    return rust.CatalogSearchResponse(
      tracks: searchResults,
      providersOk: const ['deezer', 'itunes'],
      providerErrors: const ['soundcloud: timeout'],
    );
  }

  rust.CanonicalTrack? lastResolvedTrack;
  bool? lastPreferLossless;

  @override
  Future<rust.AudioStreamResult> resolveTrack({
    required rust.CanonicalTrack track,
    required rust.VpnMode mode,
    int? socksPort,
    required bool preferLossless,
    int? maxBitrateKbps,
    required bool allowVideoFallback,
  }) async {
    lastResolvedTrack = track;
    lastPreferLossless = preferLossless;
    return streamResult;
  }

  String? lastDownloadOutput;
  rust.DownloadRequest? lastDownloadRequest;

  @override
  Future<rust.DownloadOutcome> downloadTrack({
    required rust.DownloadRequest request,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    lastDownloadRequest = request;
    lastDownloadOutput = request.outputDirectory;
    return rust.DownloadOutcome(
      outputPath:
          '${request.outputDirectory}${Platform.pathSeparator}${request.track.title}.flac',
      bytes: BigInt.from(1048576),
      codec: rust.AudioCodec.flac,
      bitrateKbps: 900,
      sourceId: request.track.sourceHints.keys.isEmpty
          ? 'deezer'
          : request.track.sourceHints.keys.first,
      durationMs: request.track.durationMs,
      indexed: true,
    );
  }

  String lastStorageRoot = '';
  BigInt lastQuota = BigInt.zero;

  @override
  rust.StorageReport storageScan({
    required String root,
    required BigInt quotaBytes,
  }) {
    lastStorageRoot = root;
    lastQuota = quotaBytes;
    return rust.StorageReport(
      root: root,
      cacheBytes: BigInt.from(1024),
      downloadsBytes: BigInt.from(2048),
      recordingsBytes: BigInt.from(4096),
      coversBytes: BigInt.from(512),
      dbBytes: BigInt.from(256),
      quotaBytes: quotaBytes,
      entries: const [],
    );
  }

  @override
  List<String> storagePruneLru({
    required String root,
    required BigInt quotaBytes,
  }) => [r'C:\cache\old.bin'];

  @override
  String storageCompressFlac({
    required String sourcePath,
    required String outputDir,
  }) {
    if (sourcePath.contains('missing')) throw Exception('ffmpeg not found');
    return '$outputDir${Platform.pathSeparator}out.opus';
  }

  @override
  rust.LibraryAuditReport libraryAudit({
    required List<rust.CanonicalTrack> tracks,
  }) => rust.LibraryAuditReport(
    totalTracks: tracks.length,
    duplicates: const [
      rust.DuplicateGroup(
        key: 'isrc:ABC',
        trackIds: ['a', 'b'],
        reason: 'isrc',
      ),
    ],
    issues: const [
      rust.AuditIssueItem(trackId: 'c', path: 'c.flac', issue: 'missing_file'),
    ],
  );

  @override
  Float32List ringtoneWaveform({required String path, required int points}) =>
      Float32List.fromList(List.generate(points, (i) => i / points));

  @override
  BigInt ringtoneCutWav({
    required String sourcePath,
    required String outputPath,
    required BigInt startMs,
    required BigInt endMs,
    required BigInt fadeInMs,
    required BigInt fadeOutMs,
  }) => BigInt.from(88200);

  List<rust.CanonicalTrack> lyricsResults = const [];
  rust.LyricsBundle lyricsBundle = rust.LyricsBundle(
    lyrics: rust.LyricsPayload(
      provider: 'lrclib',
      plain: 'Around the world',
      synced: [
        rust.LyricsLine(timestampMs: BigInt.zero, text: 'Around the world'),
      ],
      language: 'en',
    ),
    attempts: const ['lrclib'],
  );
  int lyricsFetchCalls = 0;
  int lyricsSearchCalls = 0;

  @override
  Future<rust.LyricsBundle> lyricsFetch({
    required rust.CanonicalTrack track,
    String? translateTo,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    lyricsFetchCalls++;
    return lyricsBundle;
  }

  @override
  Future<List<rust.CanonicalTrack>> lyricsSearch({
    required String query,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    lyricsSearchCalls++;
    return lyricsResults;
  }

  @override
  List<rust.LyricsLine> lyricsParseLrc({required String text}) {
    final out = <rust.LyricsLine>[];
    final pattern = RegExp(r'\[(\d+):(\d+)(?:\.(\d+))?\]\s*(.*)');
    for (final line in text.split('\n')) {
      final match = pattern.firstMatch(line);
      if (match == null) continue;
      final minutes = int.tryParse(match.group(1)!) ?? 0;
      final seconds = int.tryParse(match.group(2)!) ?? 0;
      final fracRaw = match.group(3) ?? '';
      final frac = fracRaw.isEmpty
          ? 0
          : int.parse(fracRaw.padRight(3, '0').substring(0, 3));
      out.add(
        rust.LyricsLine(
          timestampMs: BigInt.from(minutes * 60000 + seconds * 1000 + frac),
          text: match.group(4) ?? '',
        ),
      );
    }
    return out;
  }

  List<rust.CanonicalTrack> waveTracks = [];
  List<rust.PlaybackHistoryEvent> waveHistory = [];
  rust.WrappedStats? wrappedResult;

  @override
  rust.WavePlan waveGenerate({
    required rust.WaveConfig config,
    required List<rust.CanonicalTrack> candidates,
    required rust.TasteProfile profile,
    required List<rust.PlaybackHistoryEvent> history,
    required List<String> bannedKeys,
    int? nowMs,
  }) {
    final allowed = candidates
        .where((t) => !bannedKeys.contains('artist:${t.artists.first}'))
        .take(20)
        .toList();
    return rust.WavePlan(
      tracks: allowed,
      scores: Float64List.fromList([
        for (var i = 0; i < allowed.length; i++) 1.0 - i * 0.01,
      ]),
      reason: 'taste+discovery',
    );
  }

  @override
  rust.TasteProfile waveApplyEvent({
    required rust.TasteProfile profile,
    required rust.PlaybackHistoryEvent event,
    required BigInt durationMs,
    String? artist,
  }) {
    final weights = Map<String, double>.from(profile.weights);
    final trackKey = 'track:${event.trackId}';
    weights[trackKey] =
        (weights[trackKey] ?? 0) +
        (event.completed ? 1.0 : (event.skippedEarly ? -0.5 : 0.25));
    if (artist != null && artist.isNotEmpty) {
      final artistKey = 'artist:${artist.toLowerCase()}';
      weights[artistKey] =
          (weights[artistKey] ?? 0) + (event.completed ? 0.6 : 0.1);
    }
    return rust.TasteProfile(weights: weights, updatedAtMs: event.startedAtMs);
  }

  @override
  rust.TasteProfile waveAddWeight({
    required rust.TasteProfile profile,
    required String key,
    required double delta,
    int? nowMs,
  }) {
    final weights = Map<String, double>.from(profile.weights);
    weights[key] = (weights[key] ?? 0) + delta;
    return rust.TasteProfile(
      weights: weights,
      updatedAtMs: nowMs ?? DateTime.now().millisecondsSinceEpoch,
    );
  }

  @override
  rust.WrappedStats wrappedStats({
    required List<rust.PlaybackHistoryEvent> events,
    required List<rust.CanonicalTrack> tracks,
    required int periodStartMs,
    required int periodEndMs,
  }) {
    final totalMs = events.fold<int>(0, (sum, e) => sum + e.msPlayed.toInt());
    return wrappedResult ??
        rust.WrappedStats(
          periodStartMs: periodStartMs,
          periodEndMs: periodEndMs,
          totalMs: BigInt.from(totalMs),
          playCount: events.length,
          topTracks: [
            rust.WrappedItem(
              key: 'track-1',
              label: 'Around The World',
              playCount: 3,
              totalMs: BigInt.from(180000),
            ),
          ],
          topArtists: [
            rust.WrappedItem(
              key: 'daft punk',
              label: 'Daft Punk',
              playCount: 4,
              totalMs: BigInt.from(240000),
            ),
          ],
          topAlbums: const [],
          hourlyHeatmap: Uint32List(24),
          dailyCounts: Uint32List(7),
        );
  }

  @override
  List<rust.CanonicalTrack> smartPlaylistFilter({
    required List<rust.CanonicalTrack> tracks,
    required String rulesJson,
    required List<rust.TrackFeatures> features,
    required List<String> featureIds,
    required List<rust.PlaybackHistoryEvent> history,
    int? nowMs,
  }) {
    if (rulesJson.contains('"only_lossless":true')) {
      return tracks.where((t) => t.codec == rust.AudioCodec.flac).toList();
    }
    return tracks.take(10).toList();
  }

  @override
  String? camelotFromKey({required String key}) => '8B';

  @override
  rust.TrackFeatures trackFeatures({
    double? bpm,
    String? key,
    double? energy,
  }) => rust.TrackFeatures(
    bpm: bpm,
    camelot: key == null ? null : '8B',
    energy: energy,
  );

  @override
  List<rust.CanonicalTrack> harmonicAutomix({
    required List<rust.CanonicalTrack> tracks,
    required List<rust.TrackFeatures> features,
    required List<String> featureIds,
  }) => tracks.reversed.toList();

  rust.ImportParseResult importParsed = const rust.ImportParseResult(
    source: 'text',
    playlistName: 'My playlist',
    entries: [
      rust.ImportEntry(artist: 'Daft Punk', title: 'Around The World'),
      rust.ImportEntry(artist: 'Daft Punk', title: 'One More Time'),
    ],
  );
  rust.ImportReport? importReport;

  @override
  rust.ImportParseResult importParse({
    required String input,
    String? sourceHint,
  }) => rust.ImportParseResult(
    source:
        sourceHint ?? (input.trimLeft().startsWith('http') ? 'url' : 'text'),
    playlistName: 'Imported',
    entries: input
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .map((l) {
          final sep = l.indexOf(' - ');
          return rust.ImportEntry(
            artist: sep > 0 ? l.substring(0, sep).trim() : '',
            title: sep > 0 ? l.substring(sep + 3).trim() : l,
          );
        })
        .toList(),
  );

  @override
  rust.DeepLinkInfo? deepLinkParse({required String url}) {
    if (url.contains('music.yandex.ru')) {
      return rust.DeepLinkInfo(
        service: 'yandex',
        kind: 'album',
        id: url.split('/').last,
      );
    }
    if (url.contains('spotify.com')) {
      return const rust.DeepLinkInfo(
        service: 'spotify',
        kind: 'track',
        id: 'abc',
      );
    }
    return null;
  }

  @override
  Future<rust.ImportParseResult> importResolveDeepLink({
    required String url,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => importParsed;

  @override
  Future<rust.ImportReport> importMatchEntries({
    required rust.ImportParseResult parsed,
    required rust.VpnMode mode,
    int? socksPort,
    required int limit,
  }) async {
    return rust.ImportReport(
      source: parsed.source,
      playlistName: parsed.playlistName,
      total: parsed.entries.length,
      matched: parsed.entries.length - 1,
      items: [
        for (final entry in parsed.entries)
          rust.ImportMatch(
            entry: entry,
            matched: entry.title == 'One More Time' ? null : localTrack(),
            score: entry.title == 'One More Time' ? 0 : 95,
            attemptedSources: const ['deezer', 'itunes'],
          ),
      ],
      sourceErrors: const [],
    );
  }

  List<rust.RadioStation> radioStations = const [
    rust.RadioStation(
      id: 'rb-1',
      name: 'Radio Paradise',
      streamUrl: 'https://stream.radioparadise.com/aac-320',
      countryCode: 'US',
      tags: ['eclectic'],
      codec: 'AAC',
      bitrateKbps: 320,
      regionRoute: rust.RegionRoute.proxyEu,
      isCustom: false,
    ),
  ];
  String? lastRadioQuery;
  final Map<String, rust.RadioRecordingStatus> recordingStatuses = {};
  final List<String> recordingStopped = [];

  @override
  Future<List<rust.RadioStation>> radioSearch({
    required String query,
    String? tag,
    String? country,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    lastRadioQuery = query;
    return radioStations;
  }

  @override
  Future<String> radioResolvePlaylist({
    required String url,
    required rust.RegionRoute regionRoute,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => 'https://resolved.example.org/stream';

  @override
  rust.IcyMetadataEvent radioParseIcy({
    required String raw,
    String? stationName,
  }) {
    final title = raw.replaceFirst('StreamTitle=', '').trim();
    final sep = title.indexOf(' - ');
    return rust.IcyMetadataEvent(
      rawTitle: title,
      parsedArtist: sep > 0 ? title.substring(0, sep) : null,
      parsedTrack: sep > 0 ? title.substring(sep + 3) : title,
      timestampMs: 1700000000000,
    );
  }

  @override
  List<rust.RadioStation> radioParseFallbackCatalog({required String json}) =>
      radioStations;

  @override
  String radioParsePlaylist({required String content, String? baseUrl}) =>
      'https://parsed.example.org/stream';

  @override
  Future<void> radioRecordingStart({
    required rust.StreamRecordingConfig config,
    required String streamUrl,
    String? stationName,
    required rust.RegionRoute regionRoute,
    required rust.VpnMode mode,
    int? socksPort,
    required bool splitByTrack,
  }) async {
    recordingStatuses[config.stationId] = rust.RadioRecordingStatus(
      stationId: config.stationId,
      path:
          '${config.outputDirectory}${Platform.pathSeparator}${config.stationId}.ts',
      bytes: BigInt.from(4096),
      active: true,
    );
  }

  @override
  String radioRecordingStop({required String stationId}) {
    recordingStopped.add(stationId);
    final current = recordingStatuses[stationId];
    final path = current?.path ?? '';
    recordingStatuses[stationId] = rust.RadioRecordingStatus(
      stationId: stationId,
      path: path,
      bytes: current?.bytes ?? BigInt.zero,
      active: false,
    );
    return path;
  }

  @override
  rust.RadioRecordingStatus? radioRecordingStatus({
    required String stationId,
  }) => recordingStatuses[stationId];

  @override
  rust.ChordSheet chordsParse({
    required String input,
    required String source,
  }) => rust.ChordSheet(
    title: 'Parsed',
    artist: 'Unknown',
    content: input,
    format: 'text',
    source: source,
    diagrams: const [],
  );

  @override
  rust.ChordSheet chordsTranspose({
    required rust.ChordSheet sheet,
    required int semitones,
  }) => rust.ChordSheet(
    title: sheet.title,
    artist: sheet.artist,
    originalKey: semitones > 0 ? 'C#m' : 'Am',
    content: '${sheet.content} [transposed $semitones]',
    format: sheet.format,
    source: sheet.source,
    diagrams: sheet.diagrams,
  );

  @override
  Future<rust.ChordSheet> chordsFetchAmdm({
    required String query,
    String? baseUrl,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => rust.ChordSheet(
    title: query,
    artist: 'Daft Punk',
    originalKey: 'Am',
    content: 'Am F C G',
    format: 'text',
    source: 'amdm',
    diagrams: const [],
  );

  @override
  Future<rust.HealthReport> healthCheckAll({
    required rust.VpnMode mode,
    int? socksPort,
    required int timeoutMs,
  }) async => rust.HealthReport(
    generatedAtMs: 1700000000000,
    items: const [
      rust.HealthItem(
        service: 'deezer',
        state: rust.HealthState.ok,
        latencyMs: 120,
        detail: 'ok',
        route: 'DirectRF',
      ),
      rust.HealthItem(
        service: 'soundcloud',
        state: rust.HealthState.degraded,
        latencyMs: 900,
        detail: 'timeout',
        route: 'ProxyEU',
      ),
    ],
    exportedLog: 'health ok=1 degraded=1',
  );

  @override
  Future<void> syncRegister({
    required String serverUrl,
    required String username,
    required String password,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {}

  @override
  Future<rust.SyncSession> syncLogin({
    required String serverUrl,
    required String username,
    required String password,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => rust.SyncSession(
    username: username,
    token: 'tok-123',
    serverUrl: serverUrl,
    expiresAtMs: 1800000000000,
  );

  final List<rust.EncryptedSnapshot> pushedSnapshots = [];
  rust.EncryptedSnapshot? remoteSnapshot;

  @override
  Future<void> syncPush({
    required rust.SyncSession session,
    required rust.EncryptedSnapshot snapshot,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    pushedSnapshots.add(snapshot);
  }

  @override
  Future<rust.EncryptedSnapshot?> syncPull({
    required rust.SyncSession session,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => remoteSnapshot;

  @override
  Future<void> syncLogout({
    required rust.SyncSession session,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {}

  @override
  rust.SyncKeyMaterial syncDeriveKeys({
    required String username,
    required String password,
  }) => const rust.SyncKeyMaterial(
    authHashHex: 'auth-hash',
    encryptionKeyHex: 'enc-key',
  );

  @override
  rust.EncryptedSnapshot syncEncryptSnapshot({
    required String keyHex,
    required List<rust.SyncDocument> documents,
    required String deviceId,
  }) => rust.EncryptedSnapshot(
    version: 1,
    nonceHex: '00' * 12,
    ciphertextBase64:
        '${documents.length}:${documents.map((d) => '${d.collection}/${d.entityId}').join(',')}',
    createdAtMs: 1700000000000,
    deviceId: deviceId,
  );

  @override
  List<rust.SyncDocument> syncDecryptSnapshot({
    required String keyHex,
    required rust.EncryptedSnapshot snapshot,
  }) {
    if (snapshot.ciphertextBase64.startsWith('remote:')) {
      return [
        rust.SyncDocument(
          collection: 'settings',
          entityId: 'theme',
          payloadJson: '{"value":"dark"}',
          updatedAtMs: 1800000000000,
          deleted: false,
        ),
      ];
    }
    return const [];
  }

  @override
  List<rust.SyncDocument> syncMergeDocuments({
    required List<rust.SyncDocument> local,
    required List<rust.SyncDocument> remote,
  }) {
    final map = <String, rust.SyncDocument>{};
    for (final doc in [...local, ...remote]) {
      final key = '${doc.collection}:${doc.entityId}';
      final existing = map[key];
      if (existing == null || doc.updatedAtMs >= existing.updatedAtMs) {
        map[key] = doc;
      }
    }
    return map.values.toList();
  }

  final List<rust.EncryptedSnapshot> webdavPushed = [];

  @override
  Future<void> syncWebdavPut({
    required String url,
    required String username,
    required String password,
    required rust.EncryptedSnapshot snapshot,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    webdavPushed.add(snapshot);
  }

  @override
  Future<rust.EncryptedSnapshot> syncWebdavGet({
    required String url,
    required String username,
    required String password,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => remoteSnapshot ?? _remoteSnapshot();

  @override
  Future<rust.EncryptedSnapshot> syncGithubGet({
    required String token,
    required String repo,
    required String path,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => remoteSnapshot ?? _remoteSnapshot();

  rust.EncryptedSnapshot _remoteSnapshot() => const rust.EncryptedSnapshot(
    version: 1,
    nonceHex: '00',
    ciphertextBase64: 'remote:snapshot',
    createdAtMs: 1700000000000,
    deviceId: 'peer',
  );

  @override
  Future<void> syncGithubPut({
    required String token,
    required String repo,
    required String path,
    required rust.EncryptedSnapshot snapshot,
    String? sha,
    required String message,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {}

  @override
  String backupEncrypt({required String password, required String plaintext}) =>
      'ENC:$password:${plaintext.length}:${plaintext.substring(0, plaintext.length.clamp(0, 3))}';

  @override
  String backupDecrypt({
    required String password,
    required String envelopeJson,
  }) {
    if (!envelopeJson.startsWith('ENC:$password:')) {
      throw Exception('bad password');
    }
    return 'decrypted-payload';
  }

  bool lanRunning = false;
  rust.LanPlaybackState? lanState;
  int? lastLanPort;

  @override
  Future<String> lanServerStart({
    required int port,
    required rust.LanPlaybackState initial,
  }) async {
    lanRunning = true;
    lanState = initial;
    lastLanPort = port;
    return '127.0.0.1:$port';
  }

  @override
  bool lanServerStop() {
    final was = lanRunning;
    lanRunning = false;
    return was;
  }

  @override
  rust.LanPlaybackState? lanServerGetState() => lanState;

  @override
  void lanServerSetState({required rust.LanPlaybackState state}) {
    lanState = state;
  }

  @override
  Future<rust.LanPlaybackState> lanClientGetState({
    required String addr,
  }) async =>
      lanState ??
      rust.LanPlaybackState(
        positionMs: BigInt.from(1234),
        isPlaying: true,
        volume: 0.8,
        queue: const [],
        updatedAtMs: 1700000000000,
        hostName: 'Peer',
        jamMode: false,
      );

  @override
  Future<rust.LanPlaybackState> lanClientSetState({
    required String addr,
    required rust.LanPlaybackState state,
  }) async {
    lanState = state;
    return state;
  }

  @override
  Future<rust.ClockSync> lanClientPing({required String addr}) async =>
      rust.ClockSync(
        rttMs: BigInt.from(12),
        offsetMs: 3,
        serverTimeMs: 1700000000000,
      );

  @override
  Future<rust.UpdateCheck> updaterCheck({
    required String repo,
    String? manifestUrl,
    required String currentVersion,
    required String platform,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => rust.UpdateCheck(
    currentVersion: currentVersion,
    latest: const rust.ReleaseInfo(
      version: '0.2.0',
      tag: 'v0.2.0',
      changelog: 'New features',
      androidUrl: 'https://example.org/omnimusic-0.2.0.apk',
      androidSha256: 'abc',
      windowsUrl: 'https://example.org/omnimusic-0.2.0.zip',
      windowsSha256: 'def',
    ),
    updateAvailable: true,
    platformAssetUrl: platform == 'windows'
        ? 'https://example.org/omnimusic-0.2.0.zip'
        : 'https://example.org/omnimusic-0.2.0.apk',
    platformSha256: platform == 'windows' ? 'def' : 'abc',
    detail: 'update available',
  );

  @override
  Future<rust.UpdateDownload> updaterDownload({
    required String url,
    required String expectedSha256,
    required String destPath,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => rust.UpdateDownload(
    path: destPath,
    bytes: BigInt.from(4096),
    sha256: expectedSha256,
    verified: true,
  );

  @override
  String updaterPrepareWindows({
    required String zipPath,
    required String installDir,
    required String scriptPath,
  }) => scriptPath;

  @override
  void updaterLaunchWindowsScript({required String scriptPath}) {}

  @override
  Future<rust.EndpointsUpdate> updaterRefreshEndpoints({
    String? url,
    required String destPath,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => rust.EndpointsUpdate(
    savedPath: destPath,
    schemaVersion: 2,
    updatedAt: '2026-12-29T00:00:00Z',
    bytes: BigInt.from(512),
  );

  @override
  rust.EndpointsUpdate endpointsReloadFile({required String path}) =>
      rust.EndpointsUpdate(
        savedPath: path,
        schemaVersion: 2,
        updatedAt: '2026-12-29T00:00:00Z',
        bytes: BigInt.from(512),
      );

  @override
  String endpointsCurrentJson() => '{"schema_version":2}';

  // ---- Sprint 5-7 follow-up test doubles ------------------------------------------------
  @override
  bool ffmpegAvailable() => true;
  @override
  String? ffmpegPath() => r'C:\Tools\ffmpeg.exe';

  final List<String> analyzedPaths = [];
  @override
  Future<rust.TrackFeatures> analyzeTrackFile({required String path}) async {
    analyzedPaths.add(path);
    return const rust.TrackFeatures(bpm: 128.0, camelot: '8B', energy: 0.75);
  }

  @override
  Future<Float32List> spectrumFrame({
    required String path,
    required int positionMs,
    int windowMs = 120,
    int bands = 32,
  }) async =>
      Float32List.fromList(List.generate(bands, (i) => (i + 1) / bands));

  Map<String, dynamic> tagSnapshot = {
    'title': 'Around The World',
    'artist': 'Daft Punk',
    'album': 'Homework',
    'year': 1997,
    'track_number': 1,
  };
  final List<Map<String, String>> tagWrites = [];

  @override
  Future<String> tagsReadJson({required String path}) async =>
      jsonEncode({'path': path, ...tagSnapshot});

  @override
  Future<String> tagsWriteJson({
    required String path,
    required String tagsJson,
    String? coverPath,
  }) async {
    final decoded = (jsonDecode(tagsJson) as Map).cast<String, dynamic>();
    tagWrites.add({'path': path, 'tags': tagsJson, 'cover': coverPath ?? ''});
    tagSnapshot = {...tagSnapshot, ...decoded};
    return jsonEncode({'path': path, ...tagSnapshot});
  }

  int qrEncodes = 0;
  String qrDecodeResult = 'omnimusic://pair?addr=192.168.1.5&port=8765';
  String? lastQrDecodedPayload;

  @override
  String qrEncodeJson({required String text}) {
    qrEncodes++;
    // Deterministic fake matrix (size 21) for widget tests.
    final modules = List<int>.generate(21 * 21, (i) => i % 3 == 0 ? 1 : 0);
    return jsonEncode({'size': 21, 'modules': modules});
  }

  @override
  String qrDecodeGray({
    required Uint8List gray,
    required int width,
    required int height,
  }) {
    lastQrDecodedPayload = '${width}x$height:${gray.length}';
    return qrDecodeResult;
  }

  List<String> discoveredHosts = ['192.168.1.10'];
  @override
  Future<List<String>> lanDiscoverHosts({
    int timeoutMs = 1500,
    int port = 8765,
  }) async => discoveredHosts;

  String fpcalcResult = '{"fingerprint":"AQADtest","duration":215}';
  String acoustidResult =
      '[{"recording_id":"rec-1","title":"Around The World","artists":["Daft Punk"],"score":0.92,"release":"Homework"}]';
  int acoustidCalls = 0;

  @override
  Future<String> radioFpcalcJson({required String path}) async => fpcalcResult;

  @override
  Future<String> acoustidLookupJson({
    required String fingerprint,
    required int durationS,
    required String clientKey,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    acoustidCalls++;
    return acoustidResult;
  }
}

class FakeSecretStore implements SecretStore {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

class FakeVpnSecretStore implements VpnSecretStore {
  final Map<String, String> values = {};
  final FakeSecretStore secrets = FakeSecretStore();

  @override
  Future<String?> readNodes() async => values['nodes'];

  @override
  Future<void> writeNodes(String value) async => values['nodes'] = value;

  @override
  Future<void> deleteNodes() async => values.remove('nodes');

  @override
  Future<String?> readSubscriptionUrl() async => values['sub'];

  @override
  Future<void> writeSubscriptionUrl(String value) async =>
      values['sub'] = value;

  @override
  Future<String?> readMode() async => values['mode'];

  @override
  Future<void> writeMode(String value) async => values['mode'] = value;

  @override
  Future<int?> readPort() async {
    final raw = values['port'];
    return raw == null ? null : int.tryParse(raw);
  }

  @override
  Future<void> writePort(int value) async => values['port'] = value.toString();
}

class FakeAudioEngine implements AudioEngine {
  final StreamController<AudioSnapshot> _controller =
      StreamController<AudioSnapshot>.broadcast();
  final StreamController<AudioInterruption> _interruptions =
      StreamController<AudioInterruption>.broadcast();
  final List<PlaybackRequest> requests = [];
  final List<PlaybackRequest> artworkUpdates = [];
  AudioSnapshot _snapshot = const AudioSnapshot();
  double volume = 1.0;
  double duckFactor = 1.0;
  Future<void> Function()? onNext;
  Future<void> Function()? onPrevious;
  Future<List<MediaItem>> Function(
    String parentMediaId,
    int page,
    int pageSize,
  )?
  browseCallback;
  Future<void> Function(MediaItem item)? onPlayMediaItem;
  Future<void> Function(String mediaId)? onPlayFromMediaId;
  Future<void> Function(String query)? onSearch;
  Future<void> Function(String action)? onCustomAction;

  @override
  AudioSnapshot get snapshot => _snapshot;

  @override
  Stream<AudioSnapshot> get snapshots => _controller.stream;

  @override
  Stream<AudioInterruption> get interruptions => _interruptions.stream;

  void emitInterruption(AudioInterruption event) {
    if (!_interruptions.isClosed) _interruptions.add(event);
  }

  @override
  Future<void> setDuckFactor(double factor) async => duckFactor = factor;

  @override
  void setBrowseCallback(
    Future<List<MediaItem>> Function(
      String parentMediaId,
      int page,
      int pageSize,
    )?
    callback,
  ) => browseCallback = callback;

  @override
  void setMediaItemCallbacks({
    Future<void> Function(MediaItem item)? onPlayMediaItem,
    Future<void> Function(String mediaId)? onPlayFromMediaId,
    Future<void> Function(String query)? onSearch,
    Future<void> Function(String action)? onCustomAction,
  }) {
    this.onPlayMediaItem = onPlayMediaItem;
    this.onPlayFromMediaId = onPlayFromMediaId;
    this.onSearch = onSearch;
    this.onCustomAction = onCustomAction;
  }

  void _emit(AudioSnapshot next) {
    _snapshot = next;
    if (!_controller.isClosed) _controller.add(next);
  }

  /// Test hook to simulate messages from the real audio engine.
  void emit(AudioSnapshot next) => _emit(next);

  @override
  Future<void> initialize() async {}

  @override
  Future<void> play(PlaybackRequest request) async {
    requests.add(request);
    _emit(
      AudioSnapshot(
        playing: true,
        position: request.startPosition,
        duration: request.duration ?? const Duration(minutes: 3),
      ),
    );
  }

  @override
  Future<void> updateArtwork(PlaybackRequest request) async {
    artworkUpdates.add(request);
  }

  @override
  Future<void> pause() async => _emit(_snapshot.copyWith(playing: false));

  @override
  Future<void> resume() async =>
      _emit(_snapshot.copyWith(playing: true, completed: false));

  @override
  Future<void> seek(Duration position) async =>
      _emit(_snapshot.copyWith(position: position));

  @override
  Future<void> stop() async => _emit(const AudioSnapshot());

  @override
  Future<void> setVolume(double value) async => volume = value;

  @override
  void setSkipCallbacks(
    Future<void> Function()? next,
    Future<void> Function()? previous,
  ) {
    onNext = next;
    onPrevious = previous;
  }

  rust.DspConfig? appliedDsp;
  String? appliedFilter;

  @override
  Future<void> applyDsp({
    required rust.DspConfig config,
    required String filter,
    required List<String> properties,
  }) async {
    appliedDsp = config;
    appliedFilter = filter;
  }

  @override
  Future<void> dispose() async {
    await _controller.close();
    await _interruptions.close();
  }
}

/// In-memory platform glue for widget/controller tests (widgets, alarms, PiP, sensors, HUD).
class FakePlatformServices implements PlatformServices {
  final List<Map<String, dynamic>> widgetUpdates = [];
  final List<List<AppShortcutEntry>> shortcutSets = [];
  final Map<String, Map<String, dynamic>> scheduledAlarms = {};
  final List<String> cancelledAlarms = [];
  int pipCalls = 0;
  bool carMode = false;
  bool? volumeKeysEnabled;
  bool hudEnabled = false;
  bool? trayEnabled;
  bool? closeToTray;
  bool? globalMediaKeys;
  bool? hudClickThrough;
  int showMainWindowCalls = 0;
  final Map<String, String> artworkCache = {};
  final List<String> installedUpdates = [];
  int openInstallPermissionCalls = 0;
  String installResult = 'started';
  String? initialLink;
  final StreamController<bool> proximityController =
      StreamController<bool>.broadcast();
  final StreamController<void> shakeController =
      StreamController<void>.broadcast();
  final StreamController<String> deepLinkController =
      StreamController<String>.broadcast();
  final StreamController<String> mediaKeyController =
      StreamController<String>.broadcast();
  final StreamController<String> trayActionController =
      StreamController<String>.broadcast();

  @override
  Future<void> updateWidget({
    required String title,
    required String artist,
    required bool playing,
    String? coverUrl,
  }) async {
    widgetUpdates.add({
      'title': title,
      'artist': artist,
      'playing': playing,
      'coverUrl': coverUrl,
    });
  }

  @override
  Future<void> setDynamicShortcuts(List<AppShortcutEntry> shortcuts) async =>
      shortcutSets.add(shortcuts);

  @override
  Future<void> scheduleAlarm({
    required String id,
    required String label,
    required int hour,
    required int minute,
    int daysMask = 127,
    String? payload,
  }) async {
    scheduledAlarms[id] = {
      'label': label,
      'hour': hour,
      'minute': minute,
      'daysMask': daysMask,
      'payload': payload,
    };
  }

  @override
  Future<void> cancelAlarm(String id) async => cancelledAlarms.add(id);

  @override
  Future<void> enterPictureInPicture() async => pipCalls++;

  @override
  Future<bool> isCarMode() async => carMode;

  @override
  Future<void> setVolumeKeyControls(bool enabled) async =>
      volumeKeysEnabled = enabled;

  @override
  Stream<bool> get proximityNear => proximityController.stream;

  @override
  Stream<void> get shakeEvents => shakeController.stream;

  @override
  Stream<String> get deepLinks => deepLinkController.stream;

  @override
  Future<String?> initialDeepLink() async => initialLink;

  @override
  Future<void> setDesktopHud({required bool enabled}) async =>
      hudEnabled = enabled;

  @override
  Stream<String> get mediaKeyEvents => mediaKeyController.stream;

  @override
  Stream<String> get trayActions => trayActionController.stream;

  @override
  Future<void> setTrayEnabled(bool enabled) async => trayEnabled = enabled;

  @override
  Future<void> setCloseToTray(bool enabled) async => closeToTray = enabled;

  @override
  Future<void> setGlobalMediaKeys(bool enabled) async =>
      globalMediaKeys = enabled;

  @override
  Future<void> setHudClickThrough(bool enabled) async =>
      hudClickThrough = enabled;

  @override
  Future<void> showMainWindow() async => showMainWindowCalls += 1;

  @override
  Future<String?> cacheArtwork({
    required Uint8List bytes,
    required String id,
  }) async {
    artworkCache[id] = '${bytes.length}';
    return 'content://dev.thodstein.omnimusic.artwork/$id';
  }

  @override
  Future<String> installAndroidUpdate(String path) async {
    installedUpdates.add(path);
    return installResult;
  }

  @override
  Future<void> openInstallPermissionSettings() async {
    openInstallPermissionCalls += 1;
  }

  Future<void> dispose() async {
    await proximityController.close();
    await shakeController.close();
    await deepLinkController.close();
    await mediaKeyController.close();
    await trayActionController.close();
  }
}
