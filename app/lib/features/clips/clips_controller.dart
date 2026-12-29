import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/database/app_database_repo.dart';
import '../../core/providers.dart';

class ClipsState {
  const ClipsState({
    this.clips = const [],
    this.selected,
    this.busy = false,
    this.error,
    this.info,
  });

  final List<DbClip> clips;
  final DbClip? selected;
  final bool busy;
  final String? error;
  final String? info;

  ClipsState copyWith({
    List<DbClip>? clips,
    DbClip? selected,
    bool clearSelected = false,
    bool? busy,
    String? error,
    String? info,
  }) => ClipsState(
    clips: clips ?? this.clips,
    selected: clearSelected ? null : (selected ?? this.selected),
    busy: busy ?? this.busy,
    error: error,
    info: info ?? this.info,
  );
}

class ClipsController extends Notifier<ClipsState> {
  @override
  ClipsState build() => const ClipsState();

  Future<void> refresh() async {
    try {
      final clips = await ref.read(appDatabaseProvider).clips();
      state = state.copyWith(clips: clips);
    } catch (error) {
      state = state.copyWith(error: 'Клипы: $error');
    }
  }

  Future<String?> addClip({
    String? trackId,
    required String title,
    String? sourcePath,
    String? videoUrl,
    int startMs = 0,
    int? endMs,
  }) async {
    if (title.trim().isEmpty) {
      state = state.copyWith(error: 'Клип: укажите название');
      return null;
    }
    if ((sourcePath == null || sourcePath.trim().isEmpty) &&
        (videoUrl == null || videoUrl.trim().isEmpty)) {
      state = state.copyWith(
        error: 'Клип: укажите локальный видеофайл или URL видео',
      );
      return null;
    }
    if (videoUrl != null &&
        videoUrl.trim().isNotEmpty &&
        !(videoUrl.trim().startsWith('https://') ||
            videoUrl.trim().startsWith('http://'))) {
      state = state.copyWith(
        error: 'Клип: URL видео должен начинаться с http:// или https://',
      );
      return null;
    }
    if (endMs != null && endMs <= startMs) {
      state = state.copyWith(error: 'Клип: конец должен быть больше начала');
      return null;
    }
    try {
      final id = await ref
          .read(appDatabaseProvider)
          .saveClip(
            trackId: trackId,
            title: title.trim(),
            sourcePath: sourcePath?.trim(),
            videoUrl: videoUrl?.trim(),
            startMs: startMs,
            endMs: endMs,
          );
      await refresh();
      final selected = state.clips.where((c) => c.id == id).firstOrNull;
      state = state.copyWith(
        selected: selected,
        info: 'Клип сохранён: ${title.trim()}',
        error: null,
      );
      return id;
    } catch (error) {
      state = state.copyWith(error: 'Клип: $error');
      return null;
    }
  }

  void select(DbClip clip) =>
      state = state.copyWith(selected: clip, error: null);

  Future<void> deleteClip(String id) async {
    try {
      await ref.read(appDatabaseProvider).deleteClip(id);
      await refresh();
      state = state.copyWith(
        clearSelected: state.selected?.id == id,
        info: 'Клип удалён',
      );
    } catch (error) {
      state = state.copyWith(error: 'Удаление клипа: $error');
    }
  }
}

final clipsControllerProvider = NotifierProvider<ClipsController, ClipsState>(
  ClipsController.new,
);
