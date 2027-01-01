import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_settings.dart';
import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';

/// Controls visibility of the first-launch coach overlay.
///
/// `AppShell` shows it automatically once on first launch (except under
/// `FLUTTER_TEST`, so widget tests stay deterministic) and Settings reopens it
/// through [restartOnboardingTour].
class OnboardingVisibleController extends Notifier<bool> {
  @override
  bool build() => false;

  void show() => state = true;

  void hide() => state = false;
}

final onboardingVisibleProvider =
    NotifierProvider<OnboardingVisibleController, bool>(
      OnboardingVisibleController.new,
    );

class OnboardingStepSpec {
  const OnboardingStepSpec({
    required this.title,
    required this.description,
    required this.icon,
  });

  final String title;
  final String description;
  final IconData icon;
}

/// The three tour steps: wave, search/library, player/queue/lyrics.
const List<OnboardingStepSpec> onboardingSteps = [
  OnboardingStepSpec(
    title: 'Моя волна',
    description: 'Персональная волна собирает треки под настроение, темп и вокал. Настройте вкус один раз — и она подберёт музыку под любое утро.',
    icon: Icons.waves_rounded,
  ),
  OnboardingStepSpec(
    title: 'Поиск и медиатека',
    description: 'Объедините локальные папки с онлайн-каталогом: единый поиск, плейлисты, подкасты и загрузки в одном месте.',
    icon: Icons.search_rounded,
  ),
  OnboardingStepSpec(
    title: 'Плеер и очередь/текст',
    description: 'Плеер с синхронным текстом, очередью, эквалайзером и Mini-HUD. В меню «Ещё» можно поделиться карточкой трека.',
    icon: Icons.lyrics_rounded,
  ),
];

/// Restarts the tour from Settings: shows the overlay immediately and clears the
/// persisted flag so it stays active even if the app restarts mid-tour.
Future<void> restartOnboardingTour(WidgetRef ref) async {
  ref.read(onboardingVisibleProvider.notifier).show();
  await ref.read(appSettingsProvider.notifier).setOnboardingDone(false);
}

/// Modal 3-step coach overlay rendered above the shell.
class OnboardingOverlay extends ConsumerStatefulWidget {
  const OnboardingOverlay({super.key});

  @override
  ConsumerState<OnboardingOverlay> createState() => _OnboardingOverlayState();
}

class _OnboardingOverlayState extends ConsumerState<OnboardingOverlay> {
  int _step = 0;

  Future<void> _finish() async {
    ref.read(onboardingVisibleProvider.notifier).hide();
    await ref.read(appSettingsProvider.notifier).setOnboardingDone(true);
  }

  void _next() {
    if (_step >= onboardingSteps.length - 1) {
      unawaited(_finish());
      return;
    }
    setState(() => _step += 1);
  }

  void _back() {
    if (_step <= 0) return;
    setState(() => _step -= 1);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final step = onboardingSteps[_step];
    final isLast = _step == onboardingSteps.length - 1;
    return Material(
      key: const ValueKey('onboarding-overlay'),
      type: MaterialType.transparency,
      child: Stack(
        fit: StackFit.expand,
        children: [
          const ModalBarrier(color: Color(0xD90A0C12), dismissible: false),
          Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(OmniSpace.xl),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: OmniGlass(
                  borderRadius: BorderRadius.circular(OmniRadii.xxl),
                  blurSigma: 28,
                  color: const Color(0xF2101420),
                  borderColor: Colors.white.withValues(alpha: 0.12),
                  shadows: OmniShadows.floating(scheme.primary, dark: true),
                  padding: const EdgeInsets.all(OmniSpace.xxl),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(
                                OmniRadii.pill,
                              ),
                            ),
                            child: Text(
                              context.trArgs('Шаг {0} из {1}', [
                                _step + 1,
                                onboardingSteps.length,
                              ]),
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.2,
                                color: Colors.white.withValues(alpha: 0.72),
                              ),
                            ),
                          ),
                          const Spacer(),
                          TextButton(
                            key: const ValueKey('onboarding-skip'),
                            onPressed: () => unawaited(_finish()),
                            style: TextButton.styleFrom(
                              foregroundColor: Colors.white.withValues(
                                alpha: 0.72,
                              ),
                            ),
                            child: Text(context.tr('Пропустить')),
                          ),
                        ],
                      ),
                      const SizedBox(height: OmniSpace.lg),
                      Container(
                        width: 64,
                        height: 64,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(OmniRadii.xl),
                          gradient: OmniGradients.brand(
                            scheme.primary,
                            scheme.secondary,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: scheme.primary.withValues(alpha: 0.34),
                              blurRadius: 22,
                              spreadRadius: -6,
                              offset: const Offset(0, 8),
                            ),
                          ],
                        ),
                        alignment: Alignment.center,
                        child: Icon(step.icon, size: 32, color: Colors.white),
                      ),
                      const SizedBox(height: OmniSpace.lg),
                      AnimatedSwitcher(
                        duration: OmniMotion.fast,
                        switchInCurve: OmniMotion.emphasized,
                        switchOutCurve: OmniMotion.standard,
                        layoutBuilder: (current, previous) => Stack(
                          alignment: Alignment.topLeft,
                          children: [...previous, ?current],
                        ),
                        child: Column(
                          key: ValueKey<int>(_step),
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              context.tr(step.title),
                              key: const ValueKey('onboarding-title'),
                              style: const TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.3,
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(height: OmniSpace.sm),
                            Text(
                              context.tr(step.description),
                              key: const ValueKey('onboarding-description'),
                              style: TextStyle(
                                fontSize: 13.5,
                                height: 1.45,
                                color: Colors.white.withValues(alpha: 0.74),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: OmniSpace.xl),
                      Row(
                        children: [
                          for (var i = 0; i < onboardingSteps.length; i++)
                            AnimatedContainer(
                              key: ValueKey('onboarding-dot-$i'),
                              duration: OmniMotion.fast,
                              curve: OmniMotion.emphasized,
                              width: i == _step ? 22 : 8,
                              height: 8,
                              margin: const EdgeInsets.only(
                                right: OmniSpace.xs,
                              ),
                              decoration: BoxDecoration(
                                color: i == _step
                                    ? scheme.primary
                                    : Colors.white.withValues(alpha: 0.22),
                                borderRadius: BorderRadius.circular(
                                  OmniRadii.pill,
                                ),
                              ),
                            ),
                          const Spacer(),
                          if (_step > 0) ...[
                            OutlinedButton(
                              key: const ValueKey('onboarding-back'),
                              onPressed: _back,
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.white,
                                side: BorderSide(
                                  color: Colors.white.withValues(alpha: 0.18),
                                ),
                                backgroundColor: Colors.transparent,
                              ),
                              child: Text(context.tr('Назад')),
                            ),
                            const SizedBox(width: OmniSpace.sm),
                          ],
                          FilledButton(
                            key: const ValueKey('onboarding-next'),
                            onPressed: _next,
                            child: Text(
                              isLast
                                  ? context.tr('Готово')
                                  : context.tr('Далее'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
