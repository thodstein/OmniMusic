import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/core_bridge.dart';
import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';
import '../../core/providers.dart';
import '../library/track_features_autofill.dart';
import '../vpn/vpn_controller.dart';

class DiagnosticsPage extends ConsumerStatefulWidget {
  const DiagnosticsPage({super.key});

  @override
  ConsumerState<DiagnosticsPage> createState() => _DiagnosticsPageState();
}

class _DiagnosticsPageState extends ConsumerState<DiagnosticsPage> {
  List<String> _logs = const [];
  String? _selectedLog;
  String? _selectedContent;
  String? _error;
  bool _loading = false;
  String _coreVersion = '—';
  Map<String, dynamic> _ytm = const {};
  String? _clashJson;
  String? _clashError;
  bool _clashBusy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final bridge = ref.read(coreBridgeProvider);
      final dir = ref.read(crashLogDirProvider);
      final logs = await bridge.listCrashLogs(dir);
      var ytm = const <String, dynamic>{};
      try {
        final raw = bridge.ytmDiagnosticsJson();
        if (raw.trim().isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            ytm = decoded.cast<String, dynamic>();
          }
        }
      } catch (_) {
        // Diagnostics are best-effort; malformed counters never break the screen.
      }
      if (!mounted) return;
      setState(() {
        _logs = logs;
        _ytm = ytm;
        _coreVersion = bridge.coreVersion();
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  Future<void> _resetYtm() async {
    try {
      ref.read(coreBridgeProvider).resetYtmDiagnostics();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
      return;
    }
    await _refresh();
  }

  Future<void> _loadClash() async {
    setState(() {
      _clashBusy = true;
      _clashError = null;
    });
    try {
      final raw = await ref.read(coreBridgeProvider).vpnClashSnapshot();
      final decoded = jsonDecode(raw);
      final pretty = const JsonEncoder.withIndent('  ').convert(decoded);
      if (!mounted) return;
      setState(() {
        _clashJson = pretty;
        _clashBusy = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _clashError = error.toString();
        _clashBusy = false;
      });
    }
  }

  Future<void> _openLog(String name) async {
    try {
      final content = await ref
          .read(coreBridgeProvider)
          .readCrashLog(ref.read(crashLogDirProvider), name);
      if (!mounted) return;
      setState(() {
        _selectedLog = name;
        _selectedContent = content;
      });
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (_) =>
            _LogSheet(name: name, content: content, onCopy: _copySelectedLog),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    }
  }

  Future<void> _copySelectedLog() async {
    final content = _selectedContent;
    if (content == null) return;
    await Clipboard.setData(ClipboardData(text: content));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.tr('Лог скопирован в буфер обмена'))),
    );
  }

  @override
  Widget build(BuildContext context) {
    final vpn = ref.watch(vpnControllerProvider);
    final logsDir = ref.watch(crashLogDirProvider);
    final autofill = ref.watch(trackFeaturesAutofillProvider);
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        actions: [
          IconButton(
            key: const ValueKey('diagnostics-refresh'),
            tooltip: context.tr('Обновить'),
            onPressed: _loading ? null : _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final side = math.max(OmniSpace.lg, (constraints.maxWidth - 840) / 2);
          return ListView(
            key: const PageStorageKey('diagnostics-scroll'),
            scrollCacheExtent: const ScrollCacheExtent.pixels(800),
            padding: EdgeInsets.fromLTRB(
              side,
              OmniSpace.sm,
              side,
              OmniSpace.huge,
            ),
            children: [
              const _DiagnosticsHero(),
              const SizedBox(height: OmniSpace.md),
              _GlassCard(
                padding: const EdgeInsets.all(OmniSpace.md),
                child: Wrap(
                  spacing: OmniSpace.sm,
                  runSpacing: OmniSpace.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _InfoPill(label: 'Rust core', value: _coreVersion),
                    _InfoPill(label: 'VPN', value: vpn.status.state.name),
                    _InfoPill(
                      label: context.tr('Узлов'),
                      value: '${vpn.nodes.length}',
                    ),
                    _InfoPill(
                      label: context.tr('Порт'),
                      value: '${vpn.status.proxyPort}',
                    ),
                    _InfoPill(
                      label: context.tr('Логи'),
                      value: logsDir,
                      maxWidth: 220,
                    ),
                  ],
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: OmniSpace.md),
                _Banner(text: _error!, color: scheme.error),
              ],
              _SectionLabel(context.tr('VPN · Clash API (только чтение)')),
              _GlassCard(
                padding: const EdgeInsets.all(OmniSpace.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.tr(
                        'Трафик, активные соединения и группы прокси из loopback-контроллера sing-box. Запросы только GET (чтение).',
                      ),
                      style: TextStyle(
                        fontSize: 11.5,
                        color: scheme.onSurfaceVariant,
                        height: 1.35,
                      ),
                    ),
                    const SizedBox(height: OmniSpace.sm),
                    Wrap(
                      spacing: OmniSpace.sm,
                      children: [
                        OutlinedButton.icon(
                          key: const ValueKey('diagnostics-clash-refresh'),
                          onPressed: _clashBusy ? null : _loadClash,
                          icon: const Icon(Icons.speed_rounded, size: 16),
                          label: Text(
                            _clashBusy
                                ? context.tr('Загрузка…')
                                : context.tr('Проверить Clash API'),
                          ),
                        ),
                      ],
                    ),
                    if (_clashError != null) ...[
                      const SizedBox(height: OmniSpace.xs),
                      Text(
                        _clashError!,
                        style: TextStyle(fontSize: 11.5, color: scheme.error),
                      ),
                    ],
                    if (_clashJson != null) ...[
                      const SizedBox(height: OmniSpace.sm),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(OmniSpace.sm),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.30),
                          borderRadius: BorderRadius.circular(OmniRadii.md),
                        ),
                        child: SelectableText(
                          _clashJson!,
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 10.5,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              _SectionLabel(context.tr('Отчёты об ошибках')),
              Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(OmniRadii.sm + 2),
                      color: scheme.primary.withValues(alpha: 0.16),
                    ),
                    child: Icon(
                      Icons.bug_report_rounded,
                      size: 17,
                      color: scheme.primary,
                    ),
                  ),
                  const SizedBox(width: OmniSpace.sm),
                  Expanded(
                    child: Text(
                      context.tr('Локальные отчёты об ошибках'),
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 16,
                        letterSpacing: -0.2,
                      ),
                    ),
                  ),
                  if (_logs.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: OmniSpace.sm,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.primary.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(OmniRadii.pill),
                      ),
                      child: Text(
                        '${_logs.length}',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: scheme.primary,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: OmniSpace.sm),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.all(OmniSpace.xl),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (_logs.isEmpty)
                _GlassCard(
                  padding: const EdgeInsets.all(OmniSpace.lg),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.verified_user_rounded,
                        size: 20,
                        color: scheme.secondary,
                      ),
                      const SizedBox(width: OmniSpace.sm),
                      Expanded(
                        child: Text(
                          context.tr(
                            'Краш-логов нет — это хорошо. Flutter-ошибки, необработанные ошибки зоны и Rust panic пишутся сюда автоматически.',
                          ),
                          style: TextStyle(
                            color: scheme.onSurfaceVariant,
                            height: 1.4,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              else
                for (final log in _logs)
                  _LogTile(
                    name: log,
                    selected: _selectedLog == log,
                    onTap: () => _openLog(log),
                  ),
              const SizedBox(height: OmniSpace.lg),
              _SectionLabel(context.tr('YouTube Music (InnerTube + зеркала)')),
              _GlassCard(
                padding: const EdgeInsets.all(OmniSpace.md),
                child: _YtmDiagnostics(
                  data: _ytm,
                  onReset: _loading ? null : _resetYtm,
                ),
              ),
              const SizedBox(height: OmniSpace.lg),
              _SectionLabel(
                context.tr('Анализ треков (BPM · Camelot · энергия)'),
              ),
              _GlassCard(
                padding: const EdgeInsets.all(OmniSpace.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      autofill.running
                          ? context.trArgs('Анализ в фоне: {0}/{1}', [
                              autofill.processed,
                              autofill.total,
                            ])
                          : context.tr('Очередь анализа пуста'),
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: OmniSpace.xs),
                    if (autofill.running)
                      LinearProgressIndicator(
                        value: autofill.total == 0
                            ? null
                            : (autofill.processed / autofill.total).clamp(
                                0.0,
                                1.0,
                              ),
                      ),
                    const SizedBox(height: OmniSpace.xs),
                    Text(
                      context.trArgs('Проанализировано: {0} · ошибок: {1}', [
                        autofill.analyzed,
                        autofill.failed,
                      ]),
                      style: TextStyle(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    if (autofill.lastError != null) ...[
                      const SizedBox(height: OmniSpace.xs),
                      Text(
                        autofill.lastError!,
                        style: TextStyle(fontSize: 11, color: scheme.error),
                      ),
                    ],
                    const SizedBox(height: OmniSpace.sm),
                    Wrap(
                      spacing: OmniSpace.sm,
                      runSpacing: OmniSpace.xs,
                      children: [
                        OutlinedButton.icon(
                          key: const ValueKey('diagnostics-fill-features'),
                          onPressed: autofill.running
                              ? null
                              : () => ref
                                    .read(
                                      trackFeaturesAutofillProvider.notifier,
                                    )
                                    .fillMissing(),
                          icon: const Icon(Icons.auto_graph_rounded, size: 16),
                          label: Text(context.tr('Заполнить анализ')),
                        ),
                        OutlinedButton.icon(
                          key: const ValueKey('diagnostics-clear-spectrum'),
                          onPressed: () {
                            ref.read(coreBridgeProvider).spectrumClearCache();
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(context.tr('Кэш спектра очищен')),
                              ),
                            );
                          },
                          icon: const Icon(Icons.memory_rounded, size: 16),
                          label: Text(context.tr('Очистить кэш спектра')),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _YtmDiagnostics extends StatelessWidget {
  const _YtmDiagnostics({required this.data, required this.onReset});

  final Map<String, dynamic> data;
  final VoidCallback? onReset;

  int _int(String key) {
    final value = data[key];
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value) ?? 0;
    return 0;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final clients = data['clients'] is List
        ? (data['clients'] as List).whereType<Map>()
        : const <Map>[];
    final mirrors = data['mirrors'] is List
        ? (data['mirrors'] as List).whereType<Map>()
        : const <Map>[];
    final egressAvailable = data['egress_available'] != false;
    final cooldown = _int('egress_cooldown_remaining_ms');
    final lastError = (data['last_error'] ?? '').toString();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: OmniSpace.xs,
          runSpacing: OmniSpace.xs,
          children: [
            _InfoPill(
              label: 'Egress',
              value: egressAvailable
                  ? context.tr('доступен')
                  : context.trArgs('пауза {0} мс', [cooldown]),
            ),
            _InfoPill(
              label: 'InnerTube',
              value: '${_int('innertube_attempts')}',
            ),
            _InfoPill(label: 'OK', value: '${_int('innertube_successes')}'),
            _InfoPill(
              label: context.tr('Ошибки'),
              value: '${_int('innertube_failures')}',
            ),
            _InfoPill(
              label: context.tr('Зеркала'),
              value: '${_int('mirror_attempts')}',
            ),
            _InfoPill(
              label: context.tr('Победы'),
              value: '${_int('mirror_wins')}',
            ),
            _InfoPill(
              label: context.tr('Ошибки зеркал'),
              value: '${_int('mirror_failures')}',
            ),
            _InfoPill(
              label: context.tr('Egress ошибки'),
              value: '${_int('egress_failures')}',
            ),
          ],
        ),
        if (clients.isNotEmpty) ...[
          const SizedBox(height: OmniSpace.sm),
          Text(
            context.tr('InnerTube-клиенты'),
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: scheme.onSurfaceVariant,
            ),
          ),
          for (final client in clients) ...[
            const SizedBox(height: OmniSpace.xs),
            Text(
              '${context.trArgs('{0} · попытки {1} · OK {2} · ошибки {3}', [client['name'] ?? '?', client['attempts'] ?? 0, client['successes'] ?? 0, client['failures'] ?? 0])}'
              '${(client['cooldown_remaining_ms'] ?? 0) != 0 ? context.trArgs(' · пауза {0} мс', [client['cooldown_remaining_ms']]) : ''}'
              '${(client['last_error'] ?? '').toString().isNotEmpty ? ' · ${client['last_error']}' : ''}',
              style: const TextStyle(fontSize: 11, height: 1.35),
            ),
          ],
        ],
        if (mirrors.isNotEmpty) ...[
          const SizedBox(height: OmniSpace.sm),
          Text(
            context.tr('Зеркала Piped/Invidious'),
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: scheme.onSurfaceVariant,
            ),
          ),
          for (final mirror in mirrors) ...[
            const SizedBox(height: OmniSpace.xs),
            Text(
              context.trArgs(
                '{0} · {1} · попытки {2} · победы {3} · ошибки {4}',
                [
                  mirror['kind'] ?? '?',
                  mirror['mirror'] ?? '?',
                  mirror['attempts'] ?? 0,
                  mirror['wins'] ?? 0,
                  mirror['failures'] ?? 0,
                ],
              ),
              style: const TextStyle(fontSize: 11, height: 1.35),
            ),
          ],
        ],
        if (lastError.isNotEmpty) ...[
          const SizedBox(height: OmniSpace.xs),
          Text(
            context.trArgs('Последняя ошибка: {0}', [lastError]),
            style: TextStyle(fontSize: 11, color: scheme.error),
          ),
        ],
        const SizedBox(height: OmniSpace.sm),
        Wrap(
          spacing: OmniSpace.sm,
          runSpacing: OmniSpace.xs,
          children: [
            OutlinedButton.icon(
              key: const ValueKey('diagnostics-ytm-refresh'),
              onPressed: onReset == null ? null : () => onReset!(),
              icon: const Icon(Icons.restart_alt_rounded, size: 16),
              label: Text(context.tr('Сбросить счётчики YTM')),
            ),
          ],
        ),
      ],
    );
  }
}

class _InfoPill extends StatelessWidget {
  const _InfoPill({
    required this.label,
    required this.value,
    this.maxWidth = 190,
  });

  final String label;
  final String value;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(OmniRadii.pill),
        border: Border.all(color: _cardBorder(context)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$label · ',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: scheme.onSurfaceVariant,
            ),
          ),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}

class _LogSheet extends StatelessWidget {
  const _LogSheet({
    required this.name,
    required this.content,
    required this.onCopy,
  });

  final String name;
  final String content;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = _isDark(context);
    return SafeArea(
      top: false,
      child: Container(
        key: const ValueKey('diagnostics-log-sheet'),
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.82,
        ),
        margin: const EdgeInsets.all(OmniSpace.sm),
        padding: const EdgeInsets.fromLTRB(
          OmniSpace.xl,
          OmniSpace.md,
          OmniSpace.xl,
          OmniSpace.xl,
        ),
        decoration: BoxDecoration(
          color: dark ? const Color(0xFF0E121C) : scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(OmniRadii.hero),
          border: Border.all(color: _cardBorder(context)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: OmniSpace.md),
                decoration: BoxDecoration(
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(OmniRadii.pill),
                ),
              ),
            ),
            Row(
              children: [
                Icon(
                  Icons.description_outlined,
                  size: 18,
                  color: scheme.primary,
                ),
                const SizedBox(width: OmniSpace.xs),
                Expanded(
                  child: Text(
                    name,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  key: const ValueKey('diagnostics-copy-log'),
                  tooltip: context.tr('Скопировать'),
                  onPressed: onCopy,
                  icon: const Icon(Icons.copy_rounded, size: 18),
                ),
              ],
            ),
            const SizedBox(height: OmniSpace.xs),
            Flexible(
              child: SingleChildScrollView(
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(OmniSpace.md),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0B0F17)
                        .withValues(alpha: dark ? 0.85 : 0.06),
                    borderRadius: BorderRadius.circular(OmniRadii.lg),
                    border: Border.all(color: _cardBorder(context)),
                  ),
                  child: SelectableText(
                    content,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11.5,
                      height: 1.35,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

bool _isDark(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark;

Color _cardBorder(BuildContext context) {
  final dark = _isDark(context);
  return dark
      ? Colors.white.withValues(alpha: 0.08)
      : Colors.black.withValues(alpha: 0.08);
}

class _DiagnosticsHero extends StatelessWidget {
  const _DiagnosticsHero();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = _isDark(context);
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
              isDark ? 0.40 : 0.24,
            )!,
            Color.lerp(
              scheme.surfaceContainerHigh,
              const Color(0xFF1D2B4D),
              isDark ? 0.48 : 0.16,
            )!,
            Color.lerp(
              scheme.surfaceContainerHigh,
              scheme.secondary,
              isDark ? 0.28 : 0.18,
            )!,
          ],
        ),
        border: Border.all(color: foreground.withValues(alpha: 0.12)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned(
            right: -30,
            top: -44,
            child: IgnorePointer(
              child: Container(
                width: 132,
                height: 132,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withValues(alpha: 0.06),
                ),
              ),
            ),
          ),
          Positioned(
            right: 16,
            bottom: -18,
            child: IgnorePointer(
              child: Icon(
                Icons.health_and_safety_rounded,
                size: 96,
                color: Colors.white.withValues(alpha: 0.08),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: OmniSpace.xl,
              vertical: OmniSpace.lg,
            ),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white.withValues(alpha: 0.14),
                  ),
                  child: const Icon(
                    Icons.health_and_safety_rounded,
                    size: 21,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(width: OmniSpace.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        context.tr('Здоровье и краш-логи'),
                        style: TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.5,
                          height: 1.1,
                          color: foreground,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        context.tr('Ядро, VPN и локальные отчёты об ошибках'),
                        style: TextStyle(
                          fontSize: 12.5,
                          color: foreground.withValues(alpha: 0.78),
                        ),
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

class _LogTile extends StatelessWidget {
  const _LogTile({
    required this.name,
    required this.selected,
    required this.onTap,
  });

  final String name;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = _isDark(context);
    final tint = selected ? scheme.primary : scheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.only(bottom: OmniSpace.xs),
      child: Material(
        color: selected
            ? scheme.primary.withValues(alpha: 0.12)
            : Colors.white.withValues(alpha: isDark ? 0.05 : 0.72),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(OmniRadii.lg),
          side: BorderSide(
            color: selected
                ? scheme.primary.withValues(alpha: 0.35)
                : _cardBorder(context),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: OmniSpace.md,
              vertical: OmniSpace.sm,
            ),
            child: Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(OmniRadii.md),
                    color: tint.withValues(alpha: 0.15),
                  ),
                  child: Icon(Icons.bug_report_rounded, size: 19, color: tint),
                ),
                const SizedBox(width: OmniSpace.md),
                Expanded(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: selected ? scheme.primary : scheme.onSurface,
                    ),
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 20,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        OmniSpace.xs,
        OmniSpace.lg,
        OmniSpace.xs,
        OmniSpace.sm,
      ),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 12,
            decoration: BoxDecoration(
              color: scheme.primary,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: OmniSpace.sm),
          Text(
            text.toUpperCase(),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.8,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _GlassCard extends StatelessWidget {
  const _GlassCard({
    this.padding = const EdgeInsets.all(OmniSpace.xl),
    required this.child,
  });

  final EdgeInsetsGeometry padding;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final isDark = _isDark(context);
    return Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.white.withValues(alpha: isDark ? 0.075 : 0.82),
            Colors.white.withValues(alpha: isDark ? 0.045 : 0.66),
          ],
        ),
        borderRadius: BorderRadius.circular(OmniRadii.xxl),
        border: Border.all(color: _cardBorder(context)),
      ),
      child: child,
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
      width: double.infinity,
      padding: const EdgeInsets.all(OmniSpace.md),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(OmniRadii.lg),
        border: Border.all(color: color.withValues(alpha: 0.22)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline_rounded, size: 18, color: color),
          const SizedBox(width: OmniSpace.sm),
          Expanded(
            child: Text(
              context.tr(text),
              style: const TextStyle(fontSize: 12.2),
            ),
          ),
        ],
      ),
    );
  }
}
