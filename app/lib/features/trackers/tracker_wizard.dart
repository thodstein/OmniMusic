import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_settings.dart';
import '../../core/l10n.dart';
import '../../core/public_keys.dart';
import '../../core/secret_store.dart';
import 'tracker_controller.dart';

/// Opens [url] in the platform browser. On Windows this launches the default browser;
/// on Android (where no url_launcher dependency is bundled) the URL is copied to the
/// clipboard so the user can paste it into the browser.
Future<void> defaultOpenTrackerUrl(String url) async {
  if (Platform.isWindows) {
    await Process.start('cmd', ['/c', 'start', '', url]);
    return;
  }
  if (Platform.isLinux) {
    await Process.start('xdg-open', [url]);
    return;
  }
  if (Platform.isMacOS) {
    await Process.start('open', [url]);
    return;
  }
  await Clipboard.setData(ClipboardData(text: url));
}

typedef UrlOpener = Future<void> Function(String url);

/// Opens the tracker onboarding wizard (Last.fm, ListenBrainz, AcoustID).
Future<void> showTrackerWizard(
  BuildContext context, {
  UrlOpener? openUrl,
  Duration pollInterval = const Duration(milliseconds: 2500),
  Duration pollTimeout = const Duration(minutes: 5),
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => TrackerWizard(
      openUrl: openUrl,
      pollInterval: pollInterval,
      pollTimeout: pollTimeout,
    ),
  );
}

/// Onboarding wizard with three sections: Last.fm web/password auth, ListenBrainz user token
/// and AcoustID personal user key. Secrets live only in `flutter_secure_storage`.
class TrackerWizard extends ConsumerStatefulWidget {
  const TrackerWizard({
    super.key,
    this.openUrl,
    this.pollInterval = const Duration(milliseconds: 2500),
    this.pollTimeout = const Duration(minutes: 5),
  });

  final UrlOpener? openUrl;
  final Duration pollInterval;
  final Duration pollTimeout;

  @override
  ConsumerState<TrackerWizard> createState() => _TrackerWizardState();
}

