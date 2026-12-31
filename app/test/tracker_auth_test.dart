import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnimusic/core/app_settings.dart';
import 'package:omnimusic/core/core_bridge.dart';
import 'package:omnimusic/core/platform_services.dart';
import 'package:omnimusic/core/providers.dart';
import 'package:omnimusic/core/public_keys.dart';
import 'package:omnimusic/core/secret_store.dart';
import 'package:omnimusic/core/vpn_secret_store.dart';
import 'package:omnimusic/features/settings/settings_page.dart';
import 'package:omnimusic/features/trackers/tracker_controller.dart';
import 'package:omnimusic/features/trackers/tracker_wizard.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;

import 'support/fakes.dart';
import 'support/harness.dart';

class _WizardBridge extends FakeCoreBridge {
  String authToken = 'token-123';
  String sessionKey = 'session-xyz';
  String sessionUser = 'alice';
  int pendingSessions = 0;

  int authTokenCalls = 0;
  int authSessionCalls = 0;
  final List<Map<String, String>> lastfmTokenArgs = [];
  final List<Map<String, String>> lastfmSessionArgs = [];
  final List<Map<String, String>> lastfmMobileArgs = [];

  bool listenbrainzValid = true;
  String listenbrainzUser = 'lbuser';
  String? listenbrainzMessage;
  int listenbrainzInfoCalls = 0;

  String? lastAcoustidUserKey;
  int acoustidUserKeyCalls = 0;

