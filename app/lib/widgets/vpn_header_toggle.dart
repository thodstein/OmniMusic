import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/l10n.dart';
import '../features/vpn/vpn_controller.dart';
import '../src/rust/api.dart' as rust;

/// One-tap VPN toggle shown in the header. Long-press opens VPN details/settings.
class VpnHeaderToggle extends ConsumerWidget {
  const VpnHeaderToggle({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final vpn = ref.watch(vpnControllerProvider);
    final scheme = Theme.of(context).colorScheme;
    final running = vpn.status.state == rust.VpnState.running;
    final starting = vpn.status.state == rust.VpnState.starting || vpn.busy;
    final error = vpn.status.state == rust.VpnState.error || vpn.error != null;
    final noNode = running && vpn.status.nodeCount == BigInt.zero;
    final canStart = vpn.nodes.isNotEmpty || vpn.hasSavedNodes;

    final String tooltip;
    if (running && noNode) {
      tooltip = context.trArgs(
        'VPN без узла · {0} · РФ — напрямую, остальные источники заблокированы. Добавьте узел.',
        ['127.0.0.1:${vpn.status.proxyPort}'],
      );
    } else if (running) {
      final ping = vpn.status.latencyMs;
      final node = vpn.status.activeNode;
      tooltip = context.trArgs('VPN включён · {0}{1}{2}', [
        '127.0.0.1:${vpn.status.proxyPort}',
        ping != null ? ' · ${context.trArgs('{0} мс', [ping])}' : '',
        node != null ? ' · $node' : '',
      ]);
    } else if (error) {
      tooltip = context.tr('VPN: ошибка — нажмите для повтора');
    } else if (!canStart) {
      tooltip = context.tr(
        'VPN не настроен · нажмите, чтобы добавить узлы или выбрать DIRECT',
      );
    } else {
      tooltip = context.tr('VPN выключен · нажмите, чтобы включить');
    }

    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: Tooltip(
        message: tooltip,
        child: InkWell(
          key: const ValueKey('vpn-toggle'),
          borderRadius: BorderRadius.circular(24),
          onTap: starting
              ? null
              : () {
                  if (!running && !canStart) {
                    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                      SnackBar(
                        content: Text(
                          context.tr(
                            'Добавьте VPN-узел или выберите режим DIRECT: '
                            'без узла зарубежные источники недоступны',
                          ),
                        ),
                      ),
                    );
                    context.push('/vpn');
                    return;
                  }
                  ref.read(vpnControllerProvider.notifier).toggle();
                },
          onLongPress: () => context.push('/vpn'),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: running
                  ? (noNode
                        ? Colors.orangeAccent.withValues(alpha: 0.18)
                        : scheme.secondary.withValues(alpha: 0.2))
                  : (error
                        ? Colors.redAccent.withValues(alpha: 0.16)
                        : scheme.onSurface.withValues(alpha: 0.06)),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(
                color: running
                    ? (noNode
                          ? Colors.orangeAccent.withValues(alpha: 0.55)
                          : scheme.secondary.withValues(alpha: 0.6))
                    : (error
                          ? Colors.redAccent.withValues(alpha: 0.5)
                          : scheme.outlineVariant),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (starting)
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  Icon(
                    running ? Icons.shield_rounded : Icons.shield_outlined,
                    size: 18,
                    color: running
                        ? (noNode ? Colors.orangeAccent : scheme.secondary)
                        : (error
                              ? Colors.redAccent
                              : scheme.onSurface.withValues(alpha: 0.78)),
                  ),
                if (running) ...[
                  const SizedBox(width: 5),
                  Text(
                    noNode
                        ? context.tr('нет узла')
                        : (vpn.status.latencyMs != null
                              ? context.trArgs('{0} мс', [vpn.status.latencyMs])
                              : 'VPN'),
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: noNode ? Colors.orangeAccent : scheme.secondary,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
