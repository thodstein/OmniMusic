import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/core_bridge.dart';
import 'downloads_controller.dart';

class DownloadsPage extends ConsumerStatefulWidget {
  const DownloadsPage({super.key});

  @override
  ConsumerState<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends ConsumerState<DownloadsPage> {
  final _quotaController = TextEditingController(text: '4096');
  final _flacSourceController = TextEditingController();
  final _flacOutputController = TextEditingController();
  final _ringtoneSourceController = TextEditingController();
  final _ringtoneOutputController = TextEditingController();
  final _ringtoneStartController = TextEditingController(text: '0');
  final _ringtoneEndController = TextEditingController(text: '30000');
  final _ringtoneFadeInController = TextEditingController(text: '500');
  final _ringtoneFadeOutController = TextEditingController(text: '1500');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(downloadsControllerProvider.notifier).refresh();
    });
  }

  @override
  void dispose() {
    _quotaController.dispose();
    _flacSourceController.dispose();
    _flacOutputController.dispose();
    _ringtoneSourceController.dispose();
    _ringtoneOutputController.dispose();
    _ringtoneStartController.dispose();
    _ringtoneEndController.dispose();
    _ringtoneFadeInController.dispose();
    _ringtoneFadeOutController.dispose();
    super.dispose();
  }

  int get _quotaMb => int.tryParse(_quotaController.text.trim()) ?? 4096;

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(downloadsControllerProvider);
    final controller = ref.read(downloadsControllerProvider.notifier);
    final storage = state.storage;
    final audit = state.audit;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Загрузки, хранилище и аудит'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            onPressed: controller.refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          if (state.error != null)
            _Banner(text: state.error!, color: Colors.redAccent),
          if (state.info != null)
            _Banner(text: state.info!, color: Colors.greenAccent),
          _Card(
            title: 'Очередь загрузок',
            subtitle: 'Форматы: auto / original / opus / mp3 / flac. Загрузки сохраняются в папку downloads и индексируются в медиатеке.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (state.items.isEmpty)
                  const Text(
                    'Загрузок пока нет. Нажмите иконку загрузки у результата поиска.',
                    style: TextStyle(fontSize: 12),
                  ),
                for (final item in state.items)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      item.title,
                      style: const TextStyle(fontSize: 13.5),
                    ),
                    subtitle: Text(
                      '${item.artists.join(', ')} · ${item.format} · ${item.status}'
                      '${item.error == null ? '' : ' · ${item.error}'}',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                    trailing: IconButton(
                      key: ValueKey('downloads-delete-${item.id}'),
                      tooltip: 'Удалить запись',
                      onPressed: () => controller.removeDownload(item.id),
                      icon: const Icon(Icons.delete_outline_rounded),
                    ),
                  ),
              ],
            ),
          ),
          _Card(
            title: 'Хранилище и LRU-квота',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  key: const ValueKey('downloads-quota'),
                  controller: _quotaController,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'Квота, МиБ',
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    FilledButton.icon(
                      key: const ValueKey('downloads-scan'),
                      onPressed: state.busy
                          ? null
                          : () => controller.scanStorage(quotaMb: _quotaMb),
                      icon: const Icon(Icons.sd_storage_rounded, size: 18),
                      label: const Text('Сканировать'),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('downloads-prune'),
                      onPressed: state.busy
                          ? null
                          : () => controller.pruneLru(quotaMb: _quotaMb),
                      icon: const Icon(
                        Icons.cleaning_services_rounded,
                        size: 18,
                      ),
                      label: const Text('Очистить LRU'),
                    ),
                  ],
                ),
                if (storage != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Кэш: ${formatBytes(storage.cacheBytes)} · Загрузки: ${formatBytes(storage.downloadsBytes)} · '
                    'Записи: ${formatBytes(storage.recordingsBytes)} · Обложки: ${formatBytes(storage.coversBytes)} · '
                    'БД: ${formatBytes(storage.dbBytes)} · Квота: ${formatBytes(storage.quotaBytes)}',
                    style: const TextStyle(fontSize: 12, height: 1.35),
                  ),
                ],
                if (state.pruned.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  for (final path in state.pruned.take(20))
                    Text('Удалён: $path', style: const TextStyle(fontSize: 11)),
                ],
                const Divider(height: 22),
                const Text(
                  'FLAC → Opus (требуется установленный ffmpeg)',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                ),
                const SizedBox(height: 6),
                TextField(
                  key: const ValueKey('downloads-flac-source'),
                  controller: _flacSourceController,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'Исходный FLAC',
                  ),
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: _flacOutputController,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'Папка результата',
                  ),
                ),
                const SizedBox(height: 6),
                OutlinedButton.icon(
                  key: const ValueKey('downloads-compress'),
                  onPressed: state.busy
                      ? null
                      : () => controller.compressFlac(
                          _flacSourceController.text,
                          _flacOutputController.text,
                        ),
                  icon: const Icon(Icons.compress_rounded, size: 18),
                  label: const Text('Сжать'),
                ),
                const SizedBox(height: 4),
                Text(
                  ref.watch(coreBridgeProvider).ffmpegAvailable()
                      ? 'ffmpeg: найден (${ref.read(coreBridgeProvider).ffmpegPath() ?? 'PATH'})'
                      : 'ffmpeg: не найден — установите ffmpeg и добавьте в PATH (транскодирование FLAC→Opus невозможно без него).',
                  key: const ValueKey('downloads-ffmpeg-status'),
                  style: const TextStyle(fontSize: 11),
                ),
                if (state.compressedPath != null)
                  Text(
                    'Результат: ${state.compressedPath}',
                    style: const TextStyle(fontSize: 11.5),
                  ),
              ],
            ),
          ),
          _Card(
            title: 'Аудит медиатеки',
            subtitle: 'Дубликаты по ISRC/пути и проблемы: отсутствующие файлы, неполные теги.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                FilledButton.icon(
                  key: const ValueKey('downloads-audit'),
                  onPressed: state.busy ? null : controller.auditLibrary,
                  icon: const Icon(Icons.fact_check_rounded, size: 18),
                  label: const Text('Запустить аудит'),
                ),
                if (audit != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Треков: ${audit.totalTracks} · групп дубликатов: ${audit.duplicates.length} · проблем: ${audit.issues.length}',
                    style: const TextStyle(fontSize: 12.5),
                  ),
                  for (final group in audit.duplicates.take(10))
                    Text(
                      'Дубликат ${group.key} (${group.reason}): ${group.trackIds.join(', ')}',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  for (final issue in audit.issues.take(20))
                    Text(
                      '${issue.issue}: ${issue.path ?? issue.trackId}',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: Colors.amberAccent,
                      ),
                    ),
                ],
              ],
            ),
          ),
          _Card(
            title: 'Рингтон из трека',
            subtitle: 'Waveform (пики) и вырезка WAV с fade-in/fade-out.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  key: const ValueKey('downloads-ringtone-source'),
                  controller: _ringtoneSourceController,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'Исходный аудиофайл',
                  ),
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: _ringtoneOutputController,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'Выходной WAV',
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _ringtoneStartController,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Старт, мс',
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: TextField(
                        controller: _ringtoneEndController,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Конец, мс',
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: TextField(
                        controller: _ringtoneFadeInController,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Fade-in',
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: TextField(
                        controller: _ringtoneFadeOutController,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'Fade-out',
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    OutlinedButton.icon(
                      key: const ValueKey('downloads-ringtone-waveform'),
                      onPressed: () => controller.ringtoneWaveform(
                        _ringtoneSourceController.text,
                      ),
                      icon: const Icon(Icons.graphic_eq_rounded, size: 18),
                      label: const Text('Waveform'),
                    ),
                    FilledButton.icon(
                      key: const ValueKey('downloads-ringtone-cut'),
                      onPressed: () => controller.ringtoneCut(
                        sourcePath: _ringtoneSourceController.text,
                        outputPath: _ringtoneOutputController.text,
                        startMs:
                            int.tryParse(_ringtoneStartController.text) ?? 0,
                        endMs:
                            int.tryParse(_ringtoneEndController.text) ?? 30000,
                        fadeInMs:
                            int.tryParse(_ringtoneFadeInController.text) ?? 0,
                        fadeOutMs:
                            int.tryParse(_ringtoneFadeOutController.text) ?? 0,
                      ),
                      icon: const Icon(Icons.content_cut_rounded, size: 18),
                      label: const Text('Вырезать рингтон'),
                    ),
                  ],
                ),
                if (state.waveform != null)
                  Text(
                    'Пиков: ${state.waveform!.length} · максимум: ${state.waveform!.isEmpty ? 0 : state.waveform!.reduce((a, b) => a > b ? a : b).toStringAsFixed(3)}',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                if (state.ringtoneBytes != null)
                  Text(
                    'WAV: ${formatBytes(state.ringtoneBytes!)}',
                    style: const TextStyle(fontSize: 11.5),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.title, this.subtitle, required this.child});

  final String title;
  final String? subtitle;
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
              if (subtitle != null) ...[
                const SizedBox(height: 4),
                Text(
                  subtitle!,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.35,
                    color: Colors.white.withValues(alpha: 0.55),
                  ),
                ),
              ],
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
