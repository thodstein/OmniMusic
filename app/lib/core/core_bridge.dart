import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../src/rust/api.dart' as rust;

/// Testable boundary in front of the generated flutter_rust_bridge functions.
///
/// Sprint 2-7 methods have default implementations that delegate to the generated Rust API.
/// [NativeCoreBridge] inherits them; widget tests can override only what they exercise.
abstract class CoreBridge {
  Future<String> initCrashGuard(String logDir);
  Future<List<String>> listCrashLogs(String logDir);
  Future<String> readCrashLog(String logDir, String fileName);
  String coreVersion();
  rust.RouteDecision classifyRoute(String hostOrUrl, rust.VpnMode mode);
  Future<rust.LocalScanReport> scanLocalLibrary(String root);
  Future<List<rust.CanonicalTrack>> ytmSearch({
    required String query,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  });
  Future<rust.AudioStreamResult> ytmResolve({
    required String videoId,
    required rust.VpnMode mode,
    int? socksPort,
    int? maxBitrateKbps,
  });
  String? vpnResolveBinary();
  Future<rust.VpnStatus> vpnInitialize({String? binaryPath});

  /// Sets the writable directory used for the sing-box config/log (Android app cache).
  void vpnSetTempDir(String? path) {}
  Future<rust.VpnStatus> vpnStart({
    required rust.VpnMode mode,
    required int port,
    String? nodePayload,
  });
  Future<rust.VpnStatus> vpnStop();
  rust.VpnStatus vpnStatus();
  Future<List<rust.VpnNodeSummary>> vpnSetNodes(String payload);
  List<rust.VpnNodeSummary> vpnNodes();
  Future<List<rust.VpnNodeSummary>> vpnRefreshNodes(String subscriptionUrl);
  Future<String> vpnFetchSubscription(String subscriptionUrl);
  Future<rust.VpnNodeSummary?> vpnSelectFastestNode();
  void vpnValidateConfig(String jsonConfig);

  // ---- Sprint 2: meta-catalog / resolver / DSP / downloads / storage --------------------------
  Future<rust.CatalogSearchResponse> catalogSearch({
    required String query,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
    required bool includeYtm,
  }) => rust.catalogSearch(
    query: query,
    limit: limit,
    mode: mode,
    socksPort: socksPort,
    includeYtm: includeYtm,
  );

