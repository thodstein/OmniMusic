import 'dart:math' as math;

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/core_bridge.dart';
import '../../core/omni_tokens.dart';
import '../../core/providers.dart';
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
      if (!mounted) return;
      setState(() {
        _logs = logs;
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
      const SnackBar(content: Text('Лог скопирован в буфер обмена')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final vpn = ref.watch(vpnControllerProvider);
    final logsDir = ref.watch(crashLogDirProvider);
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
            tooltip: 'Обновить',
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
                    _InfoPill(label: 'Узлов', value: '${vpn.nodes.length}'),
                    _InfoPill(label: 'Порт', value: '${vpn.status.proxyPort}'),
                    _InfoPill(label: 'Логи', value: logsDir, maxWidth: 220),
                  ],
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: OmniSpace.md),
                _Banner(text: _error!, color: scheme.error),
              ],
              const _SectionLabel('Отчёты об ошибках'),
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
                  const Expanded(
                    child: Text(
                      'Локальные отчёты об ошибках',
                      style: TextStyle(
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
                          'Краш-логов нет — это хорошо. Flutter-ошибки, необработанные ошибки зоны и Rust panic пишутся сюда автоматически.',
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
            ],
          );
        },
      ),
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
                  tooltip: 'Скопировать',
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
                        'Здоровье и краш-логи',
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
                        'Ядро, VPN и локальные отчёты об ошибках',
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
          Expanded(child: Text(text, style: const TextStyle(fontSize: 12.2))),
        ],
      ),
    );
  }
}
