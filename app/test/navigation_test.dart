import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/app.dart';

import 'support/harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Sprint 2-7 routes render through the app router', (
    tester,
  ) async {
    final h = (await tester.runAsync(createHarness))!;
    final router = createOmniRouter();
    addTearDown(() async {
      router.dispose();
      await tester.runAsync(h.dispose);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: h.overrides(),
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();

    final cases = <String, String>{
      '/wave': 'wave-generate',
      '/dsp': 'dsp-toggle-replay-gain',
      '/downloads': 'downloads-scan',
      '/clips': 'clips-save',
      '/qr': 'qr-generate',
      '/hud': 'hud-expand',
      '/tools': 'tools-lyrics-search',
      '/radio-tools': 'radio-browser-search',
      '/sync': 'sync-server',
      '/settings': 'settings-update-repo',
    };

    for (final entry in cases.entries) {
      router.go(entry.key);
      await tester.pumpAndSettle();
      expect(
        find.byKey(ValueKey(entry.value)),
        findsOneWidget,
        reason: 'route ${entry.key} should expose ${entry.value}',
      );
      expect(tester.takeException(), isNull, reason: 'route ${entry.key}');
    }

    router.go('/');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('main-menu')));
    await tester.pumpAndSettle();
    expect(find.text('DSP и эквалайзер'), findsOneWidget);
    await tester.tap(find.text('DSP и эквалайзер'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('dsp-toggle-replay-gain')),
      findsOneWidget,
    );
  });
}
