import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnimusic/app.dart';
import 'package:omnimusic/core/app_settings.dart';

import 'support/harness.dart';

void main() {
  testWidgets('language setting switches the shell to English and back', (
    tester,
  ) async {
    final h = (await tester.runAsync(createHarness))!;
    addTearDown(() => tester.runAsync(h.dispose));
    await tester.pumpWidget(
      ProviderScope(overrides: h.overrides(), child: const OmniMusicApp()),
    );
    await tester.pumpAndSettle();

    // Default system language in the harness is Russian.
    expect(find.text('Медиатека'), findsOneWidget);
    expect(find.text('Library'), findsNothing);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(OmniMusicApp)),
    );
    await tester.runAsync(
      () => container.read(appSettingsProvider.notifier).setLanguage('en'),
    );
    await tester.pumpAndSettle();

    expect(find.text('Library'), findsOneWidget);
    expect(find.text('Медиатека'), findsNothing);
    expect(find.text('Wave'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.runAsync(
      () => container.read(appSettingsProvider.notifier).setLanguage('ru'),
    );
    await tester.pumpAndSettle();

    expect(find.text('Медиатека'), findsOneWidget);
    expect(find.text('Library'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
