import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/l10n.dart';
import '../../core/omni_tokens.dart';
import 'update_controller.dart';

/// Checks for a newer release (non-blocking) and, when available, shows a modern bottom sheet
/// with release notes and a one-tap «Установить» action (download → SHA-256 → installer).
Future<void> maybePromptForUpdate(BuildContext context, WidgetRef ref) async {
  final controller = ref.read(updateControllerProvider.notifier);
  final check = await controller.check(silent: true);
  if (check == null || !check.updateAvailable) return;
  final version = check.latest?.version ?? '';
  if (version.isEmpty) return;
  if (ref.read(updateControllerProvider).dismissedVersion == version) return;
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => const UpdateSheet(),
  );
}

class UpdateSheet extends ConsumerWidget {
  const UpdateSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(updateControllerProvider);
    final check = state.check;
    final latest = check?.latest;
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final busy = state.busy || state.checking;
    final seed = OmniPalette.brandViolet;
    return SafeArea(
      top: false,
      child: Container(
        key: const ValueKey('update-sheet'),
        margin: const EdgeInsets.all(OmniSpace.sm),
        padding: const EdgeInsets.fromLTRB(
          OmniSpace.xl,
          OmniSpace.md,
          OmniSpace.xl,
          OmniSpace.xl,
        ),
        decoration: BoxDecoration(
          color: dark ? const Color(0xFF0D1019) : scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(OmniRadii.hero),
          border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: OmniSpace.md),
                decoration: BoxDecoration(
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(OmniRadii.pill),
                ),
              ),
            ),
            Row(
              children: [
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: OmniPalette.heroGradient(seed),
                  ),
                  child: const Icon(
                    Icons.system_update_rounded,
                    color: Colors.white,
                    size: 24,
                  ),
                ),
                const SizedBox(width: OmniSpace.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        context.trArgs('Доступно обновление {0}', [
                          latest?.version ?? '',
                        ]),
                        style: const TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.3,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        context.trArgs('Установлено {0} · OmniMusic', [
                          check?.currentVersion ?? '',
                        ]),
                        style: TextStyle(
                          fontSize: 12.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (latest != null && latest.changelog.trim().isNotEmpty) ...[
              const SizedBox(height: OmniSpace.md),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 180),
                child: SingleChildScrollView(
                  child: Text(
                    latest.changelog.trim(),
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.4,
                      color: scheme.onSurface.withValues(alpha: 0.82),
                    ),
                  ),
                ),
              ),
            ],
            if (state.message != null) ...[
              const SizedBox(height: OmniSpace.md),
              Container(
                key: const ValueKey('update-status'),
                width: double.infinity,
                padding: const EdgeInsets.all(OmniSpace.md),
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(OmniRadii.lg),
                  border: Border.all(
                    color: scheme.primary.withValues(alpha: 0.25),
                  ),
                ),
                child: Text(
                  context.tr(state.message!),
                  style: const TextStyle(fontSize: 12.5, height: 1.35),
                ),
              ),
            ],
            if (state.error != null) ...[
              const SizedBox(height: OmniSpace.sm),
              Text(
                context.tr(state.error!),
                style: TextStyle(color: scheme.error, fontSize: 12.5),
              ),
            ],
            if (busy) ...[
              const SizedBox(height: OmniSpace.md),
              const LinearProgressIndicator(key: ValueKey('update-progress')),
            ],
            const SizedBox(height: OmniSpace.lg),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    key: const ValueKey('update-later'),
                    onPressed: busy
                        ? null
                        : () {
                            final version = latest?.version;
                            if (version != null) {
                              ref
                                  .read(updateControllerProvider.notifier)
                                  .dismiss(version);
                            }
                            Navigator.of(context).maybePop();
                          },
                    child: Text(context.tr('Позже')),
                  ),
                ),
                const SizedBox(width: OmniSpace.sm),
                Expanded(
                  flex: 2,
                  child: FilledButton.icon(
                    key: const ValueKey('update-install'),
                    onPressed: busy || latest == null
                        ? null
                        : () async {
                            final result = await ref
                                .read(updateControllerProvider.notifier)
                                .downloadAndInstall();
                            if (result == 'permission_required' &&
                                context.mounted) {
                              // The sheet stays open with instructions; returning to the app
                              // automatically retries the installer after the user grants access.
                            }
                          },
                    icon: const Icon(Icons.download_for_offline_rounded),
                    label: Text(
                      state.download == null
                          ? context.tr('Установить')
                          : context.tr('Установить ещё раз'),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