  @override
  Future<String> lastfmAuthToken({
    required String apiKey,
    required String apiSecret,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    authTokenCalls++;
    lastfmTokenArgs.add({
      'key': apiKey,
      'secret': apiSecret,
      'mode': mode.name,
      'socks': '${socksPort ?? ''}',
    });
    return authToken;
  }

  @override
  Future<({String sessionKey, String username})> lastfmAuthSession({
    required String apiKey,
    required String apiSecret,
    required String token,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    authSessionCalls++;
    lastfmSessionArgs.add({
      'key': apiKey,
      'secret': apiSecret,
      'token': token,
      'mode': mode.name,
    });
    if (pendingSessions > 0) {
      pendingSessions--;
      throw Exception(
        'api error 14: Last.fm token has not been authorized yet (code 14)',
      );
    }
    return (sessionKey: sessionKey, username: sessionUser);
  }

  @override
  Future<String> lastfmAuth({
    required String apiKey,
    required String apiSecret,
    required String username,
    required String password,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    lastfmMobileArgs.add({
      'key': apiKey,
      'secret': apiSecret,
      'username': username,
      'password': password,
    });
    return 'session-mobile';
  }

  @override
  Future<({bool valid, String username, String? message})>
  listenbrainzValidateTokenInfo({
    required String token,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    listenbrainzInfoCalls++;
    if (!listenbrainzValid) {
      return (
        valid: false,
        username: '',
        message: listenbrainzMessage ?? 'ListenBrainz token is invalid',
      );
    }
    return (
      valid: true,
      username: listenbrainzUser,
      message: listenbrainzMessage ?? 'Токен действителен',
    );
  }

  @override
  Future<String> acoustidLookupJsonWithUserKey({
    required String fingerprint,
    required int durationS,
    required String clientKey,
    required String userKey,
    required rust.VpnMode mode,
    int? socksPort,
  }) async {
    acoustidUserKeyCalls++;
    lastAcoustidUserKey = userKey;
    return '[]';
  }
}

List<Override> _overrides(Harness h, FakeCoreBridge bridge) => [
  coreBridgeProvider.overrideWithValue(bridge),
  appDatabaseProvider.overrideWithValue(h.db),
  audioEngineProvider.overrideWithValue(h.engine),
  vpnSecretStoreProvider.overrideWithValue(h.secrets),
  crashLogDirProvider.overrideWithValue(h.tempDir.path),
  storageRootProvider.overrideWithValue(h.tempDir.path),
  secretStoreProvider.overrideWithValue(h.secrets.secrets),
  platformServicesProvider.overrideWithValue(h.platform),
];

Widget _wizardApp(
  Harness h,
  FakeCoreBridge bridge, {
  UrlOpener? openUrl,
  Duration pollInterval = const Duration(minutes: 10),
}) {
  return ProviderScope(
    overrides: _overrides(h, bridge),
    child: MaterialApp(
      home: Scaffold(
        body: TrackerWizard(openUrl: openUrl, pollInterval: pollInterval),
      ),
    ),
  );
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 20));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'tracker error helpers explain pending auth, rate limits and error 21',
    () {
      expect(
        isLastFmAuthPending(
          Exception('api error 14: Last.fm token has not been authorized yet'),
        ),
        isTrue,
      );
      expect(
        describeTrackerError(
          Exception('api error 14: Last.fm token has not been authorized yet'),
        ),
        contains('не подтверждён'),
      );
      expect(
        describeTrackerError(Exception('api error 4: Authentication Failed')),
        contains('отклонил авторизацию'),
      );
      expect(
        describeTrackerError(Exception('api error 33: Rate limit exceeded')),
        contains('лимит'),
      );
      expect(
        describeTrackerError(
          Exception(
            'api error 21: AcoustID requires a personal user key (error 21, user_key_required)',
          ),
        ),
        allOf(contains('ошибка 21'), contains('acoustid.org/api-keys')),
      );
      expect(
        describeTrackerError(
          Exception('api error 401: ListenBrainz token is invalid'),
        ),
        contains('ListenBrainz'),
      );
    },
  );

  testWidgets(
    'Last.fm wizard performs web auth, handles pending and saves session',
    (tester) async {
      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      final bridge = _WizardBridge()..pendingSessions = 1;
      final opened = <String>[];
      await tester.pumpWidget(
        _wizardApp(h, bridge, openUrl: (url) async => opened.add(url)),
      );
      await _settle(tester);

      expect(find.byKey(const ValueKey('tracker-wizard')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('tracker-wizard-lastfm-web-login')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('tracker-wizard-lastfm-mode-password')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('tracker-wizard-lastfm-web-login')),
      );
      await _settle(tester);

      expect(bridge.authTokenCalls, 1);
      expect(bridge.lastfmTokenArgs.single['key'], PublicKeys.lastFmApiKey);
      expect(
        bridge.lastfmTokenArgs.single['secret'],
        PublicKeys.lastFmApiSecret,
      );
      expect(opened, hasLength(1));
      expect(
        opened.single,
        'https://www.last.fm/api/auth/?api_key=${PublicKeys.lastFmApiKey}&token=token-123',
      );
      expect(
        find.byKey(const ValueKey('tracker-wizard-lastfm-url')),
        findsOneWidget,
      );

      // First "Я подтвердил": Last.fm says the token is not authorized yet -> pending, no save.
      await tester.tap(
        find.byKey(const ValueKey('tracker-wizard-lastfm-confirm')),
      );
      await _settle(tester);
      expect(bridge.authSessionCalls, 1);
      expect(
        h.secrets.secrets.values[TrackerSecretKeys.lastfmSessionKey],
        isNull,
      );
      expect(find.textContaining('Ожидаем подтверждение'), findsOneWidget);

      // Second "Я подтвердил": session is returned and stored.
      await tester.tap(
        find.byKey(const ValueKey('tracker-wizard-lastfm-confirm')),
      );
      await _settle(tester);
      expect(bridge.authSessionCalls, 2);
      expect(
        h.secrets.secrets.values[TrackerSecretKeys.lastfmSessionKey],
        'session-xyz',
      );
      expect(
        h.secrets.secrets.values[TrackerSecretKeys.lastfmUsername],
        'alice',
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byKey(const ValueKey('tracker-wizard'))),
      );
      expect(
        container.read(trackerControllerProvider).lastfmConfigured,
        isTrue,
      );
      expect(container.read(appSettingsProvider).lastfmEnabled, isTrue);
      expect(
        h.secrets.secrets.values.values.any(
          (value) => value == bridge.lastfmTokenArgs.single['secret'],
        ),
        isTrue,
      );
    },
  );

