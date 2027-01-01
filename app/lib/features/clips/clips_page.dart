import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/database/app_database_repo.dart';
import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';
import '../../core/platform_services.dart';
import 'clips_controller.dart';

const double _maxContentWidth = 1100;

String _pluralClips(BuildContext context, int count) {
  final mod10 = count % 10;
  final mod100 = count % 100;
  if (mod10 == 1 && mod100 != 11) {
    return context.trArgs('{0} клип', [count]);
  }
  if (mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14)) {
    return context.trArgs('{0} клипа', [count]);
  }
  return context.trArgs('{0} клипов', [count]);
}

InputDecoration _fieldDecoration(
  BuildContext context, {
  required String label,
  String? hint,
}) {
  final scheme = Theme.of(context).colorScheme;
  final isDark = Theme.of(context).brightness == Brightness.dark;
  final idle = OutlineInputBorder(
    borderRadius: BorderRadius.circular(OmniRadii.md),
    borderSide: BorderSide(
      color: isDark
          ? Colors.white.withValues(alpha: 0.10)
          : scheme.outlineVariant.withValues(alpha: 0.6),
    ),
  );
  return InputDecoration(
    isDense: true,
    labelText: context.tr(label),
    hintText: hint == null ? null : context.tr(hint),
    filled: true,
    fillColor: isDark
        ? Colors.white.withValues(alpha: 0.04)
        : scheme.surfaceContainerLow,
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    border: idle,
    enabledBorder: idle,
    focusedBorder: idle.copyWith(
      borderSide: BorderSide(
        color: scheme.primary.withValues(alpha: 0.65),
        width: 1.4,
      ),
    ),
  );
}

class ClipsPage extends ConsumerStatefulWidget {
  const ClipsPage({super.key});

  @override
  ConsumerState<ClipsPage> createState() => _ClipsPageState();
}

