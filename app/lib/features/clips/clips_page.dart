import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/database/app_database_repo.dart';
import '../../core/platform_services.dart';
import 'clips_controller.dart';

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
    return Scaffold(
      appBar: AppBar(title: const Text('Клипы и PiP')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          if (state.error != null)
            _Banner(text: state.error!, color: Colors.redAccent),
          if (state.info != null)
            _Banner(text: state.info!, color: scheme.primary),
          _Section(
            title: 'Новый клип',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  key: const ValueKey('clips-title'),
                  controller: _title,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'Название клипа',
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('clips-source'),
                        controller: _source,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Локальный видеофайл',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      key: const ValueKey('clips-pick'),
                      onPressed: _pickVideo,
                      child: const Text('Выбрать'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                TextField(
                  key: const ValueKey('clips-url'),
                  controller: _videoUrl,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'URL видео (опционально)',
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('clips-start'),
                        controller: _start,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Начало, сек',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        key: const ValueKey('clips-end'),
                        controller: _end,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Конец, сек',
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                FilledButton.icon(
                  key: const ValueKey('clips-save'),
                  onPressed: state.busy ? null : _save,
                  icon: const Icon(Icons.movie_creation_outlined, size: 18),
                  label: const Text('Сохранить клип'),
                ),
              ],
            ),
          ),
          _Section(
            title: 'Сохранённые клипы · ${state.clips.length}',
            child: state.clips.isEmpty
                ? Text(
                    'Клипов пока нет. Добавьте локальный видеофайл или URL и укажите диапазон.',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: Colors.white.withValues(alpha: 0.55),
                    ),
                  )
                : Column(
                    children: [
                      for (final clip in state.clips)
                        ListTile(
                          key: ValueKey('clip-${clip.id}'),
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.movie_rounded),
                          title: Text(clip.title),
                          subtitle: Text(
                            '${clip.startMs ~/ 1000}–${clip.endMs == null ? '∞' : clip.endMs! ~/ 1000} с · '
                            '${clip.sourcePath?.isNotEmpty == true ? clip.sourcePath! : clip.videoUrl ?? ''}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11.5),
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: 'Смотреть / PiP',
                                key: ValueKey('clip-play-${clip.id}'),
                                onPressed: () => _openPlayer(clip),
                                icon: const Icon(
                                  Icons.play_circle_outline_rounded,
                                ),
                              ),
                              IconButton(
                                tooltip: 'Удалить',
                                key: ValueKey('clip-delete-${clip.id}'),
                                onPressed: () => controller.deleteClip(clip.id),
                                icon: const Icon(Icons.delete_outline_rounded),
                              ),
                            ],
                          ),
                        ),
                    ],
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
    return AlertDialog(
      title: Text(clip.title),
      content: SizedBox(
        width: 560,
        height: 360,
        child: _error != null
            ? Center(child: Text(_error!))
            : Column(
                children: [
                  Expanded(child: Video(controller: _video)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      OutlinedButton.icon(
                        key: const ValueKey('clip-pip'),
                        onPressed: () async {
                          await ref
                              .read(platformServicesProvider)
                              .enterPictureInPicture();
                        },
                        icon: const Icon(Icons.picture_in_picture_alt_rounded),
                        label: const Text('PiP'),
                      ),
                      OutlinedButton(
                        onPressed: () =>
                            _player.seek(Duration(milliseconds: clip.startMs)),
                        child: const Text('В начало клипа'),
                      ),
                    ],
                  ),
                ],
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: const Color(0xFF0B0F17),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: Colors.white.withValues(alpha: 0.06)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 10),
              child,
            ],
          ),
        ),
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.text, required this.color});
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(text, style: const TextStyle(fontSize: 12)),
    );
  }
}
