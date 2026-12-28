import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/core_bridge.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/providers.dart';
import '../../src/rust/api.dart' as rust;
import '../vpn/vpn_controller.dart';

class ToolsState {
  const ToolsState({
    this.lyricsBundle,
    this.lyricsResults = const [],
    this.lyricsText = const [],
    this.chordSheet,
    this.importParsed,
    this.importReport,
    this.deepLink,
    this.busy = false,
    this.error,
    this.info,
  });

  final rust.LyricsBundle? lyricsBundle;
  final List<rust.CanonicalTrack> lyricsResults;
  final List<rust.LyricsLine> lyricsText;
  final rust.ChordSheet? chordSheet;
  final rust.ImportParseResult? importParsed;
  final rust.ImportReport? importReport;
  final rust.DeepLinkInfo? deepLink;
  final bool busy;
  final String? error;
  final String? info;

  ToolsState copyWith({
    rust.LyricsBundle? lyricsBundle,
    List<rust.CanonicalTrack>? lyricsResults,
    List<rust.LyricsLine>? lyricsText,
    rust.ChordSheet? chordSheet,
    rust.ImportParseResult? importParsed,
    rust.ImportReport? importReport,
    rust.DeepLinkInfo? deepLink,
    bool? busy,
    String? error,
    String? info,
  }) => ToolsState(
    lyricsBundle: lyricsBundle ?? this.lyricsBundle,
    lyricsResults: lyricsResults ?? this.lyricsResults,
    lyricsText: lyricsText ?? this.lyricsText,
    chordSheet: chordSheet ?? this.chordSheet,
    importParsed: importParsed ?? this.importParsed,
    importReport: importReport ?? this.importReport,
    deepLink: deepLink ?? this.deepLink,
    busy: busy ?? this.busy,
    error: error,
    info: info ?? this.info,
  );
}

class ToolsController extends Notifier<ToolsState> {
  late CoreBridge _bridge;

  @override
  ToolsState build() {
    _bridge = ref.watch(coreBridgeProvider);
    return const ToolsState();
  }

  (rust.VpnMode, int?) _route() {
    final vpn = ref.read(vpnControllerProvider);
    final proxyPort = vpn.isRunning ? vpn.status.proxyPort : null;
    return (
      proxyPort == null ? rust.VpnMode.directOnly : rust.VpnMode.auto,
      proxyPort,
    );
  }

  static String trackKey(rust.CanonicalTrack track) {
    final artist = track.artists.isEmpty ? 'unknown' : track.artists.first;
    return '${artist.toLowerCase()}|${track.title.toLowerCase()}';
  }

  Future<void> searchLyrics(String query) async {
    if (query.trim().isEmpty) return;
    state = state.copyWith(busy: true, info: null);
    try {
      final (mode, proxyPort) = _route();
      final results = await _bridge.lyricsSearch(
        query: query.trim(),
        limit: 10,
        mode: mode,
        socksPort: proxyPort,
      );
      state = state.copyWith(lyricsResults: results, busy: false);
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Поиск текстов: $error');
    }
  }

