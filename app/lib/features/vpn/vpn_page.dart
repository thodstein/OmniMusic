import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';
import '../../src/rust/api.dart' as rust;
import 'vpn_controller.dart';

class VpnPage extends ConsumerStatefulWidget {
  const VpnPage({super.key});

  @override
  ConsumerState<VpnPage> createState() => _VpnPageState();
}

class _VpnPageState extends ConsumerState<VpnPage> {
  final _subscriptionController = TextEditingController();
  final _nodesController = TextEditingController();
  final _portController = TextEditingController();
  bool _synced = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await ref.read(vpnControllerProvider.notifier).initialize();
      if (!mounted) return;
      _syncFromState();
    });
  }

  void _syncFromState() {
    final vpn = ref.read(vpnControllerProvider);
    _subscriptionController.text = vpn.subscriptionUrl;
    _portController.text = vpn.port.toString();
    _synced = true;
  }

  @override
  void dispose() {
    _subscriptionController.dispose();
    _nodesController.dispose();
    _portController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final vpn = ref.watch(vpnControllerProvider);
    final controller = ref.read(vpnControllerProvider.notifier);
    if (!_synced && vpn.initialized) {
      _syncFromState();
    }
    final running = vpn.isRunning;
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(
          OmniSpace.lg,
          OmniSpace.sm,
          OmniSpace.lg,
          OmniSpace.huge,
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 840),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _VpnHero(
                  running: running,
                  busy: vpn.busy,
                  statusHost: vpn.status.proxyHost,
                  statusPort: vpn.status.proxyPort,
                  activeNode: vpn.status.activeNode,
                  latencyMs: vpn.status.latencyMs,
                  onToggle: controller.toggle,
                ),
                if (vpn.error != null) ...[
                  const SizedBox(height: OmniSpace.md),
                  _Banner(
                    text: context.tr(vpn.error!),
                    color: scheme.error,
                    icon: Icons.error_outline_rounded,
                  ),
                ],
                _SectionLabel(context.tr('Маршрутизация')),
                _GlassCard(
                  title: context.tr('Режим маршрутизации'),
                  icon: Icons.alt_route_rounded,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: SegmentedButton<rust.VpnMode>(
                          showSelectedIcon: false,
                          style: ButtonStyle(
                            visualDensity: VisualDensity.compact,
                            shape: WidgetStatePropertyAll(
                              RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(
                                  OmniRadii.pill,
                                ),
                              ),
                            ),
                          ),
                          segments: [
                            ButtonSegment(
                              value: rust.VpnMode.auto,
                              label: Text(context.tr('Авто')),
                              icon: const Icon(Icons.alt_route_rounded),
                            ),
                            ButtonSegment(
                              value: rust.VpnMode.vpnOnly,
                              label: Text(context.tr('Весь VPN')),
                              icon: const Icon(Icons.lock_rounded),
                            ),
                            const ButtonSegment(
                              value: rust.VpnMode.directOnly,
                              label: Text('DIRECT'),
                              icon: Icon(Icons.public_rounded),
                            ),
                          ],
                          selected: {vpn.mode},
                          onSelectionChanged: (selection) =>
                              controller.setMode(selection.first),
                        ),
                      ),
                      const SizedBox(height: OmniSpace.md),
                      Text(
                        context.tr(
                          'Авто: РФ-домены идут напрямую (DIRECT), зарубежные источники — через выбранный outbound. '
                          'Весь VPN: весь трафик через outbound. DIRECT: прокси выключен.',
                        ),
                        style: TextStyle(
                          color: scheme.onSurfaceVariant,
                          fontSize: 12,
                          height: 1.4,
                        ),
                      ),
                    ],
                  ),
                ),
                _SectionLabel(context.tr('Локальный прокси')),
                _GlassCard(
                  title: context.tr('Локальный порт'),
                  subtitle: context.tr(
                    'sing-box слушает только loopback 127.0.0.1, без TUN и системных прав.',
                  ),
                  icon: Icons.settings_ethernet_rounded,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _portController,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: context.tr(
                              'Локальный порт (1024–65535)',
                            ),
                            prefixIcon: const Icon(Icons.lan_rounded, size: 18),
                          ),
                          onSubmitted: (value) {
                            final port = int.tryParse(value.trim());
                            if (port != null) controller.setPort(port);
                          },
                        ),
                      ),
                      const SizedBox(width: OmniSpace.sm),
                      OutlinedButton(
                        onPressed: () {
                          final port = int.tryParse(
                            _portController.text.trim(),
                          );
                          if (port != null) controller.setPort(port);
                        },
                        child: Text(context.tr('Сохранить порт')),
                      ),
                    ],
                  ),
                ),
                _SectionLabel(context.tr('Узлы')),
                _GlassCard(
                  title: context.tr('Узлы личного VPN-сервера'),
                  subtitle: context.tr(
                    'Поддерживаются ссылки vless:// (Reality/TLS), vmess://, trojan://, ss://, hysteria2:// и sing-box JSON '
                    'outbounds. Секреты хранятся только в flutter_secure_storage (Keystore / Credential Manager), не в SQLite.',
                  ),
                  icon: Icons.dns_rounded,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        key: const ValueKey('vpn-subscription-url'),
                        controller: _subscriptionController,
                        decoration: InputDecoration(
                          labelText: context.tr('URL подписки (необязательно)'),
                          hintText: 'https://vpn.example.org/subscription',
                          prefixIcon: const Icon(Icons.link_rounded, size: 18),
                        ),
                      ),
                      const SizedBox(height: OmniSpace.md),
                      TextField(
                        key: const ValueKey('vpn-nodes-payload'),
                        controller: _nodesController,
                        maxLines: 5,
                        minLines: 3,
                        decoration: InputDecoration(
                          labelText: context.tr(
                            'Ссылки узлов или sing-box JSON',
                          ),
                          hintText: context.tr(
                            'vless://…\ntrojan://…\nили {"outbounds":[…]}',
                          ),
                          alignLabelWithHint: true,
                          prefixIcon: const Padding(
                            padding: EdgeInsets.only(bottom: 44),
                            child: Icon(Icons.key_rounded, size: 18),
                          ),
                        ),
                      ),
                      const SizedBox(height: OmniSpace.md),
                      Wrap(
                        spacing: OmniSpace.sm,
                        runSpacing: OmniSpace.xs,
                        children: [
                          _GradientButton(
                            key: const ValueKey('vpn-save-nodes'),
                            onPressed: vpn.busy
                                ? null
                                : () => controller.saveNodes(
                                    _nodesController.text,
                                    subscriptionUrl:
                                        _subscriptionController.text,
                                  ),
                            icon: Icons.save_rounded,
                            label: context.tr('Сохранить узлы'),
                          ),
                          OutlinedButton.icon(
                            key: const ValueKey('vpn-refresh-nodes'),
                            onPressed: vpn.busy
                                ? null
                                : controller.refreshAndSelectFastest,
                            icon: vpn.busy
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.refresh_rounded),
                            label: Text(
                              context.tr('Обновить узел и выбрать быстрейший'),
                            ),
                          ),
                        ],
                      ),
                      if (vpn.nodes.isNotEmpty) ...[
                        const SizedBox(height: OmniSpace.lg),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                context.trArgs('Узлы в памяти: {0}', [
                                  vpn.nodes.length,
                                ]),
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12.5,
                                ),
                              ),
                            ),
                            Icon(
                              Icons.speed_rounded,
                              size: 16,
                              color: scheme.onSurfaceVariant,
                            ),
                          ],
                        ),
                        const SizedBox(height: OmniSpace.sm),
                        for (final node in vpn.nodes)
                          _NodeCard(
                            node: node,
                            active:
                                running && vpn.status.activeNode == node.label,
                          ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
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

class _VpnHero extends StatelessWidget {
  const _VpnHero({
    required this.running,
    required this.busy,
    required this.statusHost,
    required this.statusPort,
    required this.activeNode,
    required this.latencyMs,
    required this.onToggle,
  });

  final bool running;
  final bool busy;
  final String statusHost;
  final int statusPort;
  final String? activeNode;
  final int? latencyMs;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = _isDark(context);
    final foreground = isDark ? Colors.white : scheme.onSurface;
    final detail = running
        ? '$statusHost:$statusPort'
              '${activeNode != null ? ' · $activeNode' : ' · ${context.tr('без узла: РФ — напрямую, остальное заблокировано')}'}'
              '${latencyMs != null ? ' · ${context.trArgs('{0} мс', [latencyMs])}' : ''}'
        : context.tr(
            'Только loopback 127.0.0.1, без TUN / VpnService и прав администратора',
          );
    return AnimatedContainer(
      duration: OmniMotion.normal,
      curve: OmniMotion.standard,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(OmniRadii.xxl),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: running
              ? [
                  Color.lerp(
                    scheme.surfaceContainerHigh,
                    scheme.primary,
                    0.55,
                  )!,
                  Color.lerp(
                    scheme.surfaceContainerHigh,
                    const Color(0xFF123C3A),
                    0.55,
                  )!,
                  Color.lerp(
                    scheme.surfaceContainerHigh,
                    scheme.secondary,
                    0.45,
                  )!,
                ]
              : [
                  Color.lerp(
                    scheme.surfaceContainerHigh,
                    scheme.primary,
                    0.26,
                  )!,
                  Color.lerp(
                    scheme.surfaceContainerHigh,
                    const Color(0xFF1D2B4D),
                    0.42,
                  )!,
                  Color.lerp(
                    scheme.surfaceContainerHigh,
                    scheme.secondary,
                    0.18,
                  )!,
                ],
        ),
        border: Border.all(color: foreground.withValues(alpha: 0.12)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned(
            right: -28,
            top: -40,
            child: IgnorePointer(
              child: Container(
                width: 150,
                height: 150,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withValues(alpha: 0.06),
                ),
              ),
            ),
          ),
          Positioned(
            right: 16,
            bottom: -15,
            child: IgnorePointer(
              child: Icon(
                running ? Icons.shield_rounded : Icons.shield_outlined,
                size: 112,
                color: Colors.white.withValues(alpha: 0.08),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(OmniSpace.xl),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AnimatedContainer(
                      duration: OmniMotion.normal,
                      curve: OmniMotion.standard,
                      width: 52,
                      height: 52,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: running
                            ? scheme.secondary.withValues(alpha: 0.28)
                            : Colors.white.withValues(alpha: 0.14),
                        border: Border.all(
                          color: running
                              ? scheme.secondary.withValues(alpha: 0.55)
                              : Colors.white.withValues(alpha: 0.12),
                        ),
                      ),
                      child: AnimatedSwitcher(
                        duration: OmniMotion.normal,
                        transitionBuilder: (child, animation) =>
                            ScaleTransition(scale: animation, child: child),
                        child: Icon(
                          running
                              ? Icons.shield_rounded
                              : Icons.shield_outlined,
                          key: ValueKey(running),
                          size: 26,
                          color: running
                              ? scheme.secondary
                              : Colors.white.withValues(alpha: 0.8),
                        ),
                      ),
                    ),
                    const SizedBox(width: OmniSpace.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            context.tr('VPN и узлы'),
                            style: TextStyle(
                              fontSize: 30,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.6,
                              height: 1.1,
                              color: foreground,
                            ),
                          ),
                          const SizedBox(height: OmniSpace.xs),
                          AnimatedSwitcher(
                            duration: OmniMotion.normal,
                            child: Text(
                              running
                                  ? context.tr(
                                      'Локальный SOCKS5-прокси запущен',
                                    )
                                  : context.tr('Прокси остановлен'),
                              key: ValueKey(running),
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: running
                                    ? foreground
                                    : foreground.withValues(alpha: 0.88),
                              ),
                            ),
                          ),
                          const SizedBox(height: OmniSpace.xs),
                          Text(
                            detail,
                            style: TextStyle(
                              color: foreground.withValues(alpha: 0.72),
                              fontSize: 12,
                              height: 1.35,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: OmniSpace.lg),
                SizedBox(
                  width: double.infinity,
                  child: _GradientButton(
                    key: const ValueKey('vpn-page-toggle'),
                    onPressed: busy ? null : onToggle,
                    icon: running
                        ? Icons.power_settings_new_rounded
                        : Icons.play_arrow_rounded,
                    label: running
                        ? context.tr('Выключить')
                        : context.tr('Включить'),
                    colors: running
                        ? [scheme.error, const Color(0xFFFF7A59)]
                        : null,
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

class _NodeCard extends StatelessWidget {
  const _NodeCard({required this.node, required this.active});

  final rust.VpnNodeSummary node;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = _isDark(context);
    final latency = node.latencyMs;
    final tint = latency == null
        ? scheme.onSurfaceVariant
        : latency <= 100
        ? (isDark ? const Color(0xFF3DDC97) : const Color(0xFF0E9F6E))
        : const Color(0xFFFFB020);
    return Container(
      margin: const EdgeInsets.only(bottom: OmniSpace.sm),
      padding: const EdgeInsets.all(OmniSpace.md),
      decoration: BoxDecoration(
        color: active
            ? scheme.primary.withValues(alpha: 0.12)
            : Colors.white.withValues(alpha: isDark ? 0.04 : 0.72),
        borderRadius: BorderRadius.circular(OmniRadii.lg),
        border: Border.all(
          color: active
              ? scheme.primary.withValues(alpha: 0.35)
              : _cardBorder(context),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(OmniRadii.md),
              color: scheme.primary.withValues(alpha: 0.16),
            ),
            child: Icon(Icons.dns_rounded, size: 20, color: scheme.primary),
          ),
          const SizedBox(width: OmniSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  node.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${node.protocol} · ${node.host}:${node.port}',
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
          const SizedBox(width: OmniSpace.sm),
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: OmniSpace.sm,
              vertical: OmniSpace.xxs,
            ),
            decoration: BoxDecoration(
              color: tint.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(OmniRadii.pill),
              border: Border.all(color: tint.withValues(alpha: 0.28)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.speed_rounded, size: 13, color: tint),
                const SizedBox(width: OmniSpace.xxs),
                Text(
                  latency == null ? '—' : context.trArgs('{0} мс', [latency]),
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: tint,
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

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        OmniSpace.xs,
        OmniSpace.xxl,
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
    required this.title,
    this.subtitle,
    this.icon,
    required this.child,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = _isDark(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(OmniSpace.xl),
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
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (icon != null) ...[
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(OmniRadii.md + 2),
                    color: scheme.primary.withValues(alpha: 0.16),
                    border: Border.all(
                      color: scheme.primary.withValues(alpha: 0.18),
                    ),
                  ),
                  child: Icon(icon, size: 21, color: scheme.primary),
                ),
                const SizedBox(width: OmniSpace.md),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.2,
                        height: 1.25,
                        color: scheme.onSurface,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: OmniSpace.xs),
                      Text(
                        subtitle!,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.4,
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

class _GradientButton extends StatelessWidget {
  const _GradientButton({
    super.key,
    required this.onPressed,
    required this.icon,
    required this.label,
    this.colors,
  });

  final VoidCallback? onPressed;
  final IconData icon;
  final String label;
  final List<Color>? colors;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onPressed != null;
    final ink = enabled
        ? scheme.onPrimary
        : scheme.onSurface.withValues(alpha: 0.38);
    final gradient = enabled
        ? LinearGradient(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            colors: colors ?? [scheme.primary, scheme.secondary],
          )
        : LinearGradient(
            colors: [
              scheme.onSurface.withValues(alpha: 0.12),
              scheme.onSurface.withValues(alpha: 0.12),
            ],
          );
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(OmniRadii.pill),
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(horizontal: OmniSpace.xl),
          decoration: BoxDecoration(
            gradient: gradient,
            borderRadius: BorderRadius.circular(OmniRadii.pill),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 19, color: ink),
              const SizedBox(width: OmniSpace.sm),
              Text(
                label,
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                  color: ink,
                ),
              ),
            ],
          ),
        ),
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
          Icon(icon, size: 18, color: color),
          const SizedBox(width: OmniSpace.sm),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 12.2))),
        ],
      ),
    );
  }
}
