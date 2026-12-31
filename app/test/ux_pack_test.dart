import 'dart:io';
import 'dart:ui' show PictureRecorder;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/app.dart';
import 'package:omnimusic/core/app_settings.dart';
import 'package:omnimusic/core/database/app_database_repo.dart';
import 'package:omnimusic/core/theme.dart';
import 'package:omnimusic/core/theme_preset.dart';
import 'package:omnimusic/features/player/player_controller.dart';
import 'package:omnimusic/features/player/player_page.dart';
import 'package:omnimusic/features/settings/settings_page.dart';
import 'package:omnimusic/features/share/share_card.dart';
import 'package:omnimusic/features/ux/onboarding_overlay.dart';
import 'package:omnimusic/widgets/ambient_background.dart';
import 'package:omnimusic/widgets/canvas_art_background.dart';
import 'package:path/path.dart' as p;

import 'support/fakes.dart';
import 'support/harness.dart';

const _darkPreset = ThemePreset(
  name: 'Teal Night',
  brightness: 'dark',
  primary: Color(0xFF12B5A5),
  secondary: Color(0xFFF2B33D),
  surface: Color(0xFF0E1A1A),
  background: Color(0xFF020606),
  amoled: true,
  author: 'Tester',
);

const _lightPreset = ThemePreset(
  name: 'Paper Day',
  brightness: 'light',
  primary: Color(0xFF2A5BD7),
  secondary: Color(0xFFE0631F),
  surface: Color(0xFFF7F4EC),
  background: Color(0xFFEFEAE0),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('theme preset JSON', () {
    test('round-trips a preset through strict encode/decode', () {
      final encoded = encodeThemePreset(_darkPreset);
      final decoded = decodeThemePreset(encoded);
      expect(decoded.name, 'Teal Night');
      expect(decoded.brightness, 'dark');
      expect(decoded.isDark, isTrue);
      expect(decoded.primary, const Color(0xFF12B5A5));
      expect(decoded.secondary, const Color(0xFFF2B33D));
      expect(decoded.surface, const Color(0xFF0E1A1A));
      expect(decoded.background, const Color(0xFF020606));
      expect(decoded.amoled, isTrue);
      expect(decoded.author, 'Tester');
      expect(decoded.effectiveBackground, const Color(0xFF000000));
      expect(encoded, contains('"format": "omnimusic-theme"'));
      expect(encoded, contains('"primary": "#12B5A5"'));
    });

    test('hex helpers normalise case and reject malformed colours', () {
      expect(colorToHex(const Color(0xFF12B5A5)), '#12B5A5');
      expect(colorToHex(const Color(0xFFabcdef)), '#ABCDEF');
      expect(colorFromHex('#12b5a5'), const Color(0xFF12B5A5));
      expect(colorFromHex(' #000000 '), const Color(0xFF000000));
      for (final bad in const [
        '12B5A5',
        '#12B5A',
        '#12B5A5A5',
        '#GGGGGG',
        '',
      ]) {
        expect(
          () => colorFromHex(bad),
          throwsA(isA<ThemePresetException>()),
          reason: 'must reject "$bad"',
        );
      }
    });

    test('rejects malformed payloads with readable reasons', () {
      expect(
        () => decodeThemePreset('   '),
        throwsA(
          isA<ThemePresetException>().having(
            (e) => e.message,
            'message',
            contains('Вставьте'),
          ),
        ),
      );
      expect(
        () => decodeThemePreset('not json'),
        throwsA(isA<ThemePresetException>()),
      );
      expect(
        () => decodeThemePreset('[1, 2, 3]'),
        throwsA(isA<ThemePresetException>()),
      );
      expect(
        () => decodeThemePreset('{"format": "other", "version": 1}'),
        throwsA(
          isA<ThemePresetException>().having(
            (e) => e.message,
            'message',
            contains('format'),
          ),
        ),
      );
      final valid = _darkPreset.toJson();
      Map<String, dynamic> mutated(void Function(Map<String, dynamic>) change) {
        final copy = Map<String, dynamic>.from(valid);
        change(copy);
        return copy;
      }

      final badVersion = mutated((json) => json['version'] = 99);
      final badBrightness = mutated((json) => json['brightness'] = 'dim');
      final badColor = mutated((json) => json['primary'] = 'violet');
      final longName = mutated(
        (json) => json['name'] = 'x' * (themePresetMaxNameLength + 1),
      );
      final emptyName = mutated((json) => json['name'] = '   ');
      final badAmoled = mutated((json) => json['amoled'] = 'yes');
      final longAuthor = mutated(
        (json) => json['author'] = 'a' * (themePresetMaxAuthorLength + 1),
      );
      final missingSurface = mutated((json) => json.remove('surface'));
      for (final json in [
        badVersion,
        badBrightness,
        badColor,
        longName,
        emptyName,
        badAmoled,
        longAuthor,
        missingSurface,
      ]) {
        expect(
          () => ThemePreset.fromJson(json),
          throwsA(isA<ThemePresetException>()),
          reason: 'payload must be rejected: $json',
        );
      }
      expect(tryDecodeThemePreset(''), isNull);
      expect(tryDecodeThemePreset('{"format":"broken"}'), isNull);
      expect(tryDecodeThemePreset(encodeThemePreset(_darkPreset)), isNotNull);
    });
  });

  group('theme preset application', () {
    test('dark preset overrides accents, surfaces and AMOLED background', () {
      final theme = OmniTheme.dark(preset: _darkPreset);
      expect(theme.brightness, Brightness.dark);
      expect(theme.colorScheme.primary, const Color(0xFF12B5A5));
      expect(theme.colorScheme.secondary, const Color(0xFFF2B33D));
      expect(theme.colorScheme.surface, const Color(0xFF0E1A1A));
      expect(theme.scaffoldBackgroundColor, const Color(0xFF000000));
      expect(theme.colorScheme.surfaceContainerLowest, const Color(0xFF000000));
      expect(theme.textTheme.headlineSmall?.fontFamily, 'Poppins');
      expect(theme.textTheme.bodyMedium?.fontFamily, 'Poppins');
    });

    test('non-amoled dark preset keeps its own background', () {
      const dim = ThemePreset(
        name: 'Dim',
        brightness: 'dark',
        primary: Color(0xFF7C5CFF),
        secondary: Color(0xFF28D7C0),
        surface: Color(0xFF10131A),
        background: Color(0xFF04050A),
      );
      final theme = OmniTheme.dark(preset: dim);
      expect(theme.scaffoldBackgroundColor, const Color(0xFF04050A));
    });

    test('light preset applies to the light theme only', () {
      final light = OmniTheme.light(preset: _lightPreset);
      expect(light.brightness, Brightness.light);
      expect(light.colorScheme.primary, const Color(0xFF2A5BD7));
      expect(light.colorScheme.secondary, const Color(0xFFE0631F));
      expect(light.colorScheme.surface, const Color(0xFFF7F4EC));
      expect(light.scaffoldBackgroundColor, const Color(0xFFEFEAE0));
      // A light preset must not leak into the dark theme.
      final dark = OmniTheme.dark(preset: _lightPreset);
      expect(dark.colorScheme.primary, OmniTheme.accent);
      expect(dark.scaffoldBackgroundColor, OmniTheme.amoledBlack);
      // And a dark preset must not leak into the light theme.
      final stockLight = OmniTheme.light(preset: _darkPreset);
      expect(stockLight.colorScheme.primary, OmniTheme.accent);
    });

    test('default themes are unchanged without a preset', () {
      final dark = OmniTheme.dark();
      expect(dark.colorScheme.primary, OmniTheme.accent);
      expect(dark.colorScheme.secondary, OmniTheme.accentAlt);
      expect(dark.scaffoldBackgroundColor, OmniTheme.amoledBlack);
      expect(dark.colorScheme.surface, OmniTheme.panel);
      final light = OmniTheme.light(accentPreset: 'cyan');
      expect(light.colorScheme.primary, const Color(0xFF22C7E8));
    });
  });

  group('share card', () {
    const data = ShareCardData(
      title: 'Veridis Quo',
      artist: 'Daft Punk',
      album: 'Discovery',
      progress: 0.42,
      positionLabel: '2:25',
      durationLabel: '5:45',
      seed: Color(0xFF00B3A4),
    );

    test('formats clocks and detects the PNG signature', () {
      expect(formatShareClock(Duration.zero), '0:00');
      expect(formatShareClock(const Duration(seconds: -3)), '0:00');
      expect(formatShareClock(const Duration(seconds: 5)), '0:05');
      expect(formatShareClock(const Duration(minutes: 5, seconds: 45)), '5:45');
      expect(
        formatShareClock(const Duration(hours: 1, minutes: 2, seconds: 3)),
        '1:02:03',
      );
      expect(
        isPngBytes(
          Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
        ),
        isTrue,
      );
      expect(isPngBytes(Uint8List.fromList([0x89, 0x50])), isFalse);
      expect(
        isPngBytes(Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0, 0, 0, 0])),
        isFalse,
      );
    });

    test('sanitises empty metadata and clamps progress', () {
      const empty = ShareCardData(
        title: '   ',
        artist: '',
        album: '  ',
        progress: double.nan,
      );
      expect(empty.safeTitle, 'Без названия');
      expect(empty.safeArtist, 'Неизвестный исполнитель');
      expect(empty.safeAlbum, isNull);
      expect(empty.safeProgress, 0);
      const over = ShareCardData(title: 'T', artist: 'A', progress: 7.5);
      expect(over.safeProgress, 1.0);
    });

    test('paintShareCard records a full card synchronously', () {
      for (final scenario in const [
        data,
        ShareCardData(title: '', artist: '', seed: Color(0xFFFF5C8A)),
        ShareCardData(
          title:
              'Очень длинное название трека, которое должно обрезаться '
              'многоточием на второй строке карточки',
          artist: 'Неизвестный исполнитель',
          album:
              'Очень длинный альбом, который тоже должен аккуратно обрезаться',
          progress: 1,
          positionLabel: '5:45',
          durationLabel: '5:45',
          seed: Color(0xFF7C5CFF),
        ),
      ]) {
        final recorder = PictureRecorder();
        final canvas = Canvas(
          recorder,
          const Rect.fromLTWH(0, 0, shareCardWidth, shareCardHeight),
        );
        paintShareCard(
          canvas,
          const Size(shareCardWidth, shareCardHeight),
          scenario,
        );
        final picture = recorder.endRecording();
        picture.dispose();
      }
    });

    testWidgets('renderShareCardPng emits real PNG bytes for a fake palette', (
      tester,
    ) async {
      final png = await tester.runAsync(() => renderShareCardPng(data));
      expect(png, isNotNull);
      expect(isPngBytes(png!), isTrue);
      expect(png.length, greaterThan(2000));

      final scaled = await tester.runAsync(
        () => renderShareCardPng(data, pixelRatio: 0.5),
      );
      expect(isPngBytes(scaled!), isTrue);

      final otherPalette = await tester.runAsync(
        () => renderShareCardPng(
          const ShareCardData(
            title: 'Veridis Quo',
            artist: 'Daft Punk',
            seed: Color(0xFFFF5C8A),
          ),
        ),
      );
      expect(isPngBytes(otherPalette!), isTrue);
      expect(otherPalette, isNot(equals(png)));

      final emptyMeta = await tester.runAsync(
        () => renderShareCardPng(
          const ShareCardData(
            title: '',
            artist: '',
            progress: 0.5,
            seed: Color(0xFF00B3A4),
          ),
        ),
      );
      expect(isPngBytes(emptyMeta!), isTrue);
    });

    test('saveShareCardPng writes atomically into exports/', () async {
      final root = Directory.systemTemp.createTempSync('omnimusic-share-test-');
      addTearDown(() {
        if (root.existsSync()) root.deleteSync(recursive: true);
      });
      final png = Uint8List.fromList([
        0x89,
        0x50,
        0x4E,
        0x47,
        0x0D,
        0x0A,
        0x1A,
        0x0A,
        1,
        2,
        3,
      ]);
      final fixed = DateTime(2026, 3, 4, 5, 6, 7, 8);
      final path = await saveShareCardPng(png, root.path, now: fixed);
      expect(
        path,
        p.join(root.path, 'exports', 'share-card-20260304-050607-008.png'),
      );
      expect(File(path).existsSync(), isTrue);
      expect(File(path).readAsBytesSync(), png);
      final leftovers = Directory(p.join(root.path, 'exports'))
          .listSync()
          .map((entity) => p.basename(entity.path))
          .where((name) => name.endsWith('.tmp'))
          .toList();
      expect(leftovers, isEmpty);

      final second = await saveShareCardPng(png, root.path, now: fixed);
      expect(second, isNot(path));
      expect(File(second).existsSync(), isTrue);
      expect(File(path).existsSync(), isTrue);

      expect(
        () => saveShareCardPng(Uint8List(0), root.path),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('widgets and settings', () {
    testWidgets(
      'canvas art renders in the ambient backdrop and pauses safely',
      (tester) async {
        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              home: Scaffold(body: AmbientArtworkBackground(artworkUrl: null)),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(CanvasArtBackground), findsNothing);

        final container = ProviderScope.containerOf(
          tester.element(find.byType(AmbientArtworkBackground)),
        );
        await container.read(appSettingsProvider.notifier).setCanvasArt(true);
        await tester.pump();
        expect(find.byType(CanvasArtBackground), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(CanvasArtBackground),
            matching: find.byType(RepaintBoundary),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(CanvasArtBackground),
            matching: find.byType(CustomPaint),
          ),
          findsOneWidget,
        );

        // Advance a few frames: the quantised ticker paints without exceptions.
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 40));
        }
        expect(tester.takeException(), isNull);

        // Turning animations off stops the ticker, so the tree can settle.
        await container
            .read(appSettingsProvider.notifier)
            .setAnimationsEnabled(false);
        await tester.pump();
        await tester.pumpAndSettle();
        expect(find.byType(CanvasArtBackground), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'canvas art stays static under reduce motion and muted ticker',
      (tester) async {
        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              home: MediaQuery(
                data: MediaQueryData(disableAnimations: true),
                child: SizedBox(
                  width: 320,
                  height: 320,
                  child: CanvasArtBackground(seed: Color(0xFF00B3A4)),
                ),
              ),
            ),
          ),
        );
        // Settling proves no ticking frame source is scheduled under reduce motion.
        await tester.pumpAndSettle();
        expect(find.byType(CanvasArtBackground), findsOneWidget);

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              home: TickerMode(
                enabled: false,
                child: SizedBox(
                  width: 320,
                  height: 320,
                  child: CanvasArtBackground(seed: Color(0xFF7C5CFF)),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(CanvasArtBackground), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'app applies an imported custom theme preset and resets to defaults',
      (tester) async {
        final h = (await tester.runAsync(createHarness))!;
        addTearDown(() async => tester.runAsync(h.dispose));
        await tester.pumpWidget(
          ProviderScope(overrides: h.overrides(), child: const OmniMusicApp()),
        );
        await tester.pumpAndSettle();

        const shellKey = ValueKey('app-shell');
        expect(find.byKey(shellKey), findsOneWidget);
        expect(
          Theme.of(tester.element(find.byKey(shellKey))).colorScheme.primary,
          OmniTheme.accent,
        );

        final container = ProviderScope.containerOf(
          tester.element(find.byKey(shellKey)),
        );
        await tester.runAsync(
          () => container
              .read(appSettingsProvider.notifier)
              .setCustomThemePreset(encodeThemePreset(_darkPreset)),
        );
        await tester.pumpAndSettle();

        final themed = Theme.of(tester.element(find.byKey(shellKey)));
        expect(themed.colorScheme.primary, const Color(0xFF12B5A5));
        expect(themed.colorScheme.secondary, const Color(0xFFF2B33D));
        expect(themed.colorScheme.surface, const Color(0xFF0E1A1A));
        expect(themed.scaffoldBackgroundColor, const Color(0xFF000000));

        await tester.runAsync(
          () => container
              .read(appSettingsProvider.notifier)
              .clearCustomThemePreset(),
        );
        await tester.pumpAndSettle();
        expect(
          Theme.of(tester.element(find.byKey(shellKey))).colorScheme.primary,
          OmniTheme.accent,
        );
      },
    );

    testWidgets(
      'onboarding tour advances through steps, persists completion and skips',
      (tester) async {
        final h = (await tester.runAsync(createHarness))!;
        addTearDown(() async => tester.runAsync(h.dispose));
        await tester.pumpWidget(
          ProviderScope(overrides: h.overrides(), child: const OmniMusicApp()),
        );
        await tester.pumpAndSettle();

        // Auto-show is disabled under FLUTTER_TEST; the explicit trigger shows it.
        expect(find.byKey(const ValueKey('onboarding-overlay')), findsNothing);
        final container = ProviderScope.containerOf(
          tester.element(find.byKey(const ValueKey('app-shell'))),
        );
        expect(container.read(appSettingsProvider).onboardingDone, isFalse);

        container.read(onboardingVisibleProvider.notifier).show();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('onboarding-overlay')),
          findsOneWidget,
        );

        String title() => tester
            .widget<Text>(find.byKey(const ValueKey('onboarding-title')))
            .data!;
        expect(title(), 'Моя волна');
        expect(find.text('Шаг 1 из 3'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('onboarding-next')));
        await tester.pumpAndSettle();
        expect(title(), 'Поиск и медиатека');
        expect(find.text('Шаг 2 из 3'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('onboarding-next')));
        await tester.pumpAndSettle();
        expect(title(), 'Плеер и очередь/текст');
        expect(find.text('Шаг 3 из 3'), findsOneWidget);
        expect(find.text('Готово'), findsOneWidget);

        // Back navigation keeps the tour on the previous step.
        await tester.tap(find.byKey(const ValueKey('onboarding-back')));
        await tester.pumpAndSettle();
        expect(title(), 'Поиск и медиатека');
        await tester.tap(find.byKey(const ValueKey('onboarding-next')));
        await tester.pumpAndSettle();
        expect(title(), 'Плеер и очередь/текст');

        await tester.tap(find.byKey(const ValueKey('onboarding-next')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('onboarding-overlay')), findsNothing);
        expect(container.read(appSettingsProvider).onboardingDone, isTrue);
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 40));
        });
        expect(
          await tester.runAsync(() => h.db.getSetting('app.settings')),
          contains('"onboardingDone":true'),
        );

        // Skip also persists completion.
        await tester.runAsync(
          () => container
              .read(appSettingsProvider.notifier)
              .setOnboardingDone(false),
        );
        container.read(onboardingVisibleProvider.notifier).show();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('onboarding-overlay')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('onboarding-skip')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('onboarding-overlay')), findsNothing);
        expect(container.read(appSettingsProvider).onboardingDone, isTrue);
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 40));
        });
        expect(
          await tester.runAsync(() => h.db.getSetting('app.settings')),
          contains('"onboardingDone":true'),
        );
      },
    );

    testWidgets('compact desktop mode narrows the sidebar and top bar', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      await tester.pumpWidget(
        ProviderScope(overrides: h.overrides(), child: const OmniMusicApp()),
      );
      await tester.pumpAndSettle();

      final sidebar = find.byKey(const ValueKey('desktop-sidebar'));
      final topBar = find.byKey(const ValueKey('desktop-top-bar'));
      expect(sidebar, findsOneWidget);
      expect(topBar, findsOneWidget);
      expect(tester.getSize(sidebar).width, 248);
      expect(tester.getSize(topBar).height, 60);

      final container = ProviderScope.containerOf(tester.element(sidebar));
      await tester.runAsync(
        () => container
            .read(appSettingsProvider.notifier)
            .setCompactDesktop(true),
      );
      await tester.pumpAndSettle();
      expect(tester.getSize(sidebar).width, 208);
      expect(tester.getSize(topBar).height, 48);
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 40));
      });
      expect(
        await tester.runAsync(() => h.db.getSetting('app.settings')),
        contains('"compactDesktop":true'),
      );

      await tester.runAsync(
        () => container
            .read(appSettingsProvider.notifier)
            .setCompactDesktop(false),
      );
      await tester.pumpAndSettle();
      expect(tester.getSize(sidebar).width, 248);
      expect(tester.getSize(topBar).height, 60);
    });

    testWidgets('player overflow menu exposes the share card action', (
      tester,
    ) async {
      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      await tester.pumpWidget(
        ProviderScope(
          overrides: h.overrides(),
          child: const MaterialApp(home: PlayerPage()),
        ),
      );
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(PlayerPage)),
      );
      await tester.runAsync(() async {
        await container
            .read(playerControllerProvider.notifier)
            .playItem(PlayerQueueItem.fromLocalTrack(localTrack()));
      });
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('player-overflow')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('player-share-card')), findsOneWidget);
      expect(find.text('Поделиться'), findsOneWidget);
    });

    testWidgets(
      'settings appearance controls export, import and reset theme preset '
      'plus canvas, density and onboarding switches',
      (tester) async {
        final h = (await tester.runAsync(createHarness))!;
        addTearDown(() async => tester.runAsync(h.dispose));
        final clipboard = <String>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              final args = call.arguments as Map<Object?, Object?>;
              clipboard.add(args['text'] as String? ?? '');
            }
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: h.overrides(),
            child: MaterialApp(
              theme: OmniTheme.dark(),
              home: const SettingsPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final scrollable = find.byType(Scrollable).first;
        final container = ProviderScope.containerOf(
          tester.element(find.byType(SettingsPage)),
        );

        Future<void> reveal(Key key) async {
          await tester.scrollUntilVisible(
            find.byKey(key),
            300,
            scrollable: scrollable,
          );
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.byKey(key));
          await tester.pumpAndSettle();
        }

        // Canvas art + dense desktop chips flip the persisted settings.
        await reveal(const ValueKey('settings-canvas-art'));
        await tester.tap(find.byKey(const ValueKey('settings-canvas-art')));
        await tester.pumpAndSettle();
        expect(container.read(appSettingsProvider).canvasArt, isTrue);
        await tester.tap(
          find.byKey(const ValueKey('settings-compact-desktop')),
        );
        await tester.pumpAndSettle();
        expect(container.read(appSettingsProvider).compactDesktop, isTrue);

        // Export copies a decodable preset JSON to the clipboard.
        await reveal(const ValueKey('settings-theme-export'));
        await tester.tap(find.byKey(const ValueKey('settings-theme-export')));
        await tester.pumpAndSettle();
        expect(clipboard, isNotEmpty);
        final exported = decodeThemePreset(clipboard.last);
        expect(exported.name, 'Тема OmniMusic');
        expect(exported.brightness, 'dark');
        expect(exported.primary, OmniTheme.accent);
        expect(find.textContaining('буфер обмена'), findsWidgets);

        // Import rejects malformed JSON inline and applies a valid preset.
        await tester.tap(find.byKey(const ValueKey('settings-theme-import')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('settings-theme-import-field')),
          '{"format":"wrong"}',
        );
        await tester.tap(
          find.byKey(const ValueKey('settings-theme-import-apply')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('settings-theme-import-error')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('settings-theme-import-field')),
          findsOneWidget,
        );
        expect(container.read(appSettingsProvider).customThemePreset, isEmpty);

        await tester.enterText(
          find.byKey(const ValueKey('settings-theme-import-field')),
          encodeThemePreset(_darkPreset),
        );
        await tester.tap(
          find.byKey(const ValueKey('settings-theme-import-apply')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('settings-theme-import-field')),
          findsNothing,
        );
        expect(
          container.read(appSettingsProvider).customThemePreset,
          contains('Teal Night'),
        );
        final status = tester.widget<Text>(
          find.byKey(const ValueKey('settings-theme-preset-status')),
        );
        expect(status.data, contains('Teal Night'));

        // Reset clears the custom preset and disables the reset button again.
        await reveal(const ValueKey('settings-theme-reset'));
        await tester.tap(find.byKey(const ValueKey('settings-theme-reset')));
        await tester.pumpAndSettle();
        expect(container.read(appSettingsProvider).customThemePreset, isEmpty);
        final resetButton = tester.widget<OutlinedButton>(
          find.byKey(const ValueKey('settings-theme-reset')),
        );
        expect(resetButton.onPressed, isNull);

        // Restart tour clears the flag and raises the overlay trigger.
        await reveal(const ValueKey('settings-onboarding-restart'));
        await tester.runAsync(
          () => container
              .read(appSettingsProvider.notifier)
              .setOnboardingDone(true),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('settings-onboarding-restart')),
        );
        await tester.pump();
        expect(container.read(appSettingsProvider).onboardingDone, isFalse);
        expect(container.read(onboardingVisibleProvider), isTrue);

        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 60));
        });
        final raw = await tester.runAsync(
          () => h.db.getSetting('app.settings'),
        );
        expect(raw, contains('"canvasArt":true'));
        expect(raw, contains('"compactDesktop":true'));
      },
    );
  });
}