class _ClipsPageState extends ConsumerState<ClipsPage> {
  final _title = TextEditingController();
  final _source = TextEditingController();
  final _videoUrl = TextEditingController();
  final _start = TextEditingController(text: '0');
  final _end = TextEditingController(text: '30');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => ref.read(clipsControllerProvider.notifier).refresh(),
    );
  }

  @override
  void dispose() {
    _title.dispose();
    _source.dispose();
    _videoUrl.dispose();
    _start.dispose();
    _end.dispose();
    super.dispose();
  }

  Future<void> _pickVideo() async {
    final result = await FilePicker.pickFile(type: FileType.video);
    final path = result?.path;
    if (path != null && mounted) {
      setState(() {
        _source.text = path;
        if (_title.text.trim().isEmpty) {
          _title.text = path.split(Platform.pathSeparator).last;
        }
      });
    }
  }

  Future<void> _save() async {
    final startMs =
        (int.tryParse(_start.text.trim()) ?? 0).clamp(0, 1 << 40) * 1000;
    final endSeconds = int.tryParse(_end.text.trim());
    final id = await ref
        .read(clipsControllerProvider.notifier)
        .addClip(
          title: _title.text,
          sourcePath: _source.text,
          videoUrl: _videoUrl.text,
          startMs: startMs,
          endMs: endSeconds == null ? null : endSeconds * 1000,
        );
    if (id != null && mounted) {
      _title.clear();
      _source.clear();
      _videoUrl.clear();
    }
  }

  Future<void> _openPlayer(DbClip clip) async {
    await showDialog<void>(
      context: context,
      builder: (context) => _ClipPlayerDialog(clip: clip),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(clipsControllerProvider);
    final controller = ref.read(clipsControllerProvider.notifier);
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      body: Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(-0.8, -1.0),
                    radius: 1.15,
                    colors: [
                      scheme.primary.withValues(alpha: isDark ? 0.15 : 0.09),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              final side = math.max(
                OmniSpace.lg,
                (constraints.maxWidth - _maxContentWidth) / 2,
              );
              return SingleChildScrollView(
                key: const PageStorageKey('clips-scroll'),
                padding: EdgeInsets.fromLTRB(
                  side,
                  OmniSpace.sm,
                  side,
                  OmniSpace.xxxl,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _PageHero(
                      icon: Icons.movie_rounded,
                      title: context.tr('Клипы и PiP'),
                      subtitle: context.tr(
                        'Нарезка моментов из локальных файлов и URL, просмотр и Picture-in-Picture',
                      ),
                      chips: [
                        _HeroStatChip(
                          icon: Icons.video_library_rounded,
                          label: _pluralClips(context, state.clips.length),
                        ),
                        if (state.busy)
                          _HeroStatChip(
                            icon: Icons.hourglass_top_rounded,
                            label: context.tr('Выполняется…'),
                          ),
                      ],
                    ),
                    if (state.error != null) ...[
                      const SizedBox(height: OmniSpace.md),
                      _Banner(
                        text: context.tr(state.error!),
                        color: scheme.error,
                        icon: Icons.error_outline_rounded,
                      ),
                    ],
                    if (state.info != null) ...[
                      const SizedBox(height: OmniSpace.md),
                      _Banner(
                        text: context.tr(state.info!),
                        color: scheme.primary,
                        icon: Icons.check_circle_outline_rounded,
                      ),
                    ],
                    const SizedBox(height: OmniSpace.lg),
                    _GlassCard(
                      icon: Icons.movie_creation_outlined,
                      title: context.tr('Новый клип'),
                      subtitle: context.tr(
                        'Укажите название, источник видео и диапазон в секундах.',
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextField(
                            key: const ValueKey('clips-title'),
                            controller: _title,
                            decoration: _fieldDecoration(
                              context,
                              label: 'Название клипа',
                            ),
                          ),
                          const SizedBox(height: OmniSpace.sm),
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final field = TextField(
                                key: const ValueKey('clips-source'),
                                controller: _source,
                                decoration: _fieldDecoration(
                                  context,
                                  label: 'Локальный видеофайл',
                                ),
                              );
                              final pick = _GhostButton(
                                key: const ValueKey('clips-pick'),
                                onPressed: _pickVideo,
                                icon: Icons.folder_open_rounded,
                                label: context.tr('Выбрать'),
                              );
                              if (constraints.maxWidth < 480) {
                                return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    field,
                                    const SizedBox(height: OmniSpace.sm),
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: pick,
                                    ),
                                  ],
                                );
                              }
                              return Row(
                                children: [
                                  Expanded(child: field),
                                  const SizedBox(width: OmniSpace.sm),
                                  pick,
                                ],
                              );
                            },
                          ),
                          const SizedBox(height: OmniSpace.sm),
                          TextField(
                            key: const ValueKey('clips-url'),
                            controller: _videoUrl,
                            decoration: _fieldDecoration(
                              context,
                              label: 'URL видео (опционально)',
                              hint: 'https://…',
                            ),
                          ),
                          const SizedBox(height: OmniSpace.sm),
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final maxWidth = constraints.maxWidth;
                              final columns = (maxWidth / 200).floor().clamp(
                                1,
                                2,
                              );
                              final width =
                                  (maxWidth - OmniSpace.sm * (columns - 1)) /
                                  columns;
                              return Wrap(
                                spacing: OmniSpace.sm,
                                runSpacing: OmniSpace.sm,
                                children: [
                                  SizedBox(
                                    width: width - 0.01,
                                    child: TextField(
                                      key: const ValueKey('clips-start'),
                                      controller: _start,
                                      keyboardType: TextInputType.number,
                                      decoration: _fieldDecoration(
                                        context,
                                        label: 'Начало, сек',
                                      ),
                                    ),
                                  ),
                                  SizedBox(
                                    width: width - 0.01,
                                    child: TextField(
                                      key: const ValueKey('clips-end'),
                                      controller: _end,
                                      keyboardType: TextInputType.number,
                                      decoration: _fieldDecoration(
                                        context,
                                        label: 'Конец, сек',
                                      ),
                                    ),
                                  ),
                                ],
                              );
                            },
                          ),
                          const SizedBox(height: OmniSpace.lg),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: _PrimaryButton(
                              key: const ValueKey('clips-save'),
                              onPressed: state.busy ? null : _save,
                              icon: Icons.movie_creation_outlined,
                              label: context.tr('Сохранить клип'),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: OmniSpace.lg),
                    _GlassCard(
                      icon: Icons.video_library_rounded,
                      title: context.tr('Сохранённые клипы'),
                      subtitle: _pluralClips(context, state.clips.length),
                      child: state.clips.isEmpty
                          ? Padding(
                              padding: const EdgeInsets.symmetric(
                                vertical: OmniSpace.lg,
                              ),
                              child: _EmptyState(
                                icon: Icons.movie_filter_outlined,
                                title: context.tr('Клипов пока нет'),
                                message: context.tr(
                                  'Клипов пока нет. Добавьте локальный видеофайл или URL и укажите диапазон.',
                                ),
                              ),
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (final clip in state.clips)
                                  _ClipRow(
                                    key: ValueKey('clip-${clip.id}'),
                                    clip: clip,
                                    onPlay: () => _openPlayer(clip),
                                    onDelete: () =>
                                        controller.deleteClip(clip.id),
                                  ),
                              ],
                            ),
                    ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _ClipRow extends StatelessWidget {
  const _ClipRow({
    super.key,
    required this.clip,
    required this.onPlay,
    required this.onDelete,
  });

  final DbClip clip;
  final VoidCallback onPlay;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final source = clip.sourcePath?.isNotEmpty == true
        ? clip.sourcePath!
        : clip.videoUrl ?? '';
    final endLabel = clip.endMs == null ? '∞' : '${clip.endMs! ~/ 1000}';
    final meta = context.trArgs('{0}–{1} с · {2}', [
      clip.startMs ~/ 1000,
      endLabel,
      source,
    ]);
    return Container(
      margin: const EdgeInsets.only(bottom: OmniSpace.sm),
      padding: const EdgeInsets.all(OmniSpace.md),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.04)
            : scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(OmniRadii.lg),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.06)
              : Colors.black.withValues(alpha: 0.05),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(OmniRadii.md),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: OmniPalette.aurora(
                  Color.lerp(scheme.primary, scheme.secondary, 0.45)!,
                ),
              ),
            ),
            child: const Icon(
              Icons.movie_rounded,
              size: 22,
              color: Colors.white,
            ),
          ),
          const SizedBox(width: OmniSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  clip.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: isDark ? Colors.white : scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  meta,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            key: ValueKey('clip-play-${clip.id}'),
            tooltip: context.tr('Смотреть / PiP'),
            onPressed: onPlay,
            style: IconButton.styleFrom(
              foregroundColor: scheme.primary,
              backgroundColor: scheme.primary.withValues(alpha: 0.14),
            ),
            icon: const Icon(Icons.play_circle_outline_rounded, size: 21),
          ),
          const SizedBox(width: OmniSpace.xxs),
          IconButton(
            key: ValueKey('clip-delete-${clip.id}'),
            tooltip: context.tr('Удалить'),
            onPressed: onDelete,
            icon: Icon(
              Icons.delete_outline_rounded,
              size: 21,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _ClipPlayerDialog extends ConsumerStatefulWidget {
  const _ClipPlayerDialog({required this.clip});
  final DbClip clip;

  @override
  ConsumerState<_ClipPlayerDialog> createState() => _ClipPlayerDialogState();
}

class _ClipPlayerDialogState extends ConsumerState<_ClipPlayerDialog> {
  late final Player _player;
  late final VideoController _video;
  String? _error;

  @override
  void initState() {
    super.initState();
    _player = Player();
    _video = VideoController(_player);
    _start();
  }

  Future<void> _start() async {
    final clip = widget.clip;
    final uri = clip.sourcePath != null && clip.sourcePath!.isNotEmpty
        ? Uri.file(clip.sourcePath!).toString()
        : (clip.videoUrl ?? '');
    if (uri.isEmpty) {
      setState(() => _error = 'Нет источника видео');
      return;
    }
    _positionSub = _player.stream.position.listen((position) {
      final end = clip.endMs;
      if (end != null && position.inMilliseconds >= end) {
        unawaited(_player.pause());
        unawaited(_player.seek(Duration(milliseconds: clip.startMs)));
      }
    });
    try {
      await _player.open(Media(uri));
      await _player.seek(Duration(milliseconds: clip.startMs));
      await _player.play();
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  StreamSubscription<Duration>? _positionSub;

  @override
  void dispose() {
    unawaited(_positionSub?.cancel());
    unawaited(_player.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final clip = widget.clip;
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(OmniRadii.xxl),
      ),
      titlePadding: const EdgeInsets.fromLTRB(
        OmniSpace.xl,
        OmniSpace.xl,
        OmniSpace.xl,
        OmniSpace.sm,
      ),
      contentPadding: const EdgeInsets.fromLTRB(
        OmniSpace.xl,
        OmniSpace.xs,
        OmniSpace.xl,
        OmniSpace.md,
      ),
      title: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(OmniRadii.md),
              color: scheme.primary.withValues(alpha: 0.16),
            ),
            child: Icon(Icons.movie_rounded, size: 19, color: scheme.primary),
          ),
          const SizedBox(width: OmniSpace.md),
          Expanded(
            child: Text(
              clip.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 560,
        height: 360,
        child: _error != null
            ? Center(child: Text(context.tr(_error!)))
            : Column(
                children: [
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(OmniRadii.lg),
                      child: Video(controller: _video),
                    ),
                  ),
                  const SizedBox(height: OmniSpace.md),
                  Wrap(
                    spacing: OmniSpace.sm,
                    runSpacing: OmniSpace.xs,
                    children: [
                      _GhostButton(
                        key: const ValueKey('clip-pip'),
                        onPressed: () async {
                          await ref
                              .read(platformServicesProvider)
                              .enterPictureInPicture();
                        },
                        icon: Icons.picture_in_picture_alt_rounded,
                        label: 'PiP',
                      ),
                      _GhostButton(
                        onPressed: () =>
                            _player.seek(Duration(milliseconds: clip.startMs)),
                        icon: Icons.replay_rounded,
                        label: context.tr('В начало клипа'),
                      ),
                    ],
                  ),
                ],
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.tr('Закрыть')),
        ),
      ],
    );
  }
}

