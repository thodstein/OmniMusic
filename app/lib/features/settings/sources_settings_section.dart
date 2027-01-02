import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';
import 'sources_controller.dart';
import 'web_login_page.dart';

const _cascadeLabels = <String, String>{
  'relays': 'Lossless-релеи',
  'deezer': 'Deezer (полный)',
  'qobuz': 'Qobuz FLAC',
  'monochrome': 'Monochrome FLAC',
  'ytm': 'YouTube Music',
  'yt_video': 'YouTube видео',
  'soundcloud': 'SoundCloud',
  'bandcamp': 'Bandcamp',
  'jiosaavn': 'JioSaavn',
  'muzofond': 'Muzofond',
  'audius': 'Audius',
  'preview': 'Превью 30 с',
};

/// Settings card for built-in full-track sources: cascade order, keyless sources,
/// Deezer ARL login, Qobuz login/token and Monochrome session/relay servers.
class SourcesSettingsSection extends ConsumerStatefulWidget {
  const SourcesSettingsSection({super.key});

  @override
  ConsumerState<SourcesSettingsSection> createState() =>
      _SourcesSettingsSectionState();
}

class _SourcesSettingsSectionState
    extends ConsumerState<SourcesSettingsSection> {
  final _deezerArl = TextEditingController();
  final _qobuzEmail = TextEditingController();
  final _qobuzPassword = TextEditingController();
  final _qobuzToken = TextEditingController();
  final _monoSession = TextEditingController();
  final _monoServers = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await ref.read(sourcesControllerProvider.notifier).ensureLoaded();
      if (!mounted) return;
      _syncFromState(ref.read(sourcesControllerProvider));
    });
  }

  @override
  void dispose() {
    _deezerArl.dispose();
    _qobuzEmail.dispose();
    _qobuzPassword.dispose();
    _qobuzToken.dispose();
    _monoSession.dispose();
    _monoServers.dispose();
    super.dispose();
  }

  /// Pre-fills non-secret fields from loaded status without overwriting user input.
  void _syncFromState(SourcesState state) {
    if (!state.loaded) return;
    final email = state.qobuzEmail ?? '';
    if (email.isNotEmpty && _qobuzEmail.text.trim().isEmpty) {
      _qobuzEmail.text = email;
    }
    final servers = state.monochromeServers.join('\n');
    if (servers.isNotEmpty && _monoServers.text.trim().isEmpty) {
      _monoServers.text = servers;
    }
  }

  Future<void> _submitDeezer() async {
    final controller = ref.read(sourcesControllerProvider.notifier);
    await controller.loginDeezer(_deezerArl.text);
    if (!mounted) return;
    final next = ref.read(sourcesControllerProvider);
    if (next.deezerLoggedIn && next.error == null) {
      _deezerArl.clear();
    }
  }

  Future<void> _logoutDeezer() async {
    await ref.read(sourcesControllerProvider.notifier).logoutDeezer();
  }

  /// Opens the Deezer WebView login (manual ARL fallback on desktop) and reuses the
  /// controller validation/persistence path.
  Future<void> _openDeezerWebLogin() async {
    final controller = ref.read(sourcesControllerProvider.notifier);
    final result = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => WebLoginPage(
          title: context.tr('Вход в Deezer'),
          description: context.tr(
            'Войдите в аккаунт Deezer — после входа cookie arl сохранится '
            'автоматически. На компьютере введите ARL вручную.',
          ),
          startUrl: 'https://www.deezer.com/login',
          browserUrl: 'https://www.deezer.com/login',
          extractor: extractDeezerArl,
          manualFields: [
            WebLoginManualField(
              key: 'arl',
              label: 'ARL cookie Deezer',
              hint: context.tr('cookie arl с deezer.com'),
            ),
          ],
          onSubmit: (values) =>
              controller.loginDeezerFromForm(values['arl'] ?? ''),
        ),
      ),
    );
    if (!mounted || result != true) return;
    _deezerArl.clear();
  }

  Future<void> _submitQobuz() async {
    final controller = ref.read(sourcesControllerProvider.notifier);
    await controller.loginQobuz(_qobuzEmail.text, _qobuzPassword.text);
    if (!mounted) return;
    final next = ref.read(sourcesControllerProvider);
    if (next.qobuzConfigured && next.error == null) {
      _qobuzPassword.clear();
    }
  }

  Future<void> _submitQobuzToken() async {
    final controller = ref.read(sourcesControllerProvider.notifier);
    await controller.loginQobuzToken(_qobuzToken.text);
    if (!mounted) return;
    final next = ref.read(sourcesControllerProvider);
    if (next.qobuzConfigured && next.error == null) {
      _qobuzToken.clear();
    }
  }

  Future<void> _logoutQobuz() async {
    await ref.read(sourcesControllerProvider.notifier).logoutQobuz();
  }

  /// Opens the Qobuz WebView login: polls `user_auth_token` in page storage and validates
  /// every candidate through the Rust core (manual token fallback on desktop).
  Future<void> _openQobuzWebLogin() async {
    final controller = ref.read(sourcesControllerProvider.notifier);
    final result = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => WebLoginPage(
          title: context.tr('Вход в Qobuz'),
          description: context.tr(
            'Войдите в аккаунт Qobuz — приложение само найдёт user_auth_token '
            'в браузере. На компьютере вставьте токен вручную.',
          ),
          startUrl: 'https://play.qobuz.com/login',
          browserUrl: 'https://play.qobuz.com/login',
          extractor: extractQobuzToken,
          manualFields: [
            WebLoginManualField(
              key: 'token',
              label: context.tr('Токен Qobuz (user_auth_token)'),
            ),
          ],
          onSubmit: (values) =>
              controller.loginQobuzTokenFromForm(values['token'] ?? ''),
        ),
      ),
    );
    if (!mounted || result != true) return;
    _qobuzToken.clear();
  }

  Future<void> _saveMonochrome() async {
    await ref
        .read(sourcesControllerProvider.notifier)
        .saveMonochrome(
          session: _monoSession.text,
          serversText: _monoServers.text,
        );
  }

  static String _deezerStatusText(BuildContext context, SourcesState state) {
    final error = state.deezerError;
    if (error != null && error.isNotEmpty) return context.tr(error);
    if (!state.deezerLoggedIn) {
      return context.tr('Не подключён — полные треки Deezer недоступны');
    }
    final parts = <String>[
      if ((state.deezerName ?? '').isNotEmpty) state.deezerName!,
      if ((state.deezerOffer ?? '').isNotEmpty) state.deezerOffer!,
      state.deezerPremium ? 'FLAC' : 'MP3 128',
    ];
    return context.trArgs('Вход выполнен: {0}', [parts.join(' · ')]);
  }

  static String _qobuzStatusText(BuildContext context, SourcesState state) {
    if (!state.qobuzConfigured) return context.tr('Не подключён');
    final email = state.qobuzEmail;
    if (email != null && email.isNotEmpty) {
      return context.trArgs('Подключён: {0}', [email]);
    }
    return context.tr('Подключён');
  }

  static String _monochromeStatusText(
    BuildContext context,
    SourcesState state,
  ) {
    final count = state.monochromeServers.length;
    final session = state.monochromeSessionConfigured;
    if (session && count > 0) {
      return context.trArgs('Сессия задана · {0} relay-серверов', [count]);
    }
    if (session) return context.tr('Сессия задана');
    if (count > 0) return context.trArgs('{0} relay-серверов', [count]);
    return context.tr('По умолчанию нужна сессия или свой relay');
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(sourcesControllerProvider);
    final controller = ref.read(sourcesControllerProvider.notifier);
    final scheme = Theme.of(context).colorScheme;
    final busy = state.busy;
    ref.listen<SourcesState>(sourcesControllerProvider, (previous, next) {
      _syncFromState(next);
    });

    final cascadeOrder = [
      ...state.cascadeOrder.where((id) => id != 'preview'),
      ...state.cascadeOrder.where((id) => id == 'preview'),
    ];

    return _SourcesCard(
      title: context.tr('Источники полных треков'),
      subtitle: context.tr(
        'Deezer (ARL), Qobuz, Monochrome и JioSaavn без ключа. Полные MP3/FLAC '
        'по подписке; секреты хранятся только в защищённом хранилище устройства.',
      ),
      icon: Icons.library_music_rounded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: _SubHeading(context.tr('Порядок каскада'))),
              if (busy) ...[
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: OmniSpace.sm),
              ],
              OutlinedButton.icon(
                key: const ValueKey('sources-refresh'),
                onPressed: busy ? null : controller.load,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: Text(context.tr('Обновить статус')),
              ),
            ],
          ),
          const SizedBox(height: OmniSpace.xs),
          Wrap(
            key: const ValueKey('sources-cascade'),
            spacing: OmniSpace.xs,
            runSpacing: OmniSpace.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final id in cascadeOrder)
                _CascadeChip(
                  key: ValueKey('sources-cascade-$id'),
                  label: context.tr(_cascadeLabels[id] ?? id),
                  isFallback: id == 'preview',
                ),
            ],
          ),
          const SizedBox(height: OmniSpace.xs),
          Text(
            context.tr(
              'Последний уровень — 30-сек превью; новые источники выше дают полные треки.',
            ),
            style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: OmniSpace.sm),
          Wrap(
            key: const ValueKey('sources-keyless-status'),
            spacing: OmniSpace.xs,
            runSpacing: OmniSpace.xs,
            children: [
              _StatusPill(
                label: state.jiosaavnEnabled
                    ? context.tr('JioSaavn: полные треки без ключа')
                    : context.tr('JioSaavn: выключен'),
                active: state.jiosaavnEnabled,
              ),
              _StatusPill(
                label: state.muzofondEnabled
                    ? context.tr('Muzofond: полные треки без ключа')
                    : context.tr('Muzofond: выключен'),
                active: state.muzofondEnabled,
              ),
              _StatusPill(
                label: state.audiusEnabled
                    ? context.tr('Audius: полные треки без ключа')
                    : context.tr('Audius: выключен'),
                active: state.audiusEnabled,
              ),
              _StatusPill(
                label: context.trArgs('Lossless-релеи: {0}', [
                  state.relaysCount,
                ]),
                active: state.relaysCount > 0,
              ),
              _StatusPill(
                label: state.soundcloudEnabled
                    ? context.tr('SoundCloud: включён')
                    : context.tr('SoundCloud: выключен'),
                active: state.soundcloudEnabled,
              ),
              _StatusPill(
                label: state.bandcampEnabled
                    ? context.tr('Bandcamp: включён')
                    : context.tr('Bandcamp: выключен'),
                active: state.bandcampEnabled,
              ),
              _StatusPill(
                label: state.previewEnabled
                    ? context.tr('Превью 30 с: включено')
                    : context.tr('Превью 30 с: выключено'),
                active: state.previewEnabled,
              ),
            ],
          ),
          if (state.error != null) ...[
            const SizedBox(height: OmniSpace.md),
            _SourcesBanner(
              key: const ValueKey('sources-error'),
              text: context.tr(state.error!),
              color: scheme.error,
              icon: Icons.error_outline_rounded,
            ),
          ],
          if (state.info != null) ...[
            const SizedBox(height: OmniSpace.md),
            _SourcesBanner(
              key: const ValueKey('sources-info'),
              text: context.tr(state.info!),
              color: scheme.primary,
              icon: Icons.check_circle_outline_rounded,
            ),
          ],
          const SizedBox(height: OmniSpace.md),
          const _SubHeading('Deezer'),
          TextField(
            key: const ValueKey('sources-deezer-arl'),
            controller: _deezerArl,
            obscureText: true,
            decoration: InputDecoration(
              isDense: true,
              labelText: 'ARL cookie Deezer',
              hintText: context.tr(
                'cookie arl с deezer.com; полные MP3/FLAC по подписке',
              ),
              prefixIcon: const Icon(Icons.cookie_outlined, size: 18),
            ),
          ),
          const SizedBox(height: OmniSpace.sm),
          Text(
            _deezerStatusText(context, state),
            key: const ValueKey('sources-deezer-status'),
            style: TextStyle(
              fontSize: 12,
              height: 1.35,
              color: state.deezerError != null
                  ? scheme.error
                  : scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: OmniSpace.sm),
          Wrap(
            spacing: OmniSpace.sm,
            runSpacing: OmniSpace.xs,
            children: [
              FilledButton.icon(
                key: const ValueKey('sources-deezer-login'),
                onPressed: busy ? null : _submitDeezer,
                icon: const Icon(Icons.login_rounded, size: 18),
                label: Text(context.tr('Войти в Deezer')),
              ),
              OutlinedButton.icon(
                key: const ValueKey('sources-deezer-web-login'),
                onPressed: busy ? null : _openDeezerWebLogin,
                icon: const Icon(Icons.public_rounded, size: 18),
                label: Text(context.tr('Войти через WebView')),
              ),
              OutlinedButton.icon(
                key: const ValueKey('sources-deezer-logout'),
                onPressed: busy || !state.deezerLoggedIn ? null : _logoutDeezer,
                icon: const Icon(Icons.logout_rounded, size: 18),
                label: Text(context.tr('Выйти')),
              ),
            ],
          ),
          const SizedBox(height: OmniSpace.lg),
          const _SubHeading('Qobuz'),
          TextField(
            key: const ValueKey('sources-qobuz-email'),
            controller: _qobuzEmail,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(
              isDense: true,
              labelText: 'Email Qobuz',
              prefixIcon: Icon(Icons.mail_outline_rounded, size: 18),
            ),
          ),
          const SizedBox(height: OmniSpace.xs),
          TextField(
            key: const ValueKey('sources-qobuz-password'),
            controller: _qobuzPassword,
            obscureText: true,
            decoration: InputDecoration(
              isDense: true,
              labelText: context.tr('Пароль Qobuz'),
              prefixIcon: const Icon(Icons.lock_outline_rounded, size: 18),
            ),
          ),
          const SizedBox(height: OmniSpace.xs),
          TextField(
            key: const ValueKey('sources-qobuz-token'),
            controller: _qobuzToken,
            obscureText: true,
            decoration: InputDecoration(
              isDense: true,
              labelText: context.tr('Токен Qobuz (user_auth_token)'),
              prefixIcon: const Icon(Icons.key_rounded, size: 18),
            ),
          ),
          const SizedBox(height: OmniSpace.sm),
          Text(
            _qobuzStatusText(context, state),
            key: const ValueKey('sources-qobuz-status'),
            style: TextStyle(
              fontSize: 12,
              height: 1.35,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: OmniSpace.sm),
          Wrap(
            spacing: OmniSpace.sm,
            runSpacing: OmniSpace.xs,
            children: [
              FilledButton.icon(
                key: const ValueKey('sources-qobuz-login'),
                onPressed: busy ? null : _submitQobuz,
                icon: const Icon(Icons.login_rounded, size: 18),
                label: Text(context.tr('Войти в Qobuz')),
              ),
              OutlinedButton.icon(
                key: const ValueKey('sources-qobuz-token-login'),
                onPressed: busy ? null : _submitQobuzToken,
                icon: const Icon(Icons.key_rounded, size: 18),
                label: Text(context.tr('Войти по токену')),
              ),
              OutlinedButton.icon(
                key: const ValueKey('sources-qobuz-web-login'),
                onPressed: busy ? null : _openQobuzWebLogin,
                icon: const Icon(Icons.public_rounded, size: 18),
                label: Text(context.tr('Войти через WebView')),
              ),
              OutlinedButton.icon(
                key: const ValueKey('sources-qobuz-logout'),
                onPressed: busy || !state.qobuzConfigured ? null : _logoutQobuz,
                icon: const Icon(Icons.logout_rounded, size: 18),
                label: Text(context.tr('Выйти')),
              ),
            ],
          ),
          const SizedBox(height: OmniSpace.lg),
          const _SubHeading('Monochrome'),
          TextField(
            key: const ValueKey('sources-monochrome-session'),
            controller: _monoSession,
            obscureText: true,
            decoration: InputDecoration(
              isDense: true,
              labelText: context.tr('Сессия Monochrome'),
              hintText: context.tr(
                'токен сессии из браузера (формат 10цифр.xxx.yyy)',
              ),
              prefixIcon: const Icon(Icons.vpn_key_outlined, size: 18),
            ),
          ),
          const SizedBox(height: OmniSpace.xs),
          TextField(
            key: const ValueKey('sources-monochrome-servers'),
            controller: _monoServers,
            minLines: 2,
            maxLines: 4,
            decoration: InputDecoration(
              isDense: true,
              labelText: context.tr(
                'Relay-серверы Monochrome (по одному URL в строке)',
              ),
              prefixIcon: const Icon(Icons.dns_outlined, size: 18),
            ),
          ),
          const SizedBox(height: OmniSpace.sm),
          Text(
            _monochromeStatusText(context, state),
            key: const ValueKey('sources-monochrome-status'),
            style: TextStyle(
              fontSize: 12,
              height: 1.35,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: OmniSpace.sm),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              key: const ValueKey('sources-monochrome-save'),
              onPressed: busy ? null : _saveMonochrome,
              icon: const Icon(Icons.save_rounded, size: 18),
              label: Text(context.tr('Сохранить Monochrome')),
            ),
          ),
        ],
      ),
    );
  }
}

