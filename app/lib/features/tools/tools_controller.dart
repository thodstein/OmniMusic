import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../core/core_bridge.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/providers.dart';
import '../../src/rust/api.dart' as rust;
import '../trackers/tracker_controller.dart';
import '../vpn/vpn_controller.dart';

class ToolsState {
  const ToolsState({
    this.lyricsBundle,
    this.lyricsResults = const [],
    this.lyricsText = const [],
    this.chordSheet,
    this.importParsed,
    this.importReport,
    this.importPlaylistId,
    this.deepLink,
    this.chapters = const [],
    this.tagPath,
    this.tagSnapshot,
    this.playlists = const [],
    this.similarTracks = const [],
    this.exportedText,
    this.exportedPath,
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
  final String? importPlaylistId;
  final rust.DeepLinkInfo? deepLink;
  final List<DbChapter> chapters;
  final String? tagPath;
  final Map<String, dynamic>? tagSnapshot;
  final List<DbPlaylist> playlists;
  final List<rust.CanonicalTrack> similarTracks;
  final String? exportedText;
  final String? exportedPath;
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
    String? importPlaylistId,
    bool clearImportPlaylist = false,
    rust.DeepLinkInfo? deepLink,
    List<DbChapter>? chapters,
    String? tagPath,
    Map<String, dynamic>? tagSnapshot,
    bool clearTagSnapshot = false,
    List<DbPlaylist>? playlists,
    List<rust.CanonicalTrack>? similarTracks,
    String? exportedText,
    String? exportedPath,
    bool clearExport = false,
    bool? busy,
    String? error,
    String? info,
    bool clearMessages = false,
  }) => ToolsState(
    lyricsBundle: lyricsBundle ?? this.lyricsBundle,
    lyricsResults: lyricsResults ?? this.lyricsResults,
    lyricsText: lyricsText ?? this.lyricsText,
    chordSheet: chordSheet ?? this.chordSheet,
    importParsed: importParsed ?? this.importParsed,
    importReport: importReport ?? this.importReport,
    importPlaylistId: clearImportPlaylist
        ? null
        : (importPlaylistId ?? this.importPlaylistId),
    deepLink: deepLink ?? this.deepLink,
    chapters: chapters ?? this.chapters,
    tagPath: tagPath ?? this.tagPath,
    tagSnapshot: clearTagSnapshot ? null : (tagSnapshot ?? this.tagSnapshot),
    playlists: playlists ?? this.playlists,
    similarTracks: similarTracks ?? this.similarTracks,
    exportedText: clearExport ? null : (exportedText ?? this.exportedText),
    exportedPath: clearExport ? null : (exportedPath ?? this.exportedPath),
    busy: busy ?? this.busy,
    error: clearMessages ? null : error,
    info: clearMessages ? null : (info ?? this.info),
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

  Future<void> findSimilarTracks(String artist, String title) async {
    if (artist.trim().isEmpty || title.trim().isEmpty) {
      state = state.copyWith(error: 'Укажите исполнителя и трек для Last.fm');
      return;
    }
    state = state.copyWith(
      busy: true,
      clearMessages: true,
      similarTracks: const [],
    );
    try {
      final tracks = await ref
          .read(trackerControllerProvider.notifier)
          .similarTracks(artist.trim(), title.trim(), limit: 15);
      state = state.copyWith(
        busy: false,
        similarTracks: tracks,
        info: 'Похожих треков: ${tracks.length}',
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Last.fm similar: $error');
    }
  }

  Future<void> loveTrack(String artist, String title) async {
    if (artist.trim().isEmpty || title.trim().isEmpty) {
      state = state.copyWith(error: 'Укажите исполнителя и трек для Last.fm');
      return;
    }
    await ref
        .read(trackerControllerProvider.notifier)
        .love(artist.trim(), title.trim());
    final tracker = ref.read(trackerControllerProvider);
    state = state.copyWith(
      info: tracker.info ?? state.info,
      error: tracker.error ?? state.error,
    );
  }

  Future<void> loadPlaylists() async {
    try {
      final playlists = await ref.read(appDatabaseProvider).playlists();
      state = state.copyWith(playlists: playlists);
    } catch (error) {
      state = state.copyWith(error: 'Плейлисты: $error');
    }
  }

  /// Exports a regular playlist to M3U8/JSON/CSV and stores a copy under `<storage>/exports`.
  Future<void> exportPlaylist(DbPlaylist playlist, String format) async {
    state = state.copyWith(busy: true, clearMessages: true, clearExport: true);
    try {
      final db = ref.read(appDatabaseProvider);
      final ids = await db.playlistTrackIds(playlist.id);
      final tracks = await db.tracksByIds(ids);
      if (tracks.isEmpty) {
        state = state.copyWith(
          busy: false,
          error: 'Экспорт: плейлист «${playlist.name}» пуст',
        );
        return;
      }
      final text = await _bridge.playlistExport(
        name: playlist.name,
        tracks: tracks,
        format: format,
      );
      final ext = switch (format.toLowerCase()) {
        'm3u' || 'm3u8' => 'm3u8',
        'csv' => 'csv',
        _ => 'json',
      };
      final root = ref.read(storageRootProvider);
      final safeName = playlist.name
          .replaceAll(RegExp(r'[^\w\s.-]'), '_')
          .trim()
          .replaceAll(RegExp(r'\s+'), '_');
      final dir = Directory(p.join(root, 'exports'));
      await dir.create(recursive: true);
      final file = File(
        p.join(dir.path, '${safeName.isEmpty ? 'playlist' : safeName}.$ext'),
      );
      await file.writeAsString(text, flush: true);
      state = state.copyWith(
        busy: false,
        exportedText: text,
        exportedPath: file.path,
        info: 'Экспортировано треков: ${tracks.length} → ${file.path}',
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Экспорт: $error');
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
    state = state.copyWith(
      busy: true,
      info: null,
      importPlaylistId: null,
      clearImportPlaylist: true,
    );
    try {
      final (mode, proxyPort) = _route();
      final report = await _bridge.importMatchEntries(
        parsed: parsed,
        mode: mode,
        socksPort: proxyPort,
        limit: limit,
      );
      String? playlistId;
      try {
        final db = ref.read(appDatabaseProvider);
        final matchedTracks = [
          for (final item in report.items)
            if (item.matched != null) item.matched!,
        ];
        if (matchedTracks.isNotEmpty) {
          await db.upsertTracks(matchedTracks);
          final playlistName = report.playlistName?.trim() ?? '';
          playlistId = await db.createPlaylist(
            name: playlistName.isEmpty
                ? 'Импорт ${report.source}'
                : playlistName,
            description:
                'Импорт из ${report.source}: ${report.matched}/${report.total}',
          );
          for (final track in matchedTracks) {
            await db.addTrackToPlaylist(playlistId, track.id);
          }
        }
        await db.saveImportJob(
          source: report.source,
          input: jsonEncode({
            'playlist': report.playlistName,
            'total': report.total,
          }),
          status: matchedTracks.isEmpty ? 'failed' : 'done',
          total: report.total,
          matched: report.matched,
          reportJson: jsonEncode({
            'matched': report.matched,
            'total': report.total,
            'playlist_id': playlistId,
            'errors': report.sourceErrors,
          }),
        );
      } catch (error) {
        // Background playlist notification is best-effort; the import itself succeeded.
        debugPrint('OmniMusic: playlist import notify skipped: $error');
      }
      state = state.copyWith(
        importReport: report,
        importPlaylistId: playlistId,
        busy: false,
        info: playlistId == null
            ? 'Сопоставлено ${report.matched} из ${report.total} (плейлист не создан: нет совпадений)'
            : 'Сопоставлено ${report.matched} из ${report.total}; создан плейлист',
      );
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Сопоставление: $error');
    }
  }

  /// Parses chapter lines (`mm:ss Title`, `h:mm:ss Title` or `Title mm:ss`) into ms ranges.
  static List<({String title, int startMs, int? endMs})> parseChapters(
    String input,
  ) {
    final raw = <({String title, int startMs})>[];
    final pattern = RegExp(
      r'^\s*(?:(\d{1,2}):)?(\d{1,2}):(\d{2})\s*[-–—.)]?\s*(.+?)\s*$',
    );
    for (final line in input.split('\n')) {
      final match = pattern.firstMatch(line.trim());
      if (match == null) continue;
      final hours = int.tryParse(match.group(1) ?? '0') ?? 0;
      final minutes = int.tryParse(match.group(2)!) ?? 0;
      final seconds = int.tryParse(match.group(3)!) ?? 0;
      final startMs = ((hours * 60 + minutes) * 60 + seconds) * 1000;
      raw.add((title: match.group(4)!.trim(), startMs: startMs));
    }
    raw.sort((a, b) => a.startMs.compareTo(b.startMs));
    return [
      for (var i = 0; i < raw.length; i++)
        (
          title: raw[i].title,
          startMs: raw[i].startMs,
          endMs: i + 1 < raw.length ? raw[i + 1].startMs : null,
        ),
    ];
  }

  Future<void> saveChapters(String trackId, String input) async {
    try {
      final parsed = parseChapters(input);
      if (parsed.isEmpty) {
        state = state.copyWith(
          error: 'Главы: не найдено строк формата mm:ss Название',
        );
        return;
      }
      final db = ref.read(appDatabaseProvider);
      await db.replaceChapters(trackId, parsed);
      state = state.copyWith(
        chapters: await db.chapters(trackId),
        info: 'Сохранено глав: ${parsed.length}',
        error: null,
      );
    } catch (error) {
      state = state.copyWith(error: 'Главы: $error');
    }
  }

  Future<void> loadChapters(String trackId) async {
    try {
      state = state.copyWith(
        chapters: await ref.read(appDatabaseProvider).chapters(trackId),
      );
    } catch (error) {
      state = state.copyWith(error: 'Главы: $error');
    }
  }

  /// Reads tags/cover metadata of an existing audio file via Rust `lofty`.
  Future<void> loadTags(String path) async {
    try {
      final raw = await _bridge.tagsReadJson(path: path);
      final decoded = (jsonDecode(raw) as Map).cast<String, dynamic>();
      state = state.copyWith(
        tagPath: path,
        tagSnapshot: decoded,
        info: 'Теги прочитаны: $path',
        error: null,
      );
    } catch (error) {
      state = state.copyWith(error: 'Теги: $error');
    }
  }

  /// Writes changed tags (and optional cover JPEG/PNG) back into the file in place.
  Future<bool> saveTags(
    String path,
    Map<String, dynamic> tags, {
    String? coverPath,
  }) async {
    state = state.copyWith(busy: true, error: null, info: null);
    try {
      final raw = await _bridge.tagsWriteJson(
        path: path,
        tagsJson: jsonEncode(tags),
        coverPath: coverPath,
      );
      final decoded = (jsonDecode(raw) as Map).cast<String, dynamic>();
      state = state.copyWith(
        busy: false,
        tagPath: path,
        tagSnapshot: decoded,
        info: 'Теги сохранены: $path',
      );
      return true;
    } catch (error) {
      state = state.copyWith(busy: false, error: 'Сохранение тегов: $error');
      return false;
    }
  }
}

final toolsControllerProvider = NotifierProvider<ToolsController, ToolsState>(
  ToolsController.new,
);