class _PageHero extends StatelessWidget {
  const _PageHero({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.chips = const [],
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final List<Widget> chips;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(OmniRadii.xxl),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(
              scheme.surfaceContainerHigh,
              scheme.primary,
              isDark ? 0.42 : 0.28,
            )!,
            Color.lerp(
              scheme.surfaceContainerHigh,
              const Color(0xFF1D2B4D),
              isDark ? 0.50 : 0.18,
            )!,
            Color.lerp(
              scheme.surfaceContainerHigh,
              scheme.secondary,
              isDark ? 0.30 : 0.20,
            )!,
          ],
        ),
        border: Border.all(color: foreground.withValues(alpha: 0.12)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned(
            right: -22,
            top: -34,
            child: IgnorePointer(
              child: Container(
                width: 140,
                height: 140,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withValues(alpha: 0.06),
                ),
              ),
            ),
          ),
          Positioned(
            right: 18,
            bottom: -12,
            child: IgnorePointer(
              child: Icon(
                icon,
                size: 104,
                color: Colors.white.withValues(alpha: 0.09),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(OmniSpace.xl),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.white.withValues(
                          alpha: isDark ? 0.14 : 0.42,
                        ),
                      ),
                      child: Icon(icon, size: 20, color: foreground),
                    ),
                    const SizedBox(width: OmniSpace.md),
                    Expanded(
                      child: Text(
                        title,
                        style: TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.5,
                          height: 1.15,
                          color: foreground,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: OmniSpace.xs),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 13,
                    color: foreground.withValues(alpha: 0.78),
                  ),
                ),
                if (chips.isNotEmpty) ...[
                  const SizedBox(height: OmniSpace.sm),
                  Wrap(
                    spacing: OmniSpace.xs,
                    runSpacing: OmniSpace.xs,
                    children: chips,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HeroStatChip extends StatelessWidget {
  const _HeroStatChip({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: isDark ? 0.10 : 0.42),
        borderRadius: OmniRadii.pillAll,
        border: Border.all(color: foreground.withValues(alpha: 0.14)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: foreground.withValues(alpha: 0.85)),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              height: 1.2,
              color: foreground,
            ),
          ),
        ],
      ),
    );
  }
}