  Future<void> fetchLyrics(
    rust.CanonicalTrack track, {
    String? translateTo,
  }) async {
    state = state.copyWith(busy: true, info: null);
    final key = trackKey(track);
    final db = ref.read(appDatabaseProvider);
    try {
      final cached = await db.loadLyricsCache(key, translateTo: translateTo);
      if (cached != null) {
        state = state.copyWith(
          lyricsBundle: cached,
          busy: false,
          info: 'Из кэша',
        );
        return;
      }
      final (mode, proxyPort) = _route();
      final bundle = await _bridge.lyricsFetch(
        track: track,
        translateTo: translateTo,
        mode: mode,
        socksPort: proxyPort,
      );
      final lyrics = bundle.lyrics;
      if (lyrics != null) {
        await db.saveLyricsCache(
          trackKey: key,
          trackId: track.id,
          title: track.title,
          artist: track.artists.isEmpty ? '' : track.artists.join(', '),
          payload: lyrics,
        );
      }
      final translation = bundle.translation;
      if (translation != null && translateTo != null) {
        await db.saveLyricsTranslation(
          trackKey: key,
          targetLanguage: translateTo,
          provider: translation.provider,
          lines: translation.synced,
        );
      }
      state = state.copyWith(
        lyricsBundle: bundle,
        busy: false,
        info: lyrics == null
            ? 'Текст не найден'
            : 'Провайдер: ${lyrics.provider}',
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Тексты: $error');
    }
  }

  void parseLrc(String text) {
    try {
      final lines = _bridge.lyricsParseLrc(text: text);
      state = state.copyWith(lyricsText: lines, error: null);
    } catch (error) {
      state = state.copyWith(error: 'LRC: $error');
    }
  }

  Future<void> fetchChords(String query) async {
    if (query.trim().isEmpty) return;
    state = state.copyWith(busy: true, info: null);
    final key = query.trim().toLowerCase();
    final db = ref.read(appDatabaseProvider);
    try {
      final (mode, proxyPort) = _route();
      final sheet = await _bridge.chordsFetchAmdm(
        query: query.trim(),
        mode: mode,
        socksPort: proxyPort,
      );
      await db.saveChordCache(
        trackKey: key,
        title: sheet.title,
        artist: sheet.artist,
        originalKey: sheet.originalKey,
        content: sheet.content,
        format: sheet.format,
        source: sheet.source,
      );
      state = state.copyWith(
        chordSheet: sheet,
        busy: false,
        info: 'Аккорды: ${sheet.source}',
      );
    } catch (error) {
      final cached = await db.getChordCache(key);
      if (cached != null) {
        state = state.copyWith(
          chordSheet: rust.ChordSheet(
            title: cached.title,
            artist: cached.artist,
            originalKey: cached.originalKey,
            content: cached.content,
            format: cached.format,
            source: cached.source,
            diagrams: const [],
          ),
          busy: false,
          info: 'Из кэша (сеть недоступна: $error)',
        );
        return;
      }
      state = state.copyWith(busy: false, error: 'Аккорды: $error');
    }
  }

  void parseChords(String input, {String source = 'manual'}) {
    try {
      final sheet = _bridge.chordsParse(input: input, source: source);
      state = state.copyWith(chordSheet: sheet, error: null, info: 'Разобрано');
    } catch (error) {
      state = state.copyWith(error: 'Разбор аккордов: $error');
    }
  }

  void transposeChords(int semitones) {
    final sheet = state.chordSheet;
    if (sheet == null) return;
    try {
      final next = _bridge.chordsTranspose(sheet: sheet, semitones: semitones);
      state = state.copyWith(chordSheet: next, info: 'Транспонировано');
    } catch (error) {
      state = state.copyWith(error: 'Транспонирование: $error');
    }
  }

  void parseImport(String input, {String? sourceHint}) {
    try {
      final parsed = _bridge.importParse(input: input, sourceHint: sourceHint);
      state = state.copyWith(importParsed: parsed, error: null, info: null);
    } catch (error) {
      state = state.copyWith(error: 'Импорт: $error');
    }
  }

  Future<void> resolveDeepLink(String url) async {
    state = state.copyWith(busy: true, info: null);
    try {
      final info = _bridge.deepLinkParse(url: url.trim());
      if (info == null) {
        state = state.copyWith(
          busy: false,
          error: 'Ссылка не распознана (поддерживаются YouTube/YTM, Deezer, Spotify, Apple Music, SoundCloud, Bandcamp, Яндекс.Музыка)',
        );
        return;
      }
      final (mode, proxyPort) = _route();
      final parsed = await _bridge.importResolveDeepLink(
        url: url.trim(),
        mode: mode,
        socksPort: proxyPort,
      );
      state = state.copyWith(
        deepLink: info,
        importParsed: parsed,
        busy: false,
        info: '${info.service}/${info.kind}: ${parsed.entries.length} записей',
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Deep link: $error');
    }
  }

  Future<void> matchImport({int limit = 10}) async {
    final parsed = state.importParsed;
    if (parsed == null) return;
    state = state.copyWith(busy: true, info: null);
    try {
      final (mode, proxyPort) = _route();
      final report = await _bridge.importMatchEntries(
        parsed: parsed,
        mode: mode,
        socksPort: proxyPort,
        limit: limit,
      );
      try {
        final db = ref.read(appDatabaseProvider);
        await db.saveImportJob(
          source: report.source,
          input: jsonEncode({
            'playlist': report.playlistName,
            'total': report.total,
          }),
          status: 'matched',
          total: report.total,
          matched: report.matched,
          reportJson: jsonEncode({
            'matched': report.matched,
            'total': report.total,
            'errors': report.sourceErrors,
          }),
        );
      } catch (_) {}
      state = state.copyWith(
        importReport: report,
        busy: false,
        info: 'Сопоставлено ${report.matched} из ${report.total}',
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Сопоставление: $error');
    }
  }
}

final toolsControllerProvider = NotifierProvider<ToolsController, ToolsState>(
  ToolsController.new,
);