  testWidgets(
    'Last.fm wizard polls auth.getSession and completes automatically',
    (tester) async {
      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      final bridge = _WizardBridge()..pendingSessions = 1;
      await tester.pumpWidget(
        _wizardApp(
          h,
          bridge,
          openUrl: (_) async {},
          pollInterval: const Duration(milliseconds: 40),
        ),
      );
      await _settle(tester);
      await tester.tap(
        find.byKey(const ValueKey('tracker-wizard-lastfm-web-login')),
      );
      await _settle(tester);
      expect(bridge.authTokenCalls, 1);

      // First poll: still pending.
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump();
      expect(bridge.authSessionCalls, 1);
      expect(
        h.secrets.secrets.values[TrackerSecretKeys.lastfmSessionKey],
        isNull,
      );

      // Second poll: authorized and polling stops.
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump();
      expect(bridge.authSessionCalls, 2);
      expect(
        h.secrets.secrets.values[TrackerSecretKeys.lastfmSessionKey],
        'session-xyz',
      );
      expect(find.textContaining('Last.fm подключён'), findsWidgets);
    },
  );

  testWidgets(
    'Last.fm password fallback authenticates without persisting password',
    (tester) async {
      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      final bridge = _WizardBridge();
      await tester.pumpWidget(_wizardApp(h, bridge));
      await _settle(tester);

      await tester.tap(
        find.byKey(const ValueKey('tracker-wizard-lastfm-mode-password')),
      );
      await _settle(tester);
      await tester.enterText(
        find.byKey(const ValueKey('tracker-wizard-lastfm-username')),
        'bob',
      );
      await tester.enterText(
        find.byKey(const ValueKey('tracker-wizard-lastfm-password')),
        'hunter2',
      );
      await tester.tap(
        find.byKey(const ValueKey('tracker-wizard-lastfm-password-login')),
      );
      await _settle(tester);

      expect(bridge.lastfmMobileArgs, hasLength(1));
      expect(bridge.lastfmMobileArgs.single['username'], 'bob');
      expect(bridge.lastfmMobileArgs.single['password'], 'hunter2');
      expect(
        h.secrets.secrets.values[TrackerSecretKeys.lastfmSessionKey],
        'session-mobile',
      );
      expect(h.secrets.secrets.values[TrackerSecretKeys.lastfmUsername], 'bob');
      expect(
        h.secrets.secrets.values.values.every((value) => value != 'hunter2'),
        isTrue,
      );
      final passwordField = tester.widget<TextField>(
        find.byKey(const ValueKey('tracker-wizard-lastfm-password')),
      );
      expect(passwordField.controller?.text, isEmpty);
    },
  );

  testWidgets('ListenBrainz wizard pastes, validates and stores the token', (
    tester,
  ) async {
    final h = (await tester.runAsync(createHarness))!;
    addTearDown(() async => tester.runAsync(h.dispose));
    final bridge = _WizardBridge();
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.getData') {
          return <String, dynamic>{'text': 'lb-pasted-token'};
        }
        if (call.method == 'Clipboard.setData') return null;
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.pumpWidget(_wizardApp(h, bridge));
    await _settle(tester);
    await tester.tap(
      find.byKey(const ValueKey('tracker-wizard-tab-listenbrainz')),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('tracker-wizard-listenbrainz-open')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('tracker-wizard-listenbrainz-paste')),
    );
    await _settle(tester);
    final tokenField = tester.widget<TextField>(
      find.byKey(const ValueKey('tracker-wizard-listenbrainz-token')),
    );
    expect(tokenField.controller?.text, 'lb-pasted-token');

