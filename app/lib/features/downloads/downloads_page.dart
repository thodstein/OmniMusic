import 'dart:convert';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/core_bridge.dart';
import '../../core/database/app_database_repo.dart';
import '../../core/omni_tokens.dart';
import '../../src/rust/api.dart' as rust;
import 'downloads_controller.dart';

const double _maxContentWidth = 1100;

String _pluralDownloads(int count) {
  final mod10 = count % 10;
  final mod100 = count % 100;
  if (mod10 == 1 && mod100 != 11) return '$count загрузка';
  if (mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14)) {
    return '$count загрузки';
  }
  return '$count загрузок';
}

List<String> _artistsOf(DbDownload item) {
  try {
    final decoded = jsonDecode(item.artistsJson);
    if (decoded is List) {
      return [
        for (final entry in decoded)
          if (entry != null && entry.toString().trim().isNotEmpty)
            entry.toString(),
      ];
    }
  } catch (_) {
    // Older rows may hold a plain string; fall through to the raw value.
  }
  final raw = item.artistsJson.trim();
  return raw.isEmpty ? const [] : [raw];
}

Color _artworkSeed(String key) {
  const palette = [
    OmniPalette.brandViolet,
    OmniPalette.brandPink,
    OmniPalette.brandTeal,
    Color(0xFFFF9F43),
    Color(0xFF4D96FF),
  ];
  var hash = 0;
  for (final unit in key.codeUnits) {
    hash = (hash * 31 + unit) & 0x7fffffff;
  }
  return palette[hash % palette.length];
}

Color _successColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? const Color(0xFF34D399)
    : const Color(0xFF0E9F6E);