class _GlassCard extends StatelessWidget {
  const _GlassCard({
    required this.icon,
    required this.title,
    this.subtitle,
    required this.child,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    return Container(
      padding: const EdgeInsets.all(OmniSpace.lg),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.06)
            : scheme.surfaceContainerHigh.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.08)
              : Colors.black.withValues(alpha: 0.06),
          width: 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(OmniRadii.md),
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      scheme.primary.withValues(alpha: 0.26),
                      scheme.primary.withValues(alpha: 0.08),
                    ],
                  ),
                ),
                child: Icon(icon, size: 19, color: scheme.primary),
              ),
              const SizedBox(width: OmniSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.1,
                        color: foreground,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 3),
                      Text(
                        subtitle!,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.35,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: OmniSpace.lg),
          child,
        ],
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.icon,
    required this.title,
    required this.message,
  });

  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Column(
      children: [
        Container(
          width: 64,
          height: 64,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                scheme.primary.withValues(alpha: isDark ? 0.35 : 0.22),
                scheme.secondary.withValues(alpha: 0.18),
              ],
            ),
          ),
          child: Icon(icon, size: 30, color: scheme.primary),
        ),
        const SizedBox(height: OmniSpace.md),
        Text(
          title,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 15.5,
            fontWeight: FontWeight.w800,
            color: scheme.onSurface,
          ),
        ),
        const SizedBox(height: OmniSpace.xxs),
        Text(
          message,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }
}