  Future<List<rust.ArtistRelease>> catalogArtistReleases({
    required String artist,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.catalogArtistReleases(
    artist: artist,
    mode: mode,
    socksPort: socksPort,
  );

  Future<rust.AudioStreamResult> resolveTrack({
    required rust.CanonicalTrack track,
    required rust.VpnMode mode,
    int? socksPort,
    required bool preferLossless,
    int? maxBitrateKbps,
    required bool allowVideoFallback,
  }) => rust.resolveTrack(
    track: track,
    mode: mode,
    socksPort: socksPort,
    preferLossless: preferLossless,
    maxBitrateKbps: maxBitrateKbps,
    allowVideoFallback: allowVideoFallback,
  );

  rust.DspConfig dspDefaultConfig() => rust.dspDefaultConfig();
  String dspBuildFilter({required rust.DspConfig config}) =>
      rust.dspBuildFilter(config: config);
  List<String> dspBuildProperties({required rust.DspConfig config}) =>
      rust.dspBuildProperties(config: config);
  double dspLoudnessGain({
    required double sourceLufs,
    required double targetLufs,
    double? truePeakDb,
  }) => rust.dspLoudnessGain(
    sourceLufs: sourceLufs,
    targetLufs: targetLufs,
    truePeakDb: truePeakDb,
  );
  String dspQualityLabel({
    String? codec,
    int? bitrateKbps,
    int? sampleRateHz,
    int? bitDepth,
  }) => rust.dspQualityLabel(
    codec: codec,
    bitrateKbps: bitrateKbps,
    sampleRateHz: sampleRateHz,
    bitDepth: bitDepth,
  );
  List<rust.AutoEqModel> autoeqSearch({
    required String query,
    required int limit,
  }) => rust.autoeqSearch(query: query, limit: limit);
  rust.AutoEqProfile autoeqParseProfile({
    required String modelId,
    required String text,
  }) => rust.autoeqParseProfile(modelId: modelId, text: text);
  Future<rust.AutoEqProfile> autoeqFetchProfile({
    required String modelId,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.autoeqFetchProfile(
    modelId: modelId,
    mode: mode,
    socksPort: socksPort,
  );

  /// Non-cancellable download used by Smart Pre-cache and legacy callers. It never registers a
  /// cancellation key, so no [downloadCancel] call can abort it.
  Future<rust.DownloadOutcome> downloadTrack({
    required rust.DownloadRequest request,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.downloadTrack(request: request, mode: mode, socksPort: socksPort);

  /// Download registered under [cancelKey] so [downloadCancel] with the same key aborts only
  /// this call (never a concurrent download of the same track under another key).
  Future<rust.DownloadOutcome> downloadTrackCancellable({
    required rust.DownloadRequest request,
    required rust.VpnMode mode,
    int? socksPort,
    required String cancelKey,
  }) => downloadTrack(request: request, mode: mode, socksPort: socksPort);

  /// Requests cancellation of the in-flight cancellable download registered under [cancelKey].
  void downloadCancel({required String cancelKey}) {}

  /// Reports whether the core has a registered cancellable download under [cancelKey].
  bool downloadIsActive({required String cancelKey}) => false;

  Future<List<rust.CanonicalTrack>> opensubsonicSearch({
    required String baseUrl,
    required String username,
    required String password,
    required String query,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.opensubsonicSearch(
    baseUrl: baseUrl,
    username: username,
    password: password,
    query: query,
    limit: limit,
    mode: mode,
    socksPort: socksPort,
  );

  Future<List<rust.CanonicalTrack>> opensubsonicAlbum({
    required String baseUrl,
    required String username,
    required String password,
    required String albumId,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.opensubsonicAlbum(
    baseUrl: baseUrl,
    username: username,
    password: password,
    albumId: albumId,
    mode: mode,
    socksPort: socksPort,
  );

  Future<rust.AudioStreamResult> opensubsonicResolve({
    required rust.CanonicalTrack track,
    required String baseUrl,
    required String username,
    required String password,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.opensubsonicResolve(
    track: track,
    baseUrl: baseUrl,
    username: username,
    password: password,
    mode: mode,
    socksPort: socksPort,
  );

  List<rust.CanonicalTrack> planPrecache({
    required List<rust.CanonicalTrack> queue,
    required int currentIndex,
    required int lookahead,
  }) => rust.planPrecache(
    queue: queue,
    currentIndex: currentIndex,
    lookahead: lookahead,
  );

  rust.StorageReport storageScan({
    required String root,
    required BigInt quotaBytes,
  }) => rust.storageScan(root: root, quotaBytes: quotaBytes);
  List<String> storagePruneLru({
    required String root,
    required BigInt quotaBytes,
  }) => rust.storagePruneLru(root: root, quotaBytes: quotaBytes);
  String storageCompressFlac({
    required String sourcePath,
    required String outputDir,
  }) => rust.storageCompressFlac(sourcePath: sourcePath, outputDir: outputDir);
  rust.LibraryAuditReport libraryAudit({
    required List<rust.CanonicalTrack> tracks,
  }) => rust.libraryAudit(tracks: tracks);
  Float32List ringtoneWaveform({required String path, required int points}) =>
      rust.ringtoneWaveform(path: path, points: points);
  BigInt ringtoneCutWav({
    required String sourcePath,
    required String outputPath,
    required BigInt startMs,
    required BigInt endMs,
    required BigInt fadeInMs,
    required BigInt fadeOutMs,
  }) => rust.ringtoneCutWav(
    sourcePath: sourcePath,
    outputPath: outputPath,
    startMs: startMs,
    endMs: endMs,
    fadeInMs: fadeInMs,
    fadeOutMs: fadeOutMs,
  );

  // ---- Sprint 3: lyrics / Wave / import --------------------------------------------------------
  Future<rust.LyricsBundle> lyricsFetch({
    required rust.CanonicalTrack track,
    String? translateTo,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.lyricsFetch(
    track: track,
    translateTo: translateTo,
    mode: mode,
    socksPort: socksPort,
  );

  Future<List<rust.CanonicalTrack>> lyricsSearch({
    required String query,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.lyricsSearch(
    query: query,
    limit: limit,
    mode: mode,
    socksPort: socksPort,
  );

  List<rust.LyricsLine> lyricsParseLrc({required String text}) =>
      rust.lyricsParseLrc(text: text);

  rust.WavePlan waveGenerate({
    required rust.WaveConfig config,
    required List<rust.CanonicalTrack> candidates,
    required rust.TasteProfile profile,
    required List<rust.PlaybackHistoryEvent> history,
    required List<String> bannedKeys,
    int? nowMs,
  }) => rust.waveGenerate(
    config: config,
    candidates: candidates,
    profile: profile,
    history: history,
    bannedKeys: bannedKeys,
    nowMs: nowMs,
  );

  rust.TasteProfile waveApplyEvent({
    required rust.TasteProfile profile,
    required rust.PlaybackHistoryEvent event,
    required BigInt durationMs,
    String? artist,
  }) => rust.waveApplyEvent(
    profile: profile,
    event: event,
    durationMs: durationMs,
    artist: artist,
  );

  rust.TasteProfile waveAddWeight({
    required rust.TasteProfile profile,
    required String key,
    required double delta,
    int? nowMs,
  }) => rust.waveAddWeight(
    profile: profile,
    key: key,
    delta: delta,
    nowMs: nowMs,
  );

  rust.WrappedStats wrappedStats({
    required List<rust.PlaybackHistoryEvent> events,
    required List<rust.CanonicalTrack> tracks,
    required int periodStartMs,
    required int periodEndMs,
  }) => rust.wrappedStats(
    events: events,
    tracks: tracks,
    periodStartMs: periodStartMs,
    periodEndMs: periodEndMs,
  );

  List<rust.CanonicalTrack> smartPlaylistFilter({
    required List<rust.CanonicalTrack> tracks,
    required String rulesJson,
    required List<rust.TrackFeatures> features,
    required List<String> featureIds,
    required List<rust.PlaybackHistoryEvent> history,
    int? nowMs,
  }) => rust.smartPlaylistFilter(
    tracks: tracks,
    rulesJson: rulesJson,
    features: features,
    featureIds: featureIds,
    history: history,
    nowMs: nowMs,
  );

  String? camelotFromKey({required String key}) =>
      rust.camelotFromKey(key: key);
  rust.TrackFeatures trackFeatures({
    double? bpm,
    String? key,
    double? energy,
  }) => rust.trackFeatures(bpm: bpm, key: key, energy: energy);
  List<rust.CanonicalTrack> harmonicAutomix({
    required List<rust.CanonicalTrack> tracks,
    required List<rust.TrackFeatures> features,
    required List<String> featureIds,
  }) => rust.harmonicAutomix(
    tracks: tracks,
    features: features,
    featureIds: featureIds,
  );

  rust.ImportParseResult importParse({
    required String input,
    String? sourceHint,
  }) => rust.importParse(input: input, sourceHint: sourceHint);
  rust.DeepLinkInfo? deepLinkParse({required String url}) =>
      rust.deepLinkParse(url: url);
  Future<rust.ImportParseResult> importResolveDeepLink({
    required String url,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.importResolveDeepLink(url: url, mode: mode, socksPort: socksPort);
  Future<rust.ImportReport> importMatchEntries({
    required rust.ImportParseResult parsed,
    required rust.VpnMode mode,
    int? socksPort,
    required int limit,
  }) => rust.importMatchEntries(
    parsed: parsed,
    mode: mode,
    socksPort: socksPort,
    limit: limit,
  );

  // ---- Sprint 4: radio -----------------------------------------------------------------------
  Future<List<rust.RadioStation>> radioSearch({
    required String query,
    String? tag,
    String? country,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.radioSearch(
    query: query,
    tag: tag,
    country: country,
    limit: limit,
    mode: mode,
    socksPort: socksPort,
  );
  Future<String> radioResolvePlaylist({
    required String url,
    required rust.RegionRoute regionRoute,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.radioResolvePlaylist(
    url: url,
    regionRoute: regionRoute,
    mode: mode,
    socksPort: socksPort,
  );
  rust.IcyMetadataEvent radioParseIcy({
    required String raw,
    String? stationName,
  }) => rust.radioParseIcy(raw: raw, stationName: stationName);
  List<rust.RadioStation> radioParseFallbackCatalog({required String json}) =>
      rust.radioParseFallbackCatalog(json: json);
  String radioParsePlaylist({required String content, String? baseUrl}) =>
      rust.radioParsePlaylist(content: content, baseUrl: baseUrl);
  Future<void> radioRecordingStart({
    required rust.StreamRecordingConfig config,
    required String streamUrl,
    String? stationName,
    required rust.RegionRoute regionRoute,
    required rust.VpnMode mode,
    int? socksPort,
    required bool splitByTrack,
  }) => rust.radioRecordingStart(
    config: config,
    streamUrl: streamUrl,
    stationName: stationName,
    regionRoute: regionRoute,
    mode: mode,
    socksPort: socksPort,
    splitByTrack: splitByTrack,
  );
  String radioRecordingStop({required String stationId}) =>
      rust.radioRecordingStop(stationId: stationId);
  rust.RadioRecordingStatus? radioRecordingStatus({
    required String stationId,
  }) => rust.radioRecordingStatus(stationId: stationId);

  // ---- 0.2.0: trackers (Last.fm / ListenBrainz), podcasts, playlist export -------------------
  Future<String> lastfmAuth({
    required String apiKey,
    required String apiSecret,
    required String username,
    required String password,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.lastfmAuth(
    apiKey: apiKey,
    apiSecret: apiSecret,
    username: username,
    password: password,
    mode: mode,
    socksPort: socksPort,
  );

  Future<void> lastfmNowPlaying({
    required String apiKey,
    required String apiSecret,
    required String sessionKey,
    required String artist,
    required String title,
    String? album,
    required BigInt durationMs,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.lastfmNowPlaying(
    apiKey: apiKey,
    apiSecret: apiSecret,
    sessionKey: sessionKey,
    artist: artist,
    title: title,
    album: album,
    durationMs: durationMs,
    mode: mode,
    socksPort: socksPort,
  );

  Future<void> lastfmScrobble({
    required String apiKey,
    required String apiSecret,
    required String sessionKey,
    required String artist,
    required String title,
    String? album,
    required int timestamp,
    required BigInt durationMs,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.lastfmScrobble(
    apiKey: apiKey,
    apiSecret: apiSecret,
    sessionKey: sessionKey,
    artist: artist,
    title: title,
    album: album,
    timestamp: timestamp,
    durationMs: durationMs,
    mode: mode,
    socksPort: socksPort,
  );

  Future<void> lastfmLove({
    required String apiKey,
    required String apiSecret,
    required String sessionKey,
    required String artist,
    required String title,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.lastfmLove(
    apiKey: apiKey,
    apiSecret: apiSecret,
    sessionKey: sessionKey,
    artist: artist,
    title: title,
    mode: mode,
    socksPort: socksPort,
  );

  Future<List<rust.CanonicalTrack>> lastfmSimilarTracks({
    required String apiKey,
    required String apiSecret,
    required String artist,
    required String title,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.lastfmSimilarTracks(
    apiKey: apiKey,
    apiSecret: apiSecret,
    artist: artist,
    title: title,
    limit: limit,
    mode: mode,
    socksPort: socksPort,
  );

  Future<String> listenbrainzValidateToken({
    required String token,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.listenbrainzValidateToken(
    token: token,
    mode: mode,
    socksPort: socksPort,
  );

  Future<void> listenbrainzPlayingNow({
    required String token,
    required String artist,
    required String title,
    String? album,
    required BigInt durationMs,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.listenbrainzPlayingNow(
    token: token,
    artist: artist,
    title: title,
    album: album,
    durationMs: durationMs,
    mode: mode,
    socksPort: socksPort,
  );

  Future<void> listenbrainzScrobble({
    required String token,
    required String artist,
    required String title,
    String? album,
    required int timestamp,
    required BigInt durationMs,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.listenbrainzScrobble(
    token: token,
    artist: artist,
    title: title,
    album: album,
    timestamp: timestamp,
    durationMs: durationMs,
    mode: mode,
    socksPort: socksPort,
  );

  Future<List<rust.PodcastShow>> podcastSearch({
    required String query,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.podcastSearch(
    query: query,
    limit: limit,
    mode: mode,
    socksPort: socksPort,
  );

  Future<rust.PodcastFeed> podcastFetchFeed({
    required String feedUrl,
    required rust.VpnMode mode,
    int? socksPort,
  }) =>
      rust.podcastFetchFeed(feedUrl: feedUrl, mode: mode, socksPort: socksPort);

  Future<String> playlistExport({
    required String name,
    required List<rust.CanonicalTrack> tracks,
    required String format,
  }) => rust.playlistExport(name: name, tracks: tracks, format: format);

  // ---- 0.3.0: scrobble rules/batch, podcast cache/OPML, radio M3U -------------------------
  Future<String> scrobbleCleanMetadata({
    required String artist,
    required String title,
    required String rulesJson,
  }) => rust.scrobbleCleanMetadata(
    artist: artist,
    title: title,
    rulesJson: rulesJson,
  );

  Future<int> listenbrainzSubmitBatch({
    required String token,
    required String listensJson,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.listenbrainzSubmitBatch(
    token: token,
    listensJson: listensJson,
    mode: mode,
    socksPort: socksPort,
  );

  Future<BigInt> podcastDownloadEpisode({
    required String audioUrl,
    required String destPath,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.podcastDownloadEpisode(
    audioUrl: audioUrl,
    destPath: destPath,
    mode: mode,
    socksPort: socksPort,
  );

  String podcastExportOpml({required List<rust.PodcastShow> shows}) =>
      rust.podcastExportOpml(shows: shows);

  List<rust.PodcastShow> podcastParseOpml({required String xml}) =>
      rust.podcastParseOpml(xml: xml);

  String radioExportM3U({required List<rust.RadioStation> stations}) =>
      rust.radioExportM3U(stations: stations);

  // ---- Sprint 6: chords / health / sync / backup / LAN ---------------------------------------
  rust.ChordSheet chordsParse({
    required String input,
    required String source,
  }) => rust.chordsParse(input: input, source: source);
  rust.ChordSheet chordsTranspose({
    required rust.ChordSheet sheet,
    required int semitones,
  }) => rust.chordsTranspose(sheet: sheet, semitones: semitones);
  Future<rust.ChordSheet> chordsFetchAmdm({
    required String query,
    String? baseUrl,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.chordsFetchAmdm(
    query: query,
    baseUrl: baseUrl,
    mode: mode,
    socksPort: socksPort,
  );

  Future<rust.HealthReport> healthCheckAll({
    required rust.VpnMode mode,
    int? socksPort,
    required int timeoutMs,
  }) => rust.healthCheckAll(
    mode: mode,
    socksPort: socksPort,
    timeoutMs: timeoutMs,
  );

  rust.SyncKeyMaterial syncDeriveKeys({
    required String username,
    required String password,
  }) => rust.syncDeriveKeys(username: username, password: password);
  rust.EncryptedSnapshot syncEncryptSnapshot({
    required String keyHex,
    required List<rust.SyncDocument> documents,
    required String deviceId,
  }) => rust.syncEncryptSnapshot(
    keyHex: keyHex,
    documents: documents,
    deviceId: deviceId,
  );
  List<rust.SyncDocument> syncDecryptSnapshot({
    required String keyHex,
    required rust.EncryptedSnapshot snapshot,
  }) => rust.syncDecryptSnapshot(keyHex: keyHex, snapshot: snapshot);
  List<rust.SyncDocument> syncMergeDocuments({
    required List<rust.SyncDocument> local,
    required List<rust.SyncDocument> remote,
  }) => rust.syncMergeDocuments(local: local, remote: remote);
  Future<void> syncRegister({
    required String serverUrl,
    required String username,
    required String password,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.syncRegister(
    serverUrl: serverUrl,
    username: username,
    password: password,
    mode: mode,
    socksPort: socksPort,
  );
  Future<rust.SyncSession> syncLogin({
    required String serverUrl,
    required String username,
    required String password,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.syncLogin(
    serverUrl: serverUrl,
    username: username,
    password: password,
    mode: mode,
    socksPort: socksPort,
  );
  Future<void> syncPush({
    required rust.SyncSession session,
    required rust.EncryptedSnapshot snapshot,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.syncPush(
    session: session,
    snapshot: snapshot,
    mode: mode,
    socksPort: socksPort,
  );
  Future<rust.EncryptedSnapshot?> syncPull({
    required rust.SyncSession session,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.syncPull(session: session, mode: mode, socksPort: socksPort);
  Future<void> syncLogout({
    required rust.SyncSession session,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.syncLogout(session: session, mode: mode, socksPort: socksPort);

  // ---- 0.7.0: TLS pinning for the sync server (default implementations delegate to the
  // plain HTTP path so existing test fakes keep working) ----

  /// Registers over HTTPS with optional `tlsMode` (`system|pinned|self_signed`) and SPKI pin.
  Future<void> syncRegisterTls({
    required String serverUrl,
    required String username,
    required String password,
    String? tlsMode,
    String? tlsPinSha256,
    required rust.VpnMode mode,
    int? socksPort,
  }) => syncRegister(
    serverUrl: serverUrl,
    username: username,
    password: password,
    mode: mode,
    socksPort: socksPort,
  );

  Future<rust.SyncSession> syncLoginTls({
    required String serverUrl,
    required String username,
    required String password,
    String? tlsMode,
    String? tlsPinSha256,
    required rust.VpnMode mode,
    int? socksPort,
  }) => syncLogin(
    serverUrl: serverUrl,
    username: username,
    password: password,
    mode: mode,
    socksPort: socksPort,
  );

  Future<void> syncPushTls({
    required rust.SyncSession session,
    required rust.EncryptedSnapshot snapshot,
    String? tlsMode,
    String? tlsPinSha256,
    required rust.VpnMode mode,
    int? socksPort,
  }) => syncPush(
    session: session,
    snapshot: snapshot,
    mode: mode,
    socksPort: socksPort,
  );

  Future<rust.EncryptedSnapshot?> syncPullTls({
    required rust.SyncSession session,
    String? tlsMode,
    String? tlsPinSha256,
    required rust.VpnMode mode,
    int? socksPort,
  }) => syncPull(session: session, mode: mode, socksPort: socksPort);

  Future<void> syncLogoutTls({
    required rust.SyncSession session,
    String? tlsMode,
    String? tlsPinSha256,
    required rust.VpnMode mode,
    int? socksPort,
  }) => syncLogout(session: session, mode: mode, socksPort: socksPort);

  /// Probes the server certificate (returns certificate JSON, or `none` for plain HTTP).
  Future<String> syncProbeTls({
    required String serverUrl,
    String? tlsMode,
    String? tlsPinSha256,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => 'none';
  Future<void> syncWebdavPut({
    required String url,
    required String username,
    required String password,
    required rust.EncryptedSnapshot snapshot,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.syncWebdavPut(
    url: url,
    username: username,
    password: password,
    snapshot: snapshot,
    mode: mode,
    socksPort: socksPort,
  );
  Future<rust.EncryptedSnapshot> syncWebdavGet({
    required String url,
    required String username,
    required String password,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.syncWebdavGet(
    url: url,
    username: username,
    password: password,
    mode: mode,
    socksPort: socksPort,
  );
  Future<rust.EncryptedSnapshot> syncGithubGet({
    required String token,
    required String repo,
    required String path,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.syncGithubGet(
    token: token,
    repo: repo,
    path: path,
    mode: mode,
    socksPort: socksPort,
  );
  Future<void> syncGithubPut({
    required String token,
    required String repo,
    required String path,
    required rust.EncryptedSnapshot snapshot,
    String? sha,
    required String message,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.syncGithubPut(
    token: token,
    repo: repo,
    path: path,
    snapshot: snapshot,
    sha: sha,
    message: message,
    mode: mode,
    socksPort: socksPort,
  );

  String backupEncrypt({required String password, required String plaintext}) =>
      rust.backupEncrypt(password: password, plaintext: plaintext);
  String backupDecrypt({
    required String password,
    required String envelopeJson,
  }) => rust.backupDecrypt(password: password, envelopeJson: envelopeJson);

  Future<String> lanServerStart({
    required int port,
    required rust.LanPlaybackState initial,
  }) => rust.lanServerStart(port: port, initial: initial);
  bool lanServerStop() => rust.lanServerStop();
  rust.LanPlaybackState? lanServerGetState() => rust.lanServerGetState();
  void lanServerSetState({required rust.LanPlaybackState state}) =>
      rust.lanServerSetState(state: state);
  Future<rust.LanPlaybackState> lanClientGetState({required String addr}) =>
      rust.lanClientGetState(addr: addr);
  Future<rust.LanPlaybackState> lanClientSetState({
    required String addr,
    required rust.LanPlaybackState state,
  }) => rust.lanClientSetState(addr: addr, state: state);
  Future<rust.ClockSync> lanClientPing({required String addr}) =>
      rust.lanClientPing(addr: addr);

  // ---- 0.7.0: LAN pairing + HMAC auth + TLS. Default implementations keep the legacy
  // un-authenticated loopback protocol so existing test fakes keep working. ----

  /// Generates a LAN pairing payload JSON `{peerId, lanToken, certFingerprint?}`.
  String lanPairingGenerate() => '';
  String lanPairingParse({required String pairingJson}) {
    final trimmed = pairingJson.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('Пустой пейринг LAN');
    }
    jsonDecode(trimmed);
    return trimmed;
  }

  /// Starts the LAN server with HMAC pairing auth (and optional TLS). Returns JSON
  /// `{addr, pairing}`. Default delegates to the legacy loopback-only server.
  Future<String> lanServerStartAuth({
    required int port,
    required rust.LanPlaybackState initial,
    String? pairingJson,
    bool bindLan = true,
    bool useTls = false,
  }) async {
    final addr = await lanServerStart(port: port, initial: initial);
    return jsonEncode({'addr': addr, 'pairing': pairingJson ?? ''});
  }

  String? lanServerPairing() => null;
  Future<rust.LanPlaybackState> lanClientGetStateAuth({
    required String addr,
    String? pairingJson,
  }) => lanClientGetState(addr: addr);
  Future<rust.LanPlaybackState> lanClientSetStateAuth({
    required String addr,
    required rust.LanPlaybackState state,
    String? pairingJson,
  }) => lanClientSetState(addr: addr, state: state);
  Future<rust.ClockSync> lanClientPingAuth({
    required String addr,
    String? pairingJson,
  }) => lanClientPing(addr: addr);

  /// Serialized YTM InnerTube/mirror diagnostics for the Diagnostics screen.
  String ytmDiagnosticsJson() => '{}';
  void resetYtmDiagnostics() {}

  // ---- 0.8.0: word-level lyrics, AI translation, Cast/DLNA, Discord RPC, MPD ----------------

  /// Parses TTML / YRC / LRC / plain lyrics into rich word-level lines JSON.
  String lyricsParseRich({required String text}) {
    final lines = <Map<String, dynamic>>[];
    var index = 0;
    for (final raw in text.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      final startMs = index * 2000;
      index++;
      lines.add({
        'start_ms': startMs,
        'end_ms': startMs + 2000,
        'text': line,
        'words': <Map<String, dynamic>>[],
      });
    }
    return jsonEncode({
      'format': 'plain',
      'lines': lines,
      'title': null,
      'artist': null,
    });
  }

  /// Shifts rich lyrics timestamps by [offsetMs] and returns lines JSON.
  String lyricsApplyOffset({required String richJson, required int offsetMs}) =>
      richJson;

  /// Returns the active rich-lyrics line index for [positionMs], or `-1` when none.
  int lyricsActiveLine({required String richJson, required int positionMs}) =>
      -1;

  /// Romanizes Cyrillic / kana / Chinese lyrics text.
  String lyricsRomanize({required String text}) => text;

  /// Loads a word-level lyrics sidecar (`.ttml`/`.yrc`/`.lrc`) next to a local audio file.
  String? lyricsLoadSidecar({required String audioPath}) => null;

  /// Opt-in AI translation through an OpenAI-compatible chat completions endpoint.
  Future<String> lyricsTranslateAi({
    required String text,
    required String targetLang,
    required String endpointUrl,
    required String apiKey,
    required String model,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => text;

  Future<String> castDiscover({int timeoutMs = 3000}) async => '[]';
  Future<String> castDeviceInfo({required String locationUrl}) async => '{}';
  Future<String> castMediaServerStart({int port = 0}) async =>
      throw StateError('Cast media server is unavailable');
  Future<String> castMediaServerAddFile({
    required String name,
    required String path,
  }) async => throw StateError('Cast media server is unavailable');
  Future<String> castMediaServerAddProxy({
    required String name,
    required String url,
  }) async => throw StateError('Cast media server is unavailable');
  Future<bool> castMediaServerStop() async => false;
  Future<String> castControl({
    required String locationUrl,
    required String action,
    String argsJson = '{}',
  }) async => throw StateError('Cast is unavailable');

  /// Lists DIAL applications for a device (`locationUrl` is its SSDP LOCATION).
  /// Returns a JSON array of application names.
  Future<String> castDialApps({required String locationUrl}) async => '[]';

  /// Launches a DIAL application, optionally with a text/plain launch payload.
  Future<String> castDialLaunch({
    required String locationUrl,
    required String app,
    String? payload,
  }) async => '{}';

  bool discordAvailable() => false;
  Future<void> discordConfigure({
    required String clientId,
    required bool enabled,
  }) async {}
  Future<void> discordUpdatePlayback({
    required String title,
    required String artist,
    required String album,
    required int positionMs,
    required int durationMs,
    String? artUrl,
    required bool paused,
  }) async {}
  Future<void> discordClearActivity() async {}
  Future<void> discordShutdown() async {}

  Future<String> mpdStart({int port = 6600}) async => '{"port":0}';
  bool mpdStop() => false;
  String mpdStatusJson() => '{"running":false,"port":0}';
  Future<void> mpdUpdateState({required String stateJson}) async {}
  String mpdPollCommands() => '[]';

  // ---- 0.8.0: read-only Clash API diagnostics ------------------------------------------------

  Future<String> vpnClashSnapshot() async =>
      throw StateError('VPN Clash API is unavailable');
  Future<String> vpnClashProxyDelay({
    required String proxyName,
    required String testUrl,
    int timeoutMs = 5000,
  }) async => '{}';

  // ---- 0.8.0: sandboxed JS plugins -----------------------------------------------------------

  void pluginsConfigure({
    required String dataDir,
    required String trustedKeysJson,
    required rust.VpnMode mode,
    int? socksPort,
  }) {}
  String pluginsList() => '[]';
  String pluginsInstallDir({required String path}) => '{}';
  Future<String> pluginsInstallRepository({
    required String indexUrl,
    required String pluginId,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => '{}';
  String pluginsSetEnabled({required String id, required bool enabled}) => '{}';
  void pluginsRemove({required String id}) {}
  Future<String> pluginsCall({
    required String id,
    required String operation,
    required String argsJson,
  }) async => '{}';

  // ---- Sprint 7: updater / endpoints ----------------------------------------------------------
  Future<rust.UpdateCheck> updaterCheck({
    required String repo,
    String? manifestUrl,
    required String currentVersion,
    required String platform,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.updaterCheck(
    repo: repo,
    manifestUrl: manifestUrl,
    currentVersion: currentVersion,
    platform: platform,
    mode: mode,
    socksPort: socksPort,
  );
  Future<rust.UpdateDownload> updaterDownload({
    required String url,
    required String expectedSha256,
    required String destPath,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.updaterDownload(
    url: url,
    expectedSha256: expectedSha256,
    destPath: destPath,
    mode: mode,
    socksPort: socksPort,
  );
  String updaterPrepareWindows({
    required String zipPath,
    required String installDir,
    required String scriptPath,
  }) => rust.updaterPrepareWindows(
    zipPath: zipPath,
    installDir: installDir,
    scriptPath: scriptPath,
  );
  void updaterLaunchWindowsScript({required String scriptPath}) =>
      rust.updaterLaunchWindowsScript(scriptPath: scriptPath);
  Future<rust.EndpointsUpdate> updaterRefreshEndpoints({
    String? url,
    required String destPath,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.updaterRefreshEndpoints(
    url: url,
    destPath: destPath,
    mode: mode,
    socksPort: socksPort,
  );
  rust.EndpointsUpdate endpointsReloadFile({required String path}) =>
      rust.endpointsReloadFile(path: path);
  String endpointsCurrentJson() => rust.endpointsCurrentJson();

  // ---- Sprint 5-7 follow-up tools -------------------------------------------------------------
  bool ffmpegAvailable() => rust.ffmpegAvailable();
  String? ffmpegPath() => rust.ffmpegPath();
  Future<rust.TrackFeatures> analyzeTrackFile({required String path}) async =>
      rust.analyzeTrackFile(path: path);
  Future<Float32List> spectrumFrame({
    required String path,
    required int positionMs,
    int windowMs = 120,
    int bands = 32,
  }) async => rust.spectrumFrame(
    path: path,
    positionMs: BigInt.from(positionMs),
    windowMs: windowMs,
    bands: bands,
  );

  /// Drops cached PCM used by the spectrum visualizer (called on memory pressure).
  void spectrumClearCache() {}
  Future<String> tagsReadJson({required String path}) async =>
      rust.tagsReadJson(path: path);
  Future<String> tagsWriteJson({
    required String path,
    required String tagsJson,
    String? coverPath,
  }) async =>
      rust.tagsWriteJson(path: path, tagsJson: tagsJson, coverPath: coverPath);
  String qrEncodeJson({required String text}) => rust.qrEncodeJson(text: text);
  String qrDecodeGray({
    required Uint8List gray,
    required int width,
    required int height,
  }) => rust.qrDecodeGray(gray: gray, width: width, height: height);
  Future<List<String>> lanDiscoverHosts({
    int timeoutMs = 1500,
    int port = 8765,
  }) => rust.lanDiscoverHosts(timeoutMs: BigInt.from(timeoutMs), port: port);
  Future<String> radioFpcalcJson({required String path}) async =>
      rust.radioFpcalcJson(path: path);

  /// Computes the built-in Chromaprint of mono 16-bit little-endian PCM [pcmLeBytes]
  /// recorded at [sampleRate] Hz. Returns JSON `{"fingerprint":"...","duration_s":N}`.
  Future<String> micFingerprintPcmJson({
    required Uint8List pcmLeBytes,
    required int sampleRate,
  }) async => '{}';

  Future<String> acoustidLookupJson({
    required String fingerprint,
    required int durationS,
    required String clientKey,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.acoustidLookupJson(
    fingerprint: fingerprint,
    durationS: durationS,
    clientKey: clientKey,
    mode: mode,
    socksPort: socksPort,
  );

  // ---- 0.5.0: tracker onboarding (Last.fm web auth, ListenBrainz token info, AcoustID user key) ----

  /// Requests a Last.fm temporary token via `auth.getToken` (signed GET in the Rust core).
  Future<String> lastfmAuthToken({
    required String apiKey,
    required String apiSecret,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.lastfmAuthToken(
    apiKey: apiKey,
    apiSecret: apiSecret,
    mode: mode,
    socksPort: socksPort,
  );

  /// Builds the Last.fm authorization URL for a token (same format as Rust `lastfm_auth_url`).
  String lastfmAuthUrl({required String apiKey, required String token}) {
    return Uri(
      scheme: 'https',
      host: 'www.last.fm',
      path: '/api/auth/',
      queryParameters: {'api_key': apiKey.trim(), 'token': token.trim()},
    ).toString();
  }

  /// Exchanges an approved token for a session key via `auth.getSession`.
  Future<({String sessionKey, String username})> lastfmAuthSession({
    required String apiKey,
    required String apiSecret,
    required String token,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    final raw = await rust.lastfmAuthSession(
      apiKey: apiKey,
      apiSecret: apiSecret,
      token: token,
      mode: mode,
      socksPort: socksPort,
    );
    final map = (jsonDecode(raw) as Map).cast<String, dynamic>();
    return (
      sessionKey: (map['key'] ?? '').toString(),
      username: (map['name'] ?? '').toString(),
    );
  }

  /// Validates a ListenBrainz user token with a single `validate-token` request.
  Future<({bool valid, String username, String? message})>
  listenbrainzValidateTokenInfo({
    required String token,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    final username = await listenbrainzValidateToken(
      token: token,
      mode: mode,
      socksPort: socksPort,
    );
    return (valid: true, username: username, message: 'Токен действителен');
  }

  /// AcoustID lookup that sends `user=<userKey>` when a personal user key is provided.
  ///
  /// An empty [userKey] keeps the legacy app-key-only behaviour.
  Future<String> acoustidLookupJsonWithUserKey({
    required String fingerprint,
    required int durationS,
    required String clientKey,
    required String userKey,
    required rust.VpnMode mode,
    int? socksPort,
  }) {
    if (userKey.trim().isEmpty) {
      return acoustidLookupJson(
        fingerprint: fingerprint,
        durationS: durationS,
        clientKey: clientKey,
        mode: mode,
        socksPort: socksPort,
      );
    }
    return rust.acoustidLookupJsonWithUserKey(
      fingerprint: fingerprint,
      durationS: durationS,
      clientKey: clientKey,
      userKey: userKey,
      mode: mode,
      socksPort: socksPort,
    );
  }

  // ---- Built-in full-track sources (Deezer ARL, Qobuz, Monochrome, JioSaavn) ---------------

  /// Pushes stored credentials/session/server list into the Rust source registry and
  /// returns the resulting status JSON.
  Future<String> sourcesConfigure({
    required String qobuzToken,
    required String qobuzEmail,
    required String qobuzAppId,
    required String qobuzAppSecret,
    required String monochromeSession,
    required String monochromeServersJson,
    required String deezerArl,
  }) async => '{}';

  /// Serialized status of all built-in sources (cascade order, login flags, relays count).
  String sourcesStatusJson() => '{}';

  /// Validates a Deezer ARL cookie and returns the account JSON (`name`, `offer`, ...).
  Future<String> deezerLogin({
    required String arl,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => '{}';

  /// Drops the active Deezer session and returns the updated status JSON.
  String deezerLogout() => '{}';

  /// Logs into Qobuz with email/password and returns credentials JSON
  /// `{token, email, app_id, app_secret}`.
  Future<String> qobuzLogin({
    required String email,
    required String password,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => '{}';

  /// Validates a Qobuz user token and returns credentials JSON
  /// `{token, email, app_id, app_secret}`.
  Future<String> qobuzLoginToken({
    required String token,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => '{}';

  /// Drops the active Qobuz session and returns the updated status JSON.
  String qobuzLogout() => '{}';

  /// Personalized Deezer Flow tracks for logged-in accounts.
  Future<List<rust.CanonicalTrack>> deezerFlowTracks({
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => const [];

  /// Charts shelf tracks (Deezer charts with catalog fallback).
  Future<List<rust.CanonicalTrack>> catalogCharts({
    required rust.VpnMode mode,
    int? socksPort,
  }) async => const [];

  // ---- 1.0.0: extended Deezer, accounts, charts, RSS, service import -----------------------

  Future<String> deezerFlowTunersJson({
    required rust.VpnMode mode,
    int? socksPort,
  }) async => '[]';

  Future<List<rust.CanonicalTrack>> deezerFlowTracksWithTuner({
    required int limit,
    String? tuner,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => const [];

  Future<List<rust.CanonicalTrack>> deezerFetchFavorites({
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => const [];

  Future<String> deezerFetchPlaylistsJson({
    required rust.VpnMode mode,
    int? socksPort,
  }) async => '[]';

  Future<List<rust.CanonicalTrack>> deezerFetchPlaylistTracks({
    required String playlistId,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => const [];

  Future<void> deezerSetFavorite({
    required String trackId,
    required bool liked,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {}

  Future<String> deezerCreatePlaylist({
    required String title,
    required List<String> trackIds,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => '';

  Future<void> deezerAddToPlaylist({
    required String playlistId,
    required List<String> trackIds,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {}

  Future<void> deezerRemoveFromPlaylist({
    required String playlistId,
    required List<String> trackIds,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {}

  Future<void> deezerLogListen({
    required String trackId,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {}

  Future<String> accountsConfigure({
    required String spotifySpDc,
    required String spotifySpKey,
    required String youtubeCookie,
  }) async => '{}';

  String accountsStatusJson() => '{}';

  Future<String> spotifyLogin({
    required String spDc,
    required String spKey,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => '{}';

  String spotifyLogout() => '{}';

  Future<String> spotifyProfile({
    required rust.VpnMode mode,
    int? socksPort,
  }) async => '{}';

  Future<List<rust.CanonicalTrack>> spotifySavedTracks({
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => const [];

  Future<String> spotifyPlaylistsJson({
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => '[]';

  Future<List<rust.CanonicalTrack>> spotifyPlaylistTracks({
    required String playlistId,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => const [];

  Future<List<rust.CanonicalTrack>> spotifyRecommendations({
    required List<String> seedTracks,
    required List<String> seedArtists,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => const [];

  Future<String?> spotifyCanvasUrl({
    required String trackId,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => null;

  Future<String?> spotifyLyricsJson({
    required String trackId,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => null;

  Future<void> spotifySetSaved({
    required String trackId,
    required bool saved,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {}

  Future<String> youtubeLogin({
    required String cookie,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => '{}';

  String youtubeLogout() => '{}';

  Future<String> youtubeProfile({
    required rust.VpnMode mode,
    int? socksPort,
  }) async => '{}';

  Future<List<rust.CanonicalTrack>> youtubeLikedSongs({
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => const [];

  Future<String> youtubePlaylistsJson({
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => '[]';

  Future<List<rust.CanonicalTrack>> youtubePlaylistTracks({
    required String playlistId,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => const [];

  Future<List<rust.CanonicalTrack>> youtubeHistory({
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => const [];

  Future<void> youtubeSetLiked({
    required String videoId,
    required bool liked,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {}

  Future<List<rust.CanonicalTrack>> catalogChartsProvider({
    required String provider,
    String? country,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => const [];

  Future<List<rust.CanonicalTrack>> youtubeRssFetch({
    required String input,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => const [];

  Future<rust.ServicePlaylistImport> importServicePlaylist({
    required String input,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) async => const rust.ServicePlaylistImport(
    service: '',
    kind: '',
    id: '',
    name: '',
    tracks: [],
  );

  String? detectServiceLinkJson({required String input}) => null;
}

/// Production implementation backed by the Rust core (`core_api`).
class NativeCoreBridge extends CoreBridge {
  @override
  Future<rust.DownloadOutcome> downloadTrackCancellable({
    required rust.DownloadRequest request,
    required rust.VpnMode mode,
    int? socksPort,
    required String cancelKey,
  }) => rust.downloadTrackCancellable(
    request: request,
    mode: mode,
    socksPort: socksPort,
    cancelKey: cancelKey,
  );

  @override
  void downloadCancel({required String cancelKey}) =>
      rust.downloadCancel(cancelKey: cancelKey);

  @override
  bool downloadIsActive({required String cancelKey}) =>
      rust.downloadIsActive(cancelKey: cancelKey);

  @override
  Future<String> initCrashGuard(String logDir) =>
      rust.initCrashGuard(logDir: logDir);

  @override
  Future<List<String>> listCrashLogs(String logDir) =>
      rust.listCrashLogs(logDir: logDir);

  @override
  Future<String> readCrashLog(String logDir, String fileName) =>
      rust.readCrashLog(logDir: logDir, fileName: fileName);

  @override
  String coreVersion() => rust.coreVersion();

  @override
  rust.RouteDecision classifyRoute(String hostOrUrl, rust.VpnMode mode) =>
      rust.classifyRoute(hostOrUrl: hostOrUrl, mode: mode);

  @override
  Future<rust.LocalScanReport> scanLocalLibrary(String root) =>
      rust.scanLocalLibrary(root: root);

  @override
  Future<List<rust.CanonicalTrack>> ytmSearch({
    required String query,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.ytmSearch(
    query: query,
    limit: limit,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  Future<rust.AudioStreamResult> ytmResolve({
    required String videoId,
    required rust.VpnMode mode,
    int? socksPort,
    int? maxBitrateKbps,
  }) => rust.ytmResolve(
    videoId: videoId,
    mode: mode,
    socksPort: socksPort,
    maxBitrateKbps: maxBitrateKbps,
  );

  @override
  String? vpnResolveBinary() => rust.vpnResolveBinary();

  @override
  Future<rust.VpnStatus> vpnInitialize({String? binaryPath}) =>
      rust.vpnInitialize(binaryPath: binaryPath);

  @override
  void vpnSetTempDir(String? path) => rust.vpnSetTempDir(path: path);

  @override
  Future<rust.VpnStatus> vpnStart({
    required rust.VpnMode mode,
    required int port,
    String? nodePayload,
  }) => rust.vpnStart(mode: mode, port: port, nodePayload: nodePayload);

  @override
  Future<rust.VpnStatus> vpnStop() => rust.vpnStop();

  @override
  rust.VpnStatus vpnStatus() => rust.vpnStatus();

  @override
  Future<List<rust.VpnNodeSummary>> vpnSetNodes(String payload) =>
      rust.vpnSetNodes(payload: payload);

  @override
  List<rust.VpnNodeSummary> vpnNodes() => rust.vpnNodes();

  @override
  Future<List<rust.VpnNodeSummary>> vpnRefreshNodes(String subscriptionUrl) =>
      rust.vpnRefreshNodes(subscriptionUrl: subscriptionUrl);

  @override
  Future<String> vpnFetchSubscription(String subscriptionUrl) =>
      rust.vpnFetchSubscription(subscriptionUrl: subscriptionUrl);

  @override
  Future<rust.VpnNodeSummary?> vpnSelectFastestNode() =>
      rust.vpnSelectFastestNode();

  @override
  void vpnValidateConfig(String jsonConfig) =>
      rust.vpnValidateConfig(jsonConfig: jsonConfig);

  @override
  Future<({bool valid, String username, String? message})>
  listenbrainzValidateTokenInfo({
    required String token,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    final raw = await rust.listenbrainzValidateTokenInfo(
      token: token,
      mode: mode,
      socksPort: socksPort,
    );
    final map = (jsonDecode(raw) as Map).cast<String, dynamic>();
    return (
      valid: map['valid'] == true,
      username: (map['user_name'] ?? '').toString(),
      message: map['message']?.toString(),
    );
  }

  @override
  Future<void> syncRegisterTls({
    required String serverUrl,
    required String username,
    required String password,
    String? tlsMode,
    String? tlsPinSha256,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.syncRegisterTls(
    serverUrl: serverUrl,
    username: username,
    password: password,
    tlsMode: tlsMode,
    tlsPinSha256: tlsPinSha256,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  Future<rust.SyncSession> syncLoginTls({
    required String serverUrl,
    required String username,
    required String password,
    String? tlsMode,
    String? tlsPinSha256,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.syncLoginTls(
    serverUrl: serverUrl,
    username: username,
    password: password,
    tlsMode: tlsMode,
    tlsPinSha256: tlsPinSha256,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  Future<void> syncPushTls({
    required rust.SyncSession session,
    required rust.EncryptedSnapshot snapshot,
    String? tlsMode,
    String? tlsPinSha256,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.syncPushTls(
    session: session,
    snapshot: snapshot,
    tlsMode: tlsMode,
    tlsPinSha256: tlsPinSha256,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  Future<rust.EncryptedSnapshot?> syncPullTls({
    required rust.SyncSession session,
    String? tlsMode,
    String? tlsPinSha256,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.syncPullTls(
    session: session,
    tlsMode: tlsMode,
    tlsPinSha256: tlsPinSha256,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  Future<void> syncLogoutTls({
    required rust.SyncSession session,
    String? tlsMode,
    String? tlsPinSha256,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.syncLogoutTls(
    session: session,
    tlsMode: tlsMode,
    tlsPinSha256: tlsPinSha256,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  Future<String> syncProbeTls({
    required String serverUrl,
    String? tlsMode,
    String? tlsPinSha256,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.syncProbeTls(
    serverUrl: serverUrl,
    tlsMode: tlsMode,
    tlsPinSha256: tlsPinSha256,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  String lanPairingGenerate() => rust.lanPairingGenerate();

  @override
  String lanPairingParse({required String pairingJson}) =>
      rust.lanPairingParse(pairingJson: pairingJson);

  @override
  Future<String> lanServerStartAuth({
    required int port,
    required rust.LanPlaybackState initial,
    String? pairingJson,
    bool bindLan = true,
    bool useTls = false,
  }) => rust.lanServerStartAuthenticated(
    port: port,
    initial: initial,
    pairingJson: pairingJson,
    bindLan: bindLan,
    useTls: useTls,
  );

  @override
  String? lanServerPairing() => rust.lanServerPairing();

  @override
  Future<rust.LanPlaybackState> lanClientGetStateAuth({
    required String addr,
    String? pairingJson,
  }) {
    final pairing = (pairingJson ?? '').trim();
    if (pairing.isEmpty) return rust.lanClientGetState(addr: addr);
    return rust.lanClientGetStateAuth(addr: addr, pairingJson: pairing);
  }

  @override
  Future<rust.LanPlaybackState> lanClientSetStateAuth({
    required String addr,
    required rust.LanPlaybackState state,
    String? pairingJson,
  }) {
    final pairing = (pairingJson ?? '').trim();
    if (pairing.isEmpty) {
      return rust.lanClientSetState(addr: addr, state: state);
    }
    return rust.lanClientSetStateAuth(
      addr: addr,
      state: state,
      pairingJson: pairing,
    );
  }

  @override
  Future<rust.ClockSync> lanClientPingAuth({
    required String addr,
    String? pairingJson,
  }) {
    final pairing = (pairingJson ?? '').trim();
    if (pairing.isEmpty) return rust.lanClientPing(addr: addr);
    return rust.lanClientPingAuth(addr: addr, pairingJson: pairing);
  }

  @override
  String ytmDiagnosticsJson() => rust.ytmDiagnosticsJson();

  @override
  void resetYtmDiagnostics() => rust.resetYtmDiagnostics();

  @override
  void spectrumClearCache() => rust.spectrumClearCache();

  @override
  String lyricsParseRich({required String text}) =>
      rust.lyricsParseRich(text: text);

  @override
  String lyricsApplyOffset({required String richJson, required int offsetMs}) =>
      rust.lyricsApplyOffset(richJson: richJson, offsetMs: offsetMs);

  @override
  int lyricsActiveLine({required String richJson, required int positionMs}) =>
      rust.lyricsActiveLine(
        richJson: richJson,
        positionMs: BigInt.from(positionMs),
      );

  @override
  String lyricsRomanize({required String text}) =>
      rust.lyricsRomanize(text: text);

  @override
  String? lyricsLoadSidecar({required String audioPath}) =>
      rust.lyricsLoadSidecar(audioPath: audioPath);

  @override
  Future<String> lyricsTranslateAi({
    required String text,
    required String targetLang,
    required String endpointUrl,
    required String apiKey,
    required String model,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.lyricsTranslateAi(
    text: text,
    targetLang: targetLang,
    endpointUrl: endpointUrl,
    apiKey: apiKey,
    model: model,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  Future<String> castDiscover({int timeoutMs = 3000}) =>
      rust.castDiscover(timeoutMs: BigInt.from(timeoutMs));

  @override
  Future<String> castDeviceInfo({required String locationUrl}) =>
      rust.castDeviceInfo(locationUrl: locationUrl);

  @override
  Future<String> castMediaServerStart({int port = 0}) =>
      rust.castMediaServerStart(port: port);

  @override
  Future<String> castMediaServerAddFile({
    required String name,
    required String path,
  }) => rust.castMediaServerAddFile(name: name, path: path);

  @override
  Future<String> castMediaServerAddProxy({
    required String name,
    required String url,
  }) => rust.castMediaServerAddProxy(name: name, url: url);

  @override
  Future<bool> castMediaServerStop() => rust.castMediaServerStop();

  @override
  Future<String> castControl({
    required String locationUrl,
    required String action,
    String argsJson = '{}',
  }) => rust.castControl(
    locationUrl: locationUrl,
    action: action,
    argsJson: argsJson,
  );

  @override
  Future<String> castDialApps({required String locationUrl}) =>
      rust.castDialApps(locationUrl: locationUrl);

  @override
  Future<String> castDialLaunch({
    required String locationUrl,
    required String app,
    String? payload,
  }) =>
      rust.castDialLaunch(locationUrl: locationUrl, app: app, payload: payload);

  @override
  bool discordAvailable() => rust.discordAvailable();

  @override
  Future<void> discordConfigure({
    required String clientId,
    required bool enabled,
  }) => rust.discordConfigure(clientId: clientId, enabled: enabled);

  @override
  Future<void> discordUpdatePlayback({
    required String title,
    required String artist,
    required String album,
    required int positionMs,
    required int durationMs,
    String? artUrl,
    required bool paused,
  }) => rust.discordUpdatePlayback(
    title: title,
    artist: artist,
    album: album,
    positionMs: BigInt.from(positionMs),
    durationMs: BigInt.from(durationMs),
    artUrl: artUrl,
    paused: paused,
  );

  @override
  Future<void> discordClearActivity() => rust.discordClearActivity();

  @override
  Future<void> discordShutdown() => rust.discordShutdown();

  @override
  Future<String> mpdStart({int port = 6600}) => rust.mpdStart(port: port);

  @override
  bool mpdStop() => rust.mpdStop();

  @override
  String mpdStatusJson() => rust.mpdStatusJson();

  @override
  Future<void> mpdUpdateState({required String stateJson}) =>
      rust.mpdUpdateState(stateJson: stateJson);

  @override
  String mpdPollCommands() => rust.mpdPollCommands();

  @override
  Future<String> vpnClashSnapshot() => rust.vpnClashSnapshot();

  @override
  Future<String> vpnClashProxyDelay({
    required String proxyName,
    required String testUrl,
    int timeoutMs = 5000,
  }) => rust.vpnClashProxyDelay(
    proxyName: proxyName,
    testUrl: testUrl,
    timeoutMs: BigInt.from(timeoutMs),
  );

  @override
  void pluginsConfigure({
    required String dataDir,
    required String trustedKeysJson,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.pluginsConfigure(
    dataDir: dataDir,
    trustedKeysJson: trustedKeysJson,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  String pluginsList() => rust.pluginsList();

  @override
  String pluginsInstallDir({required String path}) =>
      rust.pluginsInstallDir(path: path);

  @override
  Future<String> pluginsInstallRepository({
    required String indexUrl,
    required String pluginId,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.pluginsInstallRepository(
    indexUrl: indexUrl,
    pluginId: pluginId,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  String pluginsSetEnabled({required String id, required bool enabled}) =>
      rust.pluginsSetEnabled(id: id, enabled: enabled);

  @override
  void pluginsRemove({required String id}) => rust.pluginsRemove(id: id);

  @override
  Future<String> pluginsCall({
    required String id,
    required String operation,
    required String argsJson,
  }) => rust.pluginsCall(id: id, operation: operation, argsJson: argsJson);

  // ---- Built-in full-track sources (Deezer ARL, Qobuz, Monochrome, JioSaavn) ---------------

  @override
  Future<String> sourcesConfigure({
    required String qobuzToken,
    required String qobuzEmail,
    required String qobuzAppId,
    required String qobuzAppSecret,
    required String monochromeSession,
    required String monochromeServersJson,
    required String deezerArl,
  }) => rust.sourcesConfigure(
    qobuzToken: qobuzToken,
    qobuzEmail: qobuzEmail,
    qobuzAppId: qobuzAppId,
    qobuzAppSecret: qobuzAppSecret,
    monochromeSession: monochromeSession,
    monochromeServersJson: monochromeServersJson,
    deezerArl: deezerArl,
  );

  @override
  String sourcesStatusJson() => rust.sourcesStatusJson();

  @override
  Future<String> deezerLogin({
    required String arl,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.deezerLogin(arl: arl, mode: mode, socksPort: socksPort);

  @override
  String deezerLogout() => rust.deezerLogout();

  @override
  Future<String> qobuzLogin({
    required String email,
    required String password,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.qobuzLogin(
    email: email,
    password: password,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  Future<String> qobuzLoginToken({
    required String token,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.qobuzLoginToken(token: token, mode: mode, socksPort: socksPort);

  @override
  String qobuzLogout() => rust.qobuzLogout();

  @override
  Future<List<rust.CanonicalTrack>> deezerFlowTracks({
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.deezerFlowTracks(limit: limit, mode: mode, socksPort: socksPort);

  @override
  Future<List<rust.CanonicalTrack>> catalogCharts({
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.catalogCharts(mode: mode, socksPort: socksPort);

  @override
  Future<String> deezerFlowTunersJson({
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.deezerFlowTunersJson(mode: mode, socksPort: socksPort);

  @override
  Future<List<rust.CanonicalTrack>> deezerFlowTracksWithTuner({
    required int limit,
    String? tuner,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.deezerFlowTracksWithTuner(
    limit: limit,
    tuner: tuner,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  Future<List<rust.CanonicalTrack>> deezerFetchFavorites({
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) =>
      rust.deezerFetchFavorites(limit: limit, mode: mode, socksPort: socksPort);

  @override
  Future<String> deezerFetchPlaylistsJson({
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.deezerFetchPlaylistsJson(mode: mode, socksPort: socksPort);

  @override
  Future<List<rust.CanonicalTrack>> deezerFetchPlaylistTracks({
    required String playlistId,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.deezerFetchPlaylistTracks(
    playlistId: playlistId,
    limit: limit,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  Future<void> deezerSetFavorite({
    required String trackId,
    required bool liked,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.deezerSetFavorite(
    trackId: trackId,
    liked: liked,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  Future<String> deezerCreatePlaylist({
    required String title,
    required List<String> trackIds,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.deezerCreatePlaylist(
    title: title,
    trackIds: trackIds,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  Future<void> deezerAddToPlaylist({
    required String playlistId,
    required List<String> trackIds,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.deezerAddToPlaylist(
    playlistId: playlistId,
    trackIds: trackIds,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  Future<void> deezerRemoveFromPlaylist({
    required String playlistId,
    required List<String> trackIds,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.deezerRemoveFromPlaylist(
    playlistId: playlistId,
    trackIds: trackIds,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  Future<void> deezerLogListen({
    required String trackId,
    required rust.VpnMode mode,
    int? socksPort,
  }) =>
      rust.deezerLogListen(trackId: trackId, mode: mode, socksPort: socksPort);

  @override
  Future<String> accountsConfigure({
    required String spotifySpDc,
    required String spotifySpKey,
    required String youtubeCookie,
  }) => rust.accountsConfigure(
    spotifySpDc: spotifySpDc,
    spotifySpKey: spotifySpKey,
    youtubeCookie: youtubeCookie,
  );

  @override
  String accountsStatusJson() => rust.accountsStatusJson();

  @override
  Future<String> spotifyLogin({
    required String spDc,
    required String spKey,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.spotifyLogin(
    spDc: spDc,
    spKey: spKey,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  String spotifyLogout() => rust.spotifyLogout();

  @override
  Future<String> spotifyProfile({required rust.VpnMode mode, int? socksPort}) =>
      rust.spotifyProfile(mode: mode, socksPort: socksPort);

  @override
  Future<List<rust.CanonicalTrack>> spotifySavedTracks({
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.spotifySavedTracks(limit: limit, mode: mode, socksPort: socksPort);

  @override
  Future<String> spotifyPlaylistsJson({
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) =>
      rust.spotifyPlaylistsJson(limit: limit, mode: mode, socksPort: socksPort);

  @override
  Future<List<rust.CanonicalTrack>> spotifyPlaylistTracks({
    required String playlistId,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.spotifyPlaylistTracks(
    playlistId: playlistId,
    limit: limit,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  Future<List<rust.CanonicalTrack>> spotifyRecommendations({
    required List<String> seedTracks,
    required List<String> seedArtists,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.spotifyRecommendations(
    seedTracks: seedTracks,
    seedArtists: seedArtists,
    limit: limit,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  Future<String?> spotifyCanvasUrl({
    required String trackId,
    required rust.VpnMode mode,
    int? socksPort,
  }) =>
      rust.spotifyCanvasUrl(trackId: trackId, mode: mode, socksPort: socksPort);

  @override
  Future<String?> spotifyLyricsJson({
    required String trackId,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.spotifyLyricsJson(
    trackId: trackId,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  Future<void> spotifySetSaved({
    required String trackId,
    required bool saved,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.spotifySetSaved(
    trackId: trackId,
    saved: saved,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  Future<String> youtubeLogin({
    required String cookie,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.youtubeLogin(cookie: cookie, mode: mode, socksPort: socksPort);

  @override
  String youtubeLogout() => rust.youtubeLogout();

  @override
  Future<String> youtubeProfile({required rust.VpnMode mode, int? socksPort}) =>
      rust.youtubeProfile(mode: mode, socksPort: socksPort);

  @override
  Future<List<rust.CanonicalTrack>> youtubeLikedSongs({
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.youtubeLikedSongs(limit: limit, mode: mode, socksPort: socksPort);

  @override
  Future<String> youtubePlaylistsJson({
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) =>
      rust.youtubePlaylistsJson(limit: limit, mode: mode, socksPort: socksPort);

  @override
  Future<List<rust.CanonicalTrack>> youtubePlaylistTracks({
    required String playlistId,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.youtubePlaylistTracks(
    playlistId: playlistId,
    limit: limit,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  Future<List<rust.CanonicalTrack>> youtubeHistory({
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.youtubeHistory(limit: limit, mode: mode, socksPort: socksPort);

  @override
  Future<void> youtubeSetLiked({
    required String videoId,
    required bool liked,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.youtubeSetLiked(
    videoId: videoId,
    liked: liked,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  Future<List<rust.CanonicalTrack>> catalogChartsProvider({
    required String provider,
    String? country,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.catalogChartsProvider(
    provider: provider,
    country: country,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  Future<List<rust.CanonicalTrack>> youtubeRssFetch({
    required String input,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.youtubeRssFetch(
    input: input,
    limit: limit,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  Future<rust.ServicePlaylistImport> importServicePlaylist({
    required String input,
    required int limit,
    required rust.VpnMode mode,
    int? socksPort,
  }) => rust.importServicePlaylist(
    input: input,
    limit: limit,
    mode: mode,
    socksPort: socksPort,
  );

  @override
  String? detectServiceLinkJson({required String input}) =>
      rust.detectServiceLinkJson(input: input);

  @override
  Future<String> micFingerprintPcmJson({
    required Uint8List pcmLeBytes,
    required int sampleRate,
  }) => rust.micFingerprintPcmJson(
    pcmLeBytes: pcmLeBytes,
    sampleRate: sampleRate,
  );
}

/// Default provider; `main()` wires the initialized Rust bridge, tests override with a fake.
final coreBridgeProvider = Provider<CoreBridge>((ref) => NativeCoreBridge());
