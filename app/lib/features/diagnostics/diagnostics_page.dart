import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/core_bridge.dart';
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
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final vpn = ref.watch(vpnControllerProvider);
    final logsDir = ref.watch(crashLogDirProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Здоровье и краш-логи'),
        actions: [
          IconButton(
            key: const ValueKey('diagnostics-refresh'),
            tooltip: 'Обновить',
            onPressed: _loading ? null : _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Ядро и сеть',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
                  ),
                  const SizedBox(height: 10),
                  _kv('Rust core', _coreVersion),
                  _kv(
                    'VPN',
                    '${vpn.status.state.name} · ${vpn.status.proxyHost}:${vpn.status.proxyPort}',
                  ),
                  _kv('Активный узел', vpn.status.activeNode ?? '—'),
                  _kv('Узлов', '${vpn.nodes.length}'),
                  _kv('Краш-логи', logsDir),
                  const SizedBox(height: 8),
                  Text(
                    'Все сетевые адаптеры работают в Rust-ядре; Python в проекте не используется. '
                    'Живой smoke источников: cargo xtask health-smoke. Локальная проверка: cargo xtask check-all.',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.55),
                      fontSize: 12,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.redAccent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(_error!, style: const TextStyle(fontSize: 12.5)),
            ),
          ],
          const SizedBox(height: 14),
          const Text(
            'Локальные отчёты об ошибках',
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
          ),
          const SizedBox(height: 6),
          if (_loading)
            const Padding(
              padding: EdgeInsets.all(20),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_logs.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                'Краш-логов нет — это хорошо. Flutter-ошибки, необработанные ошибки зоны и Rust panic пишутся сюда автоматически.',
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.58),
                  height: 1.4,
                ),
              ),
            )
          else
            for (final log in _logs)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.bug_report_rounded, size: 20),
                title: Text(log),
                selected: _selectedLog == log,
                onTap: () => _openLog(log),
              ),
          if (_selectedContent != null) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFF0B0F17),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
              ),
              child: SelectableText(
                _selectedContent!,
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 11.5,
                  height: 1.35,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _kv(String key, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 120,
            child: Text(
              key,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.5),
                fontSize: 12.5,
              ),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: const TextStyle(fontSize: 12.5),
            ),
          ),
        ],
      ),
    );
  }
}