class _PrimaryButton extends StatelessWidget {
  const _PrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onPressed != null;
    final radius = OmniRadii.pillAll;
    return Opacity(
      opacity: enabled ? 1 : 0.42,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              scheme.primary,
              Color.lerp(scheme.primary, scheme.secondary, 0.75)!,
            ],
          ),
          boxShadow: enabled
              ? [
                  BoxShadow(
                    color: scheme.primary.withValues(alpha: 0.30),
                    blurRadius: 18,
                    spreadRadius: -4,
                    offset: const Offset(0, 8),
                  ),
                ]
              : null,
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: radius,
            onTap: onPressed,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: 18, color: scheme.onPrimary),
                    const SizedBox(width: OmniSpace.sm),
                  ],
                  Text(
                    label,
                    style: TextStyle(
                      color: scheme.onPrimary,
                      fontWeight: FontWeight.w700,
                      fontSize: 13.5,
                      height: 1.2,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _GhostButton extends StatelessWidget {
  const _GhostButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: foreground,
        disabledForegroundColor: foreground.withValues(alpha: 0.38),
        backgroundColor: isDark
            ? Colors.white.withValues(alpha: 0.05)
            : scheme.surfaceContainerHigh.withValues(alpha: 0.7),
        side: BorderSide(color: foreground.withValues(alpha: 0.16)),
        shape: const StadiumBorder(),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        minimumSize: const Size(0, 44),
        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 18),
            const SizedBox(width: OmniSpace.sm),
          ],
          Text(label),
        ],
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.text, required this.color, required this.icon});

  final String text;
  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(OmniRadii.lg),
        border: Border.all(color: color.withValues(alpha: 0.28)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: OmniSpace.sm),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.35,
                fontWeight: FontWeight.w600,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