class _TrackerWizardState extends ConsumerState<TrackerWizard>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final TabController _tabs;
  final TextEditingController _lastfmUser = TextEditingController();
  final TextEditingController _lastfmPassword = TextEditingController();
  final TextEditingController _listenbrainzToken = TextEditingController();
  final TextEditingController _acoustidKey = TextEditingController();

  bool _lastFmPasswordMode = false;
  bool _lastFmStarting = false;
  bool _lastFmChecking = false;
  String? _lastFmToken;
  String? _lastFmApiKey;
  String? _lastFmApiSecret;
  String? _lastFmAuthUrl;
  String? _lastFmStatus;
  String? _lastFmError;
  Timer? _pollTimer;
  Timer? _timeoutTimer;

  bool _listenbrainzBusy = false;
  String? _listenbrainzStatus;
  String? _listenbrainzError;

  bool _acoustidBusy = false;
  String? _acoustidStatus;
  String? _acoustidError;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 3, vsync: this);
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadSavedKeys());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopPolling();
    _tabs.dispose();
    _lastfmUser.dispose();
    _lastfmPassword.dispose();
    _listenbrainzToken.dispose();
    _acoustidKey.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        _lastFmToken != null &&
        !_lastFmPasswordMode &&
        !_lastFmChecking) {
      unawaited(_checkLastFmSession());
    }
  }

  Future<void> _loadSavedKeys() async {
    final store = ref.read(secretStoreProvider);
    final acoustid = await ref
        .read(trackerControllerProvider.notifier)
        .loadAcoustidUserKey();
    final token = await store.read(TrackerSecretKeys.listenbrainzToken) ?? '';
    if (!mounted) return;
    if (acoustid.isNotEmpty) _acoustidKey.text = acoustid;
    if (token.isNotEmpty) _listenbrainzToken.text = token;
  }

  Future<bool> _openUrl(String url) async {
    final opener = widget.openUrl ?? defaultOpenTrackerUrl;
    try {
      await opener(url);
      return true;
    } catch (_) {
      // Browser launch is best-effort; the URL stays visible/selectable for manual opening.
      return false;
    }
  }

  void _startPolling() {
    _stopPolling();
    if (_lastFmToken == null) return;
    _pollTimer = Timer.periodic(
      widget.pollInterval,
      (_) => unawaited(_checkLastFmSession()),
    );
    _timeoutTimer = Timer(widget.pollTimeout, () {
      _stopPolling();
      if (!mounted) return;
      setState(() {
        _lastFmStatus = null;
        _lastFmError = context.tr(
          'Время ожидания подтверждения Last.fm истекло — начните вход заново',
        );
      });
    });
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
    _timeoutTimer?.cancel();
    _timeoutTimer = null;
  }

  Future<void> _startLastFmWebAuth() async {
    if (_lastFmStarting) return;
    setState(() {
      _lastFmStarting = true;
      _lastFmError = null;
      _lastFmStatus = context.tr('Получаем токен Last.fm…');
    });
    try {
      final controller = ref.read(trackerControllerProvider.notifier);
      final start = await controller.startLastFmWebAuth();
      if (!mounted) return;
      setState(() {
        _lastFmStarting = false;
        _lastFmToken = start.token;
        _lastFmApiKey = start.apiKey;
        _lastFmApiSecret = start.apiSecret;
        _lastFmAuthUrl = start.authUrl;
        _lastFmStatus = context.tr(
          'Откройте страницу Last.fm, подтвердите доступ и нажмите «Я подтвердил».',
        );
      });
      final opened = await _openUrl(start.authUrl);
      if (!mounted) return;
      if (!opened) {
        setState(
          () => _lastFmError = context.tr(
            'Не удалось открыть браузер — скопируйте ссылку вручную.',
          ),
        );
      } else if (Platform.isAndroid) {
        setState(
          () => _lastFmStatus = context.tr(
            'Ссылка скопирована в буфер обмена — откройте её в браузере и подтвердите доступ.',
          ),
        );
      }
      _startPolling();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _lastFmStarting = false;
        _lastFmStatus = null;
        _lastFmError = describeTrackerError(error);
      });
    }
  }

  Future<void> _checkLastFmSession() async {
    final token = _lastFmToken;
    if (token == null || _lastFmChecking) return;
    if (!mounted) return;
    setState(() {
      _lastFmChecking = true;
      _lastFmError = null;
    });
    try {
      final controller = ref.read(trackerControllerProvider.notifier);
      final outcome = await controller.completeLastFmWebAuth(
        token: token,
        apiKey: _lastFmApiKey,
        apiSecret: _lastFmApiSecret,
      );
      if (!mounted) return;
      switch (outcome.status) {
        case LastFmWebAuthStatus.authorized:
          _stopPolling();
          setState(() {
            _lastFmChecking = false;
            _lastFmToken = null;
            _lastFmAuthUrl = null;
            _lastFmStatus = outcome.message ?? context.tr('Last.fm подключён');
          });
        case LastFmWebAuthStatus.pending:
          setState(() {
            _lastFmChecking = false;
            _lastFmStatus =
                outcome.message ??
                context.tr('Ожидаем подтверждение на сайте Last.fm…');
          });
        case LastFmWebAuthStatus.failed:
          _stopPolling();
          setState(() {
            _lastFmChecking = false;
            _lastFmStatus = null;
            _lastFmError =
                outcome.message ??
                context.tr('Не удалось получить сессию Last.fm');
          });
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _lastFmChecking = false;
        _lastFmError = describeTrackerError(error);
      });
    }
  }

  Future<void> _loginLastFmWithPassword() async {
    final username = _lastfmUser.text.trim();
    final password = _lastfmPassword.text;
    if (username.isEmpty || password.isEmpty) {
      setState(() {
        _lastFmError = context.tr('Укажите логин и пароль Last.fm');
        _lastFmStatus = null;
      });
      return;
    }
    setState(() {
      _lastFmStarting = true;
      _lastFmError = null;
      _lastFmStatus = context.tr('Вход в Last.fm…');
    });
    try {
      final controller = ref.read(trackerControllerProvider.notifier);
      await controller.configureLastfm(
        apiKey: '',
        apiSecret: '',
        username: username,
        password: password,
      );
      _lastfmPassword.clear();
      if (!mounted) return;
      final tracker = ref.read(trackerControllerProvider);
      final failed = tracker.error != null && !tracker.lastfmConfigured;
      setState(() {
        _lastFmStarting = false;
        _lastFmError = failed ? tracker.error : null;
        _lastFmStatus = failed
            ? null
            : (tracker.info ?? context.tr('Last.fm подключён'));
      });
    } catch (error) {
      _lastfmPassword.clear();
      if (!mounted) return;
      setState(() {
        _lastFmStarting = false;
        _lastFmStatus = null;
        _lastFmError = describeTrackerError(error);
      });
    }
  }

  Future<void> _pasteListenbrainzToken() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (!mounted) return;
    if (text.isEmpty) {
      setState(() {
        _listenbrainzError = context.tr('Буфер обмена пуст');
        _listenbrainzStatus = null;
      });
      return;
    }
    _listenbrainzToken.text = text;
    setState(() {
      _listenbrainzError = null;
      _listenbrainzStatus = context.tr(
        'Токен вставлен из буфера — нажмите «Проверить и сохранить»',
      );
    });
  }

  Future<void> _openListenbrainzSettings() async {
    const url = 'https://listenbrainz.org/settings/';
    final opened = await _openUrl(url);
    if (!mounted) return;
    setState(() {
      if (!opened) {
        _listenbrainzError = context.trArgs(
          'Не удалось открыть браузер — откройте вручную: {0}',
          [url],
        );
        return;
      }
      _listenbrainzError = null;
      _listenbrainzStatus = Platform.isAndroid
          ? context.tr(
              'Ссылка скопирована в буфер обмена — откройте её в браузере, скопируйте токен и вставьте сюда.',
            )
          : context.tr(
              'ListenBrainz → Settings → API tokens: скопируйте пользовательский токен.',
            );
    });
  }

  Future<void> _connectListenbrainz() async {
    if (_listenbrainzBusy) return;
    final token = _listenbrainzToken.text.trim();
    if (token.isEmpty) {
      setState(() {
        _listenbrainzError = context.tr('Введите токен ListenBrainz');
        _listenbrainzStatus = null;
      });
      return;
    }
    setState(() {
      _listenbrainzBusy = true;
      _listenbrainzError = null;
      _listenbrainzStatus = context.tr('Проверяем токен ListenBrainz…');
    });
    final outcome = await ref
        .read(trackerControllerProvider.notifier)
        .connectListenBrainz(token);
    if (!mounted) return;
    setState(() {
      _listenbrainzBusy = false;
      _listenbrainzError = outcome.ok ? null : outcome.message;
      _listenbrainzStatus = outcome.ok ? outcome.message : null;
    });
  }

  Future<void> _openAcoustidKeys() async {
    const url = 'https://acoustid.org/api-keys';
    final opened = await _openUrl(url);
    if (!mounted) return;
    setState(() {
      if (!opened) {
        _acoustidError = context.trArgs(
          'Не удалось открыть браузер — откройте вручную: {0}',
          [url],
        );
        return;
      }
      _acoustidError = null;
      _acoustidStatus = Platform.isAndroid
          ? context.tr(
              'Ссылка скопирована в буфер обмена — получите personal user key на acoustid.org/api-keys и вставьте его сюда.',
            )
          : context.tr(
              'Создайте application и скопируйте personal user key на acoustid.org/api-keys.',
            );
    });
  }

  Future<void> _saveAcoustidKey() async {
    if (_acoustidBusy) return;
    final key = _acoustidKey.text.trim();
    setState(() {
      _acoustidBusy = true;
      _acoustidError = null;
      _acoustidStatus = null;
    });
    try {
      final controller = ref.read(trackerControllerProvider.notifier);
      await controller.saveAcoustidUserKey(key);
      if (!mounted) return;
      setState(() {
        _acoustidBusy = false;
        _acoustidStatus = key.isEmpty
            ? context.tr('Ключ AcoustID очищен')
            : context.tr(
                'Ключ AcoustID сохранён и будет отправлен как user=<key> при распознавании. '
                'Если AcoustID вернёт ошибку 21 (user_key_required), проверьте ключ на acoustid.org/api-keys.',
              );
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _acoustidBusy = false;
        _acoustidError = describeTrackerError(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context).size;
    final width = media.width < 632 ? media.width - 32 : 600.0;
    final height = (media.height * 0.82).clamp(380.0, 640.0);
    return Dialog(
      key: const ValueKey('tracker-wizard'),
      insetPadding: const EdgeInsets.all(16),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: width,
        height: height,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 8, 0),
              child: Row(
                children: [
                  Icon(
                    Icons.auto_awesome_rounded,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      context.tr('Мастер подключения трекеров'),
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('tracker-wizard-close'),
                    tooltip: context.tr('Закрыть'),
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            TabBar(
              controller: _tabs,
              tabs: const [
                Tab(
                  key: ValueKey('tracker-wizard-tab-lastfm'),
                  text: 'Last.fm',
                ),
                Tab(
                  key: ValueKey('tracker-wizard-tab-listenbrainz'),
                  text: 'ListenBrainz',
                ),
                Tab(
                  key: ValueKey('tracker-wizard-tab-acoustid'),
                  text: 'AcoustID',
                ),
              ],
            ),
            Expanded(
              child: TabBarView(
                controller: _tabs,
                children: [
                  _buildLastFmTab(context),
                  _buildListenbrainzTab(context),
                  _buildAcoustidTab(context),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLastFmTab(BuildContext context) {
    final tracker = ref.watch(trackerControllerProvider);
    final busy = _lastFmStarting || tracker.busy;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            tracker.lastfmConfigured
                ? context.trArgs('Last.fm подключён: {0}', [
                    tracker.lastfmUsername,
                  ])
                : context.tr('Last.fm не настроен'),
            key: const ValueKey('tracker-wizard-lastfm-state'),
            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Text(
            context.tr(
              'Вход через браузер: приложение получит токен, откроет страницу Last.fm '
              'для подтверждения и сохранит только session key в защищённом хранилище. '
              'Пароль не сохраняется.',
            ),
            style: const TextStyle(fontSize: 12, height: 1.35),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            children: [
              ChoiceChip(
                key: const ValueKey('tracker-wizard-lastfm-mode-web'),
                label: Text(context.tr('Через браузер')),
                selected: !_lastFmPasswordMode,
                onSelected: (_) => setState(() {
                  _lastFmPasswordMode = false;
                  _lastFmError = null;
                }),
              ),
              ChoiceChip(
                key: const ValueKey('tracker-wizard-lastfm-mode-password'),
                label: Text(context.tr('Пароль')),
                selected: _lastFmPasswordMode,
                onSelected: (_) => setState(() {
                  _lastFmPasswordMode = true;
                  _stopPolling();
                  _lastFmError = null;
                  _lastFmStatus = null;
                }),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (!_lastFmPasswordMode) ...[
            FilledButton.icon(
              key: const ValueKey('tracker-wizard-lastfm-web-login'),
              onPressed: busy ? null : _startLastFmWebAuth,
              icon: const Icon(Icons.login_rounded, size: 18),
              label: Text(context.tr('Войти через Last.fm')),
            ),
            if (_lastFmAuthUrl != null) ...[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest
                      .withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: SelectableText(
                  _lastFmAuthUrl!,
                  key: const ValueKey('tracker-wizard-lastfm-url'),
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11.5,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    key: const ValueKey('tracker-wizard-lastfm-open-url'),
                    onPressed: () => unawaited(
                      _openUrl(_lastFmAuthUrl!).then((opened) {
                        if (!mounted) return;
                        setState(() {
                          _lastFmError = opened
                              ? null
                              : context.tr(
                                  'Не удалось открыть браузер — скопируйте ссылку вручную.',
                                );
                        });
                      }),
                    ),
                    icon: const Icon(Icons.open_in_browser_rounded, size: 18),
                    label: Text(context.tr('Открыть страницу')),
                  ),
                  FilledButton.icon(
                    key: const ValueKey('tracker-wizard-lastfm-confirm'),
                    onPressed: _lastFmChecking
                        ? null
                        : () => unawaited(_checkLastFmSession()),
                    icon: const Icon(Icons.check_rounded, size: 18),
                    label: Text(context.tr('Я подтвердил')),
                  ),
                ],
              ),
            ],
          ] else ...[
            TextField(
              key: const ValueKey('tracker-wizard-lastfm-username'),
              controller: _lastfmUser,
              decoration: InputDecoration(
                isDense: true,
                labelText: context.tr('Last.fm логин'),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const ValueKey('tracker-wizard-lastfm-password'),
              controller: _lastfmPassword,
              obscureText: true,
              decoration: InputDecoration(
                isDense: true,
                labelText: context.tr('Last.fm пароль (не сохраняется)'),
              ),
              onSubmitted: (_) => unawaited(_loginLastFmWithPassword()),
            ),
            const SizedBox(height: 10),
            FilledButton.icon(
              key: const ValueKey('tracker-wizard-lastfm-password-login'),
              onPressed: busy
                  ? null
                  : () => unawaited(_loginLastFmWithPassword()),
              icon: const Icon(Icons.key_rounded, size: 18),
              label: Text(context.tr('Войти по паролю')),
            ),
            const SizedBox(height: 8),
            Text(
              context.tr(
                'Пароль используется только для получения session key и сразу '
                'очищается; в хранилище остаётся только session key.',
              ),
              style: const TextStyle(fontSize: 11.5),
            ),
          ],
          _WizardMessage(text: _lastFmStatus, isError: false),
          _WizardMessage(text: _lastFmError, isError: true),
        ],
      ),
    );
  }

  Widget _buildListenbrainzTab(BuildContext context) {
    final tracker = ref.watch(trackerControllerProvider);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            tracker.listenbrainzConfigured
                ? context.trArgs('ListenBrainz подключён: {0}', [
                    tracker.listenbrainzUsername,
                  ])
                : context.tr('ListenBrainz не настроен'),
            key: const ValueKey('tracker-wizard-listenbrainz-state'),
            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Text(
            context.tr(
              'У ListenBrainz для скробблинга нет OAuth — нужен пользовательский токен '
              'из настроек ListenBrainz (Settings → API tokens). Проверка выполняется '
              'одним запросом validate-token (лимит 1 запрос/с), токен сохраняется '
              'только в защищённом хранилище.',
            ),
            style: const TextStyle(fontSize: 12, height: 1.35),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const ValueKey('tracker-wizard-listenbrainz-open'),
            onPressed: () => unawaited(_openListenbrainzSettings()),
            icon: const Icon(Icons.open_in_browser_rounded, size: 18),
            label: Text(context.tr('Открыть настройки ListenBrainz')),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('tracker-wizard-listenbrainz-token'),
            controller: _listenbrainzToken,
            obscureText: true,
            decoration: const InputDecoration(
              isDense: true,
              labelText: 'ListenBrainz user token',
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                key: const ValueKey('tracker-wizard-listenbrainz-paste'),
                onPressed: () => unawaited(_pasteListenbrainzToken()),
                icon: const Icon(Icons.content_paste_rounded, size: 18),
                label: Text(context.tr('Вставить из буфера')),
              ),
              FilledButton.icon(
                key: const ValueKey('tracker-wizard-listenbrainz-save'),
                onPressed: _listenbrainzBusy
                    ? null
                    : () => unawaited(_connectListenbrainz()),
                icon: const Icon(Icons.verified_rounded, size: 18),
                label: Text(context.tr('Проверить и сохранить')),
              ),
            ],
          ),
          _WizardMessage(text: _listenbrainzStatus, isError: false),
          _WizardMessage(text: _listenbrainzError, isError: true),
        ],
      ),
    );
  }

  Widget _buildAcoustidTab(BuildContext context) {
    final settings = ref.watch(appSettingsProvider);
    final savedKey = settings.acoustidKey.trim();
    final hasPersonalKey =
        savedKey.isNotEmpty && savedKey != PublicKeys.acoustidApplicationKey;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            hasPersonalKey
                ? context.tr('AcoustID user key сохранён')
                : context.tr('AcoustID user key не указан'),
            key: const ValueKey('tracker-wizard-acoustid-state'),
            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Text(
            context.tr(
              'С 2027 года AcoustID требует персональный user key вместе со встроенным '
              'ключом приложения (иначе ошибка 21 user_key_required). Ключ отправляется '
              'как параметр user=<key> при распознавании и хранится только в защищённом '
              'хранилище.',
            ),
            style: const TextStyle(fontSize: 12, height: 1.35),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const ValueKey('tracker-wizard-acoustid-open'),
            onPressed: () => unawaited(_openAcoustidKeys()),
            icon: const Icon(Icons.open_in_browser_rounded, size: 18),
            label: Text(context.tr('Открыть acoustid.org/api-keys')),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('tracker-wizard-acoustid-key'),
            controller: _acoustidKey,
            obscureText: true,
            decoration: const InputDecoration(
              isDense: true,
              labelText: 'AcoustID user key',
            ),
          ),
          const SizedBox(height: 10),
          FilledButton.icon(
            key: const ValueKey('tracker-wizard-acoustid-save'),
            onPressed: _acoustidBusy
                ? null
                : () => unawaited(_saveAcoustidKey()),
            icon: const Icon(Icons.save_rounded, size: 18),
            label: Text(context.tr('Проверить и сохранить')),
          ),
          const SizedBox(height: 8),
          Text(
            context.tr(
              'Отдельного эндпоинта проверки user key нет: ключ сохраняется и '
              'проверяется при первом распознавании. При ошибке 21 '
              '(user_key_required) будет показана подсказка со ссылкой на '
              'acoustid.org/api-keys.',
            ),
            style: const TextStyle(fontSize: 11.5),
          ),
          _WizardMessage(text: _acoustidStatus, isError: false),
          _WizardMessage(text: _acoustidError, isError: true),
        ],
      ),
    );
  }
}

class _WizardMessage extends StatelessWidget {
  const _WizardMessage({this.text, required this.isError});

  final String? text;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final value = text;
    if (value == null || value.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final color = isError ? scheme.error : scheme.primary;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Text(
        context.tr(value),
        key: ValueKey(isError ? 'tracker-wizard-error' : 'tracker-wizard-info'),
        style: TextStyle(
          fontSize: 12,
          height: 1.35,
          color: isError ? scheme.error : scheme.onSurface,
        ),
      ),
    );
  }
}