    await tester.tap(
      find.byKey(const ValueKey('tracker-wizard-listenbrainz-save')),
    );
    await _settle(tester);
    expect(bridge.listenbrainzInfoCalls, 1);
    expect(
      h.secrets.secrets.values[TrackerSecretKeys.listenbrainzToken],
      'lb-pasted-token',
    );
    expect(
      h.secrets.secrets.values[TrackerSecretKeys.listenbrainzUser],
      'lbuser',
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byKey(const ValueKey('tracker-wizard'))),
    );
    expect(
      container.read(trackerControllerProvider).listenbrainzConfigured,
      isTrue,
    );
    expect(container.read(appSettingsProvider).listenbrainzEnabled, isTrue);
  });

  testWidgets('ListenBrainz wizard shows a clear error for an invalid token', (
    tester,
  ) async {
    final h = (await tester.runAsync(createHarness))!;
    addTearDown(() async => tester.runAsync(h.dispose));
    final bridge = _WizardBridge()
      ..listenbrainzValid = false
      ..listenbrainzMessage = 'ListenBrainz token is invalid: revoked';
    await tester.pumpWidget(_wizardApp(h, bridge));
    await _settle(tester);
    await tester.tap(
      find.byKey(const ValueKey('tracker-wizard-tab-listenbrainz')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('tracker-wizard-listenbrainz-token')),
      'bad-token',
    );
    await tester.tap(
      find.byKey(const ValueKey('tracker-wizard-listenbrainz-save')),
    );
    await _settle(tester);
    expect(bridge.listenbrainzInfoCalls, 1);
    expect(
      h.secrets.secrets.values[TrackerSecretKeys.listenbrainzToken],
      isNull,
    );
    expect(find.textContaining('недействителен'), findsOneWidget);
  });

  testWidgets(
    'AcoustID wizard saves user key and keeps legacy settings synced',
    (tester) async {
      final h = (await tester.runAsync(createHarness))!;
      addTearDown(() async => tester.runAsync(h.dispose));
      final bridge = _WizardBridge();
      await tester.pumpWidget(_wizardApp(h, bridge));
      await _settle(tester);
      await tester.tap(
        find.byKey(const ValueKey('tracker-wizard-tab-acoustid')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('tracker-wizard-acoustid-open')),
        findsOneWidget,
      );
      expect(find.textContaining('user_key_required'), findsWidgets);
      await tester.enterText(
        find.byKey(const ValueKey('tracker-wizard-acoustid-key')),
        'user-key-123',
      );
      await tester.tap(
        find.byKey(const ValueKey('tracker-wizard-acoustid-save')),
      );
      await _settle(tester);

      expect(
        h.secrets.secrets.values[TrackerSecretKeys.acoustidUserKey],
        'user-key-123',
      );
      expect(
        h.secrets.secrets.values[TrackerSecretKeys.acoustidLegacyKey],
        'user-key-123',
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byKey(const ValueKey('tracker-wizard'))),
      );
      expect(container.read(appSettingsProvider).acoustidKey, 'user-key-123');
      expect(find.textContaining('сохранён'), findsWidgets);

      // The controller forwards the saved personal key to the lookup wrapper.
      final result = await tester.runAsync(
        () => container
            .read(trackerControllerProvider.notifier)
            .acoustidLookup(fingerprint: 'AQADtest', durationS: 120),
      );
      expect(result, '[]');
      expect(bridge.acoustidUserKeyCalls, 1);
      expect(bridge.lastAcoustidUserKey, 'user-key-123');
    },
  );

  testWidgets('Settings entry point opens the tracker wizard', (tester) async {
    final h = (await tester.runAsync(createHarness))!;
    addTearDown(() async => tester.runAsync(h.dispose));
    final bridge = _WizardBridge();
    await tester.pumpWidget(
      ProviderScope(
        overrides: _overrides(h, bridge),
        child: const MaterialApp(home: SettingsPage()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('settings-tracker-wizard')),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    expect(
      find.byKey(const ValueKey('settings-tracker-wizard')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('settings-tracker-wizard-note')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('settings-tracker-wizard')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('tracker-wizard')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('tracker-wizard-tab-listenbrainz')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('tracker-wizard-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('tracker-wizard')), findsNothing);
  });
}