Color _warningColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? const Color(0xFFFBBF24)
    : const Color(0xFFB45309);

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
    labelText: label,
    hintText: hint,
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
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final storage = state.storage;
    final audit = state.audit;
    final active = [
      for (final item in state.items)
        if (item.status != 'done') item,
    ];
    final done = [
      for (final item in state.items)
        if (item.status == 'done') item,
    ];
    var doneBytes = 0;
    for (final item in done) {
      doneBytes += item.totalBytes > 0 ? item.totalBytes : item.progressBytes;
    }
    final ffmpegAvailable = ref.watch(coreBridgeProvider).ffmpegAvailable();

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
                key: const PageStorageKey('downloads-scroll'),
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
                      icon: Icons.download_rounded,
                      title: 'Загрузки и хранилище',
                      subtitle: 'Очередь загрузок, LRU-квота, аудит медиатеки и рингтоны',
                      chips: [
                        _HeroStatChip(
                          icon: Icons.library_music_rounded,
                          label: _pluralDownloads(state.items.length),
                        ),
                        if (doneBytes > 0)
                          _HeroStatChip(
                            icon: Icons.sd_storage_rounded,
                            label: formatBytes(BigInt.from(doneBytes)),
                          ),
                        if (state.busy)
                          const _HeroStatChip(
                            icon: Icons.hourglass_top_rounded,
                            label: 'Выполняется…',
                          ),
                      ],
                      trailing: IconButton.filledTonal(
                        key: const ValueKey('downloads-refresh'),
                        tooltip: 'Обновить',
                        onPressed: controller.refresh,
                        style: IconButton.styleFrom(
                          backgroundColor: Colors.white.withValues(
                            alpha: isDark ? 0.14 : 0.42,
                          ),
                          foregroundColor: isDark
                              ? Colors.white
                              : scheme.onSurface,
                        ),
                        icon: const Icon(Icons.refresh_rounded),
                      ),
                    ),
                    if (state.error != null) ...[
                      const SizedBox(height: OmniSpace.md),
                      _Banner(
                        text: state.error!,
                        color: scheme.error,
                        icon: Icons.error_outline_rounded,
                      ),
                    ],
                    if (state.info != null) ...[
                      const SizedBox(height: OmniSpace.md),
                      _Banner(
                        text: state.info!,
                        color: scheme.primary,
                        icon: Icons.check_circle_outline_rounded,
                      ),
                    ],
                    const SizedBox(height: OmniSpace.lg),
                    _GlassCard(
                      icon: Icons.cloud_download_rounded,
                      title: 'Очередь загрузок',
                      subtitle: 'Форматы: auto / original / opus / mp3 / flac. Загрузки сохраняются в папку downloads и индексируются в медиатеке.',
                      child: state.items.isEmpty
                          ? const _EmptyState(
                              icon: Icons.cloud_download_outlined,
                              title: 'Загрузок пока нет',
                              message: 'Загрузок пока нет. Нажмите иконку загрузки у результата поиска.',
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (active.isNotEmpty) ...[
                                  _GroupLabel(
                                    icon: Icons.autorenew_rounded,
                                    label: 'Активные · ${active.length}',
                                  ),
                                  const SizedBox(height: OmniSpace.sm),
                                  for (final item in active)
                                    _DownloadRow(
                                      item: item,
                                      onDelete: () =>
                                          controller.removeDownload(item.id),
                                    ),
                                ],
                                if (active.isNotEmpty && done.isNotEmpty)
                                  const SizedBox(height: OmniSpace.sm),
                                if (done.isNotEmpty) ...[
                                  _GroupLabel(
                                    icon: Icons.task_alt_rounded,
                                    label: 'Готовые · ${done.length}',
                                  ),
                                  const SizedBox(height: OmniSpace.sm),
                                  for (final item in done)
                                    _DownloadRow(
                                      item: item,
                                      onDelete: () =>
                                          controller.removeDownload(item.id),
                                    ),
                                ],
                              ],
                            ),
                    ),
                    const SizedBox(height: OmniSpace.lg),
                    _GlassCard(
                      icon: Icons.sd_storage_rounded,
                      title: 'Хранилище и LRU-квота',
                      subtitle: 'Сканирование папок, контроль лимита и очистка самых старых файлов.',
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _FieldGrid(
                            minItemWidth: 260,
                            children: [
                              TextField(
                                key: const ValueKey('downloads-quota'),
                                controller: _quotaController,
                                keyboardType: TextInputType.number,
                                decoration: _fieldDecoration(
                                  context,
                                  label: 'Квота, МиБ',
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: OmniSpace.md),
                          Wrap(
                            spacing: OmniSpace.sm,
                            runSpacing: OmniSpace.sm,
                            children: [
                              _PrimaryButton(
                                key: const ValueKey('downloads-scan'),
                                onPressed: state.busy
                                    ? null
                                    : () => controller.scanStorage(
                                        quotaMb: _quotaMb,
                                      ),
                                icon: Icons.sd_storage_rounded,
                                label: 'Сканировать',
                              ),
                              _GhostButton(
                                key: const ValueKey('downloads-prune'),
                                onPressed: state.busy
                                    ? null
                                    : () => controller.pruneLru(
                                        quotaMb: _quotaMb,
                                      ),
                                icon: Icons.cleaning_services_rounded,
                                label: 'Очистить LRU',
                              ),
                            ],
                          ),
                          if (storage != null) ...[
                            const SizedBox(height: OmniSpace.lg),
                            _StorageUsage(storage: storage),
                          ],
                          if (state.pruned.isNotEmpty) ...[
                            const SizedBox(height: OmniSpace.md),
                            for (final path in state.pruned.take(20))
                              Padding(
                                padding: const EdgeInsets.only(
                                  bottom: OmniSpace.xxs,
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.delete_sweep_rounded,
                                      size: 15,
                                      color: _warningColor(context),
                                    ),
                                    const SizedBox(width: OmniSpace.xs),
                                    Expanded(
                                      child: Text(
                                        'Удалён: $path',
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: scheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                          const SizedBox(height: OmniSpace.lg),
                          _InsetPanel(
                            title: 'FLAC → Opus',
                            caption: 'Требуется установленный ffmpeg',
                            icon: Icons.compress_rounded,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _FieldGrid(
                                  minItemWidth: 220,
                                  children: [
                                    TextField(
                                      key: const ValueKey(
                                        'downloads-flac-source',
                                      ),
                                      controller: _flacSourceController,
                                      decoration: _fieldDecoration(
                                        context,
                                        label: 'Исходный FLAC',
                                      ),
                                    ),
                                    TextField(
                                      controller: _flacOutputController,
                                      decoration: _fieldDecoration(
                                        context,
                                        label: 'Папка результата',
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: OmniSpace.md),
                                Wrap(
                                  spacing: OmniSpace.sm,
                                  runSpacing: OmniSpace.sm,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    _GhostButton(
                                      key: const ValueKey('downloads-compress'),
                                      onPressed: state.busy
                                          ? null
                                          : () => controller.compressFlac(
                                              _flacSourceController.text,
                                              _flacOutputController.text,
                                            ),
                                      icon: Icons.compress_rounded,
                                      label: 'Сжать',
                                    ),
                                  ],
                                ),
                                const SizedBox(height: OmniSpace.sm),
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Icon(
                                      ffmpegAvailable
                                          ? Icons.check_circle_rounded
                                          : Icons.warning_amber_rounded,
                                      size: 16,
                                      color: ffmpegAvailable
                                          ? _successColor(context)
                                          : _warningColor(context),
                                    ),
                                    const SizedBox(width: OmniSpace.xs),
                                    Expanded(
                                      child: Text(
                                        ffmpegAvailable
                                            ? 'ffmpeg: найден (${ref.read(coreBridgeProvider).ffmpegPath() ?? 'PATH'})'
                                            : 'ffmpeg: не найден — установите ffmpeg и добавьте в PATH (транскодирование FLAC→Opus невозможно без него).',
                                        key: const ValueKey(
                                          'downloads-ffmpeg-status',
                                        ),
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          height: 1.35,
                                          color: scheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                if (state.compressedPath != null) ...[
                                  const SizedBox(height: OmniSpace.sm),
                                  _ResultLine(
                                    icon: Icons.audio_file_rounded,
                                    text: 'Результат: ${state.compressedPath}',
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: OmniSpace.lg),
                    _GlassCard(
                      icon: Icons.fact_check_rounded,
                      title: 'Аудит медиатеки',
                      subtitle: 'Дубликаты по ISRC/пути и проблемы: отсутствующие файлы, неполные теги.',
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Align(
                            alignment: Alignment.centerLeft,
                            child: _PrimaryButton(
                              key: const ValueKey('downloads-audit'),
                              onPressed: state.busy
                                  ? null
                                  : controller.auditLibrary,
                              icon: Icons.fact_check_rounded,
                              label: 'Запустить аудит',
                            ),
                          ),
                          if (audit != null) ...[
                            const SizedBox(height: OmniSpace.lg),
                            Wrap(
                              spacing: OmniSpace.sm,
                              runSpacing: OmniSpace.sm,
                              children: [
                                _StatTile(
                                  icon: Icons.library_music_rounded,
                                  label: 'Треков',
                                  value: '${audit.totalTracks}',
                                ),
                                _StatTile(
                                  icon: Icons.copy_all_rounded,
                                  label: 'Групп дубликатов',
                                  value: '${audit.duplicates.length}',
                                ),
                                _StatTile(
                                  icon: Icons.report_problem_rounded,
                                  label: 'Проблем',
                                  value: '${audit.issues.length}',
                                ),
                              ],
                            ),
                            if (audit.duplicates.isNotEmpty) ...[
                              const SizedBox(height: OmniSpace.md),
                              _GroupLabel(
                                icon: Icons.copy_all_rounded,
                                label: 'Дубликаты',
                              ),
                              const SizedBox(height: OmniSpace.xs),
                              for (final group in audit.duplicates.take(10))
                                _AuditRow(
                                  color: _warningColor(context),
                                  text:
                                      'Дубликат ${group.key} (${group.reason}): ${group.trackIds.join(', ')}',
                                ),
                            ],
                            if (audit.issues.isNotEmpty) ...[
                              const SizedBox(height: OmniSpace.md),
                              _GroupLabel(
                                icon: Icons.report_problem_rounded,
                                label: 'Проблемы',
                              ),
                              const SizedBox(height: OmniSpace.xs),
                              for (final issue in audit.issues.take(20))
                                _AuditRow(
                                  color: _warningColor(context),
                                  text:
                                      '${issue.issue}: ${issue.path ?? issue.trackId}',
                                ),
                            ],
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: OmniSpace.lg),
                    _GlassCard(
                      icon: Icons.graphic_eq_rounded,
                      title: 'Рингтон из трека',
                      subtitle:
                          'Waveform (пики) и вырезка WAV с fade-in/fade-out.',
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _FieldGrid(
                            minItemWidth: 260,
                            children: [
                              TextField(
                                key: const ValueKey(
                                  'downloads-ringtone-source',
                                ),
                                controller: _ringtoneSourceController,
                                decoration: _fieldDecoration(
                                  context,
                                  label: 'Исходный аудиофайл',
                                ),
                              ),
                              TextField(
                                controller: _ringtoneOutputController,
                                decoration: _fieldDecoration(
                                  context,
                                  label: 'Выходной WAV',
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: OmniSpace.sm),
                          _FieldGrid(
                            minItemWidth: 150,
                            children: [
                              TextField(
                                controller: _ringtoneStartController,
                                keyboardType: TextInputType.number,
                                decoration: _fieldDecoration(
                                  context,
                                  label: 'Старт, мс',
                                ),
                              ),
                              TextField(
                                controller: _ringtoneEndController,
                                keyboardType: TextInputType.number,
                                decoration: _fieldDecoration(
                                  context,
                                  label: 'Конец, мс',
                                ),
                              ),
                              TextField(
                                controller: _ringtoneFadeInController,
                                keyboardType: TextInputType.number,
                                decoration: _fieldDecoration(
                                  context,
                                  label: 'Fade-in',
                                ),
                              ),
                              TextField(
                                controller: _ringtoneFadeOutController,
                                keyboardType: TextInputType.number,
                                decoration: _fieldDecoration(
                                  context,
                                  label: 'Fade-out',
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: OmniSpace.md),
                          Wrap(
                            spacing: OmniSpace.sm,
                            runSpacing: OmniSpace.sm,
                            children: [
                              _GhostButton(
                                key: const ValueKey(
                                  'downloads-ringtone-waveform',
                                ),
                                onPressed: () => controller.ringtoneWaveform(
                                  _ringtoneSourceController.text,
                                ),
                                icon: Icons.graphic_eq_rounded,
                                label: 'Waveform',
                              ),
                              _PrimaryButton(
                                key: const ValueKey('downloads-ringtone-cut'),
                                onPressed: () => controller.ringtoneCut(
                                  sourcePath: _ringtoneSourceController.text,
                                  outputPath: _ringtoneOutputController.text,
                                  startMs:
                                      int.tryParse(
                                        _ringtoneStartController.text,
                                      ) ??
                                      0,
                                  endMs:
                                      int.tryParse(
                                        _ringtoneEndController.text,
                                      ) ??
                                      30000,
                                  fadeInMs:
                                      int.tryParse(
                                        _ringtoneFadeInController.text,
                                      ) ??
                                      0,
                                  fadeOutMs:
                                      int.tryParse(
                                        _ringtoneFadeOutController.text,
                                      ) ??
                                      0,
                                ),
                                icon: Icons.content_cut_rounded,
                                label: 'Вырезать рингтон',
                              ),
                            ],
                          ),
                          if (state.waveform != null) ...[
                            const SizedBox(height: OmniSpace.md),
                            _WaveformPreview(peaks: state.waveform!),
                            const SizedBox(height: OmniSpace.xs),
                            Text(
                              'Пиков: ${state.waveform!.length} · максимум: ${state.waveform!.isEmpty ? 0 : state.waveform!.reduce((a, b) => a > b ? a : b).toStringAsFixed(3)}',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                          if (state.ringtoneBytes != null) ...[
                            const SizedBox(height: OmniSpace.sm),
                            _ResultLine(
                              icon: Icons.audiotrack_rounded,
                              text: 'WAV: ${formatBytes(state.ringtoneBytes!)}',
                            ),
                          ],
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

class _PageHero extends StatelessWidget {
  const _PageHero({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.chips = const [],
    this.trailing,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final List<Widget> chips;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    final block = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white.withValues(alpha: isDark ? 0.14 : 0.42),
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
    );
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
            child: LayoutBuilder(
              builder: (context, constraints) {
                if (trailing == null) return block;
                if (constraints.maxWidth < 520) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      block,
                      const SizedBox(height: OmniSpace.md),
                      trailing!,
                    ],
                  );
                }
                return Row(
                  children: [
                    Expanded(child: block),
                    const SizedBox(width: OmniSpace.lg),
                    trailing!,
                  ],
                );
              },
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

class _InsetPanel extends StatelessWidget {
  const _InsetPanel({
    required this.title,
    required this.caption,
    required this.icon,
    required this.child,
  });

  final String title;
  final String caption;
  final IconData icon;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : scheme.onSurface;
    return Container(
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
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(icon, size: 17, color: scheme.primary),
              const SizedBox(width: OmniSpace.sm),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: foreground,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            caption,
            style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: OmniSpace.md),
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
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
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
        ),
      ),
    );
  }
}

class _GroupLabel extends StatelessWidget {
  const _GroupLabel({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(icon, size: 14, color: scheme.onSurfaceVariant),
        const SizedBox(width: OmniSpace.xs),
        Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.3,
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _DownloadRow extends StatelessWidget {
  const _DownloadRow({required this.item, required this.onDelete});

  final DbDownload item;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final artists = _artistsOf(item);
    final seed = _artworkSeed('${item.title}|${item.sourceId ?? ''}');
    final done = item.status == 'done';
    final failed = item.status == 'failed';
    final statusColor = done
        ? _successColor(context)
        : failed
        ? scheme.error
        : scheme.primary;
    final statusLabel = done
        ? 'Готово'
        : failed
        ? 'Ошибка'
        : item.status == 'pending'
        ? 'В очереди'
        : item.status;
    final ratio = item.totalBytes > 0
        ? (item.progressBytes / item.totalBytes).clamp(0.0, 1.0)
        : 0.0;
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
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(OmniRadii.md),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: OmniPalette.aurora(seed),
              ),
            ),
            child: const Icon(
              Icons.music_note_rounded,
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
                  item.title,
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
                  '${artists.isEmpty ? 'Неизвестный исполнитель' : artists.join(', ')} · ${item.format} · ${item.quality}'
                  '${item.error == null ? '' : ' · ${item.error}'}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.35,
                    color: item.error == null
                        ? scheme.onSurfaceVariant
                        : scheme.error,
                  ),
                ),
                if (!done) ...[
                  const SizedBox(height: OmniSpace.sm),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(OmniRadii.pill),
                    child: LinearProgressIndicator(
                      value: ratio,
                      minHeight: 6,
                      backgroundColor: isDark
                          ? Colors.white.withValues(alpha: 0.08)
                          : Colors.black.withValues(alpha: 0.06),
                      color: statusColor,
                    ),
                  ),
                  if (item.totalBytes > 0) ...[
                    const SizedBox(height: 4),
                    Text(
                      '${formatBytes(BigInt.from(item.progressBytes))} / ${formatBytes(BigInt.from(item.totalBytes))}',
                      style: TextStyle(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ],
            ),
          ),
          const SizedBox(width: OmniSpace.sm),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            decoration: BoxDecoration(
              color: statusColor.withValues(alpha: 0.16),
              borderRadius: OmniRadii.pillAll,
            ),
            child: Text(
              statusLabel,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: statusColor,
              ),
            ),
          ),
          IconButton(
            key: ValueKey('downloads-delete-${item.id}'),
            tooltip: 'Удалить запись',
            visualDensity: VisualDensity.compact,
            onPressed: onDelete,
            icon: Icon(
              Icons.delete_outline_rounded,
              size: 20,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _StorageUsage extends StatelessWidget {
  const _StorageUsage({required this.storage});

  final rust.StorageReport storage;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final BigInt cache = storage.cacheBytes;
    final BigInt downloads = storage.downloadsBytes;
    final BigInt recordings = storage.recordingsBytes;
    final BigInt covers = storage.coversBytes;
    final BigInt db = storage.dbBytes;
    final BigInt quota = storage.quotaBytes;
    final used = cache + downloads + recordings + covers + db;
    final ratio = quota > BigInt.zero
        ? (used.toDouble() / quota.toDouble()).clamp(0.0, 1.0)
        : 0.0;
    final overQuota = quota > BigInt.zero && used > quota;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: OmniSpace.sm,
          runSpacing: OmniSpace.sm,
          children: [
            _StatTile(
              icon: Icons.bolt_rounded,
              label: 'Кэш',
              value: formatBytes(cache),
            ),
            _StatTile(
              icon: Icons.download_rounded,
              label: 'Загрузки',
              value: formatBytes(downloads),
            ),
            _StatTile(
              icon: Icons.fiber_manual_record_rounded,
              label: 'Записи',
              value: formatBytes(recordings),
            ),
            _StatTile(
              icon: Icons.image_rounded,
              label: 'Обложки',
              value: formatBytes(covers),
            ),
            _StatTile(
              icon: Icons.storage_rounded,
              label: 'БД',
              value: formatBytes(db),
            ),
            _StatTile(
              icon: Icons.tune_rounded,
              label: 'Квота',
              value: formatBytes(quota),
            ),
          ],
        ),
        const SizedBox(height: OmniSpace.md),
        ClipRRect(
          borderRadius: BorderRadius.circular(OmniRadii.pill),
          child: LinearProgressIndicator(
            value: ratio,
            minHeight: 8,
            backgroundColor: isDark
                ? Colors.white.withValues(alpha: 0.08)
                : Colors.black.withValues(alpha: 0.06),
            color: overQuota ? scheme.error : scheme.primary,
          ),
        ),
        const SizedBox(height: OmniSpace.xs),
        Text(
          'Занято ${formatBytes(used)} из ${formatBytes(quota)} · ${(ratio * 100).round()}%',
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: overQuota ? scheme.error : scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _StatTile extends StatelessWidget {
  const _StatTile({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.04)
            : scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(OmniRadii.md),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.06)
              : Colors.black.withValues(alpha: 0.05),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: scheme.primary),
          const SizedBox(width: OmniSpace.sm),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              Text(
                value,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  color: isDark ? Colors.white : scheme.onSurface,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _AuditRow extends StatelessWidget {
  const _AuditRow({required this.color, required this.text});

  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: OmniSpace.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(shape: BoxShape.circle, color: color),
            ),
          ),
          const SizedBox(width: OmniSpace.sm),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 11.5,
                height: 1.35,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ResultLine extends StatelessWidget {
  const _ResultLine({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: _successColor(context)),
        const SizedBox(width: OmniSpace.xs),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 11.5,
              height: 1.35,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}

class _FieldGrid extends StatelessWidget {
  const _FieldGrid({required this.children, this.minItemWidth = 220});

  final List<Widget> children;
  final double minItemWidth;

  @override
  Widget build(BuildContext context) {
    const spacing = OmniSpace.sm;
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        final columns = (maxWidth / minItemWidth).floor().clamp(1, 4);
        final width = (maxWidth - spacing * (columns - 1)) / columns;
        return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: [
            for (final child in children)
              SizedBox(width: math.max(0, width - 0.01), child: child),
          ],
        );
      },
    );
  }
}

class _WaveformPreview extends StatelessWidget {
  const _WaveformPreview({required this.peaks});

  final List<double> peaks;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      height: 64,
      padding: const EdgeInsets.symmetric(horizontal: OmniSpace.sm),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? Colors.white.withValues(alpha: 0.04)
            : scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(OmniRadii.md),
        border: Border.all(color: scheme.primary.withValues(alpha: 0.18)),
      ),
      child: CustomPaint(
        painter: _WaveformPainter(
          peaks: peaks,
          color: scheme.primary,
          secondary: scheme.secondary,
        ),
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _WaveformPainter extends CustomPainter {
  const _WaveformPainter({
    required this.peaks,
    required this.color,
    required this.secondary,
  });

  final List<double> peaks;
  final Color color;
  final Color secondary;

  @override
  void paint(Canvas canvas, Size size) {
    if (peaks.isEmpty) return;
    final paint = Paint()
      ..shader = LinearGradient(colors: [color, secondary])
          .createShader(Rect.fromLTWH(0, 0, size.width, size.height));
    final count = math.min(peaks.length, 128);
    final step = size.width / count;
    final barWidth = math.max(1.5, step * 0.55);
    final middle = size.height / 2;
    for (var i = 0; i < count; i++) {
      final value = peaks[(i * peaks.length / count).floor()].abs().clamp(
        0.0,
        1.0,
      );
      final half = math.max(2.0, value * (size.height / 2 - 4));
      final left = i * step + (step - barWidth) / 2;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(left, middle - half, barWidth, half * 2),
          Radius.circular(barWidth / 2),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _WaveformPainter oldDelegate) =>
      oldDelegate.peaks != peaks ||
      oldDelegate.color != color ||
      oldDelegate.secondary != secondary;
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