bool _isDark(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark;

class _SourcesCard extends StatelessWidget {
  const _SourcesCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.child,
  });

  final String title;
  final String subtitle;
  final IconData icon;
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
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.08)
              : Colors.black.withValues(alpha: 0.08),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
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
                child: Icon(icon, size: 22, color: scheme.primary),
              ),
              const SizedBox(width: OmniSpace.md),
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
                    const SizedBox(height: OmniSpace.xs),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.4,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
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

class _SubHeading extends StatelessWidget {
  const _SubHeading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: OmniSpace.xs),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
          color: scheme.onSurface,
        ),
      ),
    );
  }
}

class _CascadeChip extends StatelessWidget {
  const _CascadeChip({
    super.key,
    required this.label,
    required this.isFallback,
  });

  final String label;
  final bool isFallback;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final foreground = isFallback ? scheme.onSurfaceVariant : scheme.primary;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: OmniSpace.sm + 2,
        vertical: OmniSpace.xs,
      ),
      decoration: BoxDecoration(
        color: foreground.withValues(alpha: isFallback ? 0.08 : 0.14),
        borderRadius: BorderRadius.circular(OmniRadii.pill),
        border: Border.all(
          color: foreground.withValues(alpha: isFallback ? 0.24 : 0.34),
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          color: isFallback ? scheme.onSurfaceVariant : scheme.onSurface,
        ),
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.label, required this.active});

  final String label;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          active ? Icons.check_circle_rounded : Icons.radio_button_unchecked,
          size: 14,
          color: active ? scheme.primary : scheme.onSurfaceVariant,
        ),
        const SizedBox(width: OmniSpace.xxs),
        Text(
          label,
          style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }
}

class _SourcesBanner extends StatelessWidget {
  const _SourcesBanner({
    super.key,
    required this.text,
    required this.color,
    required this.icon,
  });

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
