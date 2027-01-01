import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_settings.dart';
import '../../core/core_bridge.dart';
import '../../src/rust/api.dart' as rust;
import '../vpn/vpn_controller.dart';

/// Snapshot of the home «Чарты» shelf for the selected provider/country.
class HomeChartsState {
  const HomeChartsState({
    this.tracks = const [],
    this.loading = true,
    this.provider = 'deezer',
    this.country = '',
    this.error,
  });

  final List<rust.CanonicalTrack> tracks;
  final bool loading;

  /// Charts provider the snapshot belongs to (`deezer` or `apple`).
  final String provider;

  /// ISO-3166 country code (`''` = provider default storefront).
  final String country;

  /// Russian error message when the charts request failed.
  final String? error;

  HomeChartsState copyWith({
    List<rust.CanonicalTrack>? tracks,
    bool? loading,
    String? provider,
    String? country,
    String? error,
    bool clearError = false,
  }) => HomeChartsState(
    tracks: tracks ?? this.tracks,
    loading: loading ?? this.loading,
    provider: provider ?? this.provider,
    country: country ?? this.country,
    error: clearError ? null : (error ?? this.error),
  );
}

/// Loads the charts shelf via `catalogChartsProvider` using the provider and country
/// persisted in `appSettingsProvider`. Failures are reported through
/// [HomeChartsState.error] instead of throwing, so the home screen stays usable.
class HomeChartsController extends Notifier<HomeChartsState> {
  late CoreBridge _bridge;
  int _requestId = 0;

  @override
  HomeChartsState build() {
    _bridge = ref.watch(coreBridgeProvider);
    return const HomeChartsState();
  }

  (rust.VpnMode, int?) _route() {
    final vpn = ref.read(vpnControllerProvider);
    final proxy = vpn.isRunning ? vpn.status.proxyPort : null;
    return (proxy == null ? rust.VpnMode.directOnly : rust.VpnMode.auto, proxy);
  }

  /// Strips Rust/FRB exception wrappers so the UI shows the human-readable message.
  static String _decodeError(Object error) {
    var message = error.toString().trim();
    var changed = true;
    while (changed) {
      changed = false;
      for (final prefix in const [
        'AnyhowException:',
        'Exception:',
        'StateError:',
        'Bad state:',
        'FormatException:',
      ]) {
        if (message.startsWith(prefix)) {
          message = message.substring(prefix.length).trim();
          changed = true;
        }
      }
      if (message.startsWith('AnyhowException(') && message.endsWith(')')) {
        message = message
            .substring('AnyhowException('.length, message.length - 1)
            .trim();
        changed = true;
      }
    }
    return message.isEmpty ? 'неизвестная ошибка' : message;
  }

  /// Loads charts for the provider/country currently stored in app settings.
  /// Only the latest request wins; stale responses are dropped.
  Future<void> load() async {
    final settings = ref.read(appSettingsProvider);
    final provider = settings.chartProvider;
    final country = settings.chartCountry.trim().toUpperCase();
    final request = ++_requestId;
    state = HomeChartsState(
      loading: true,
      provider: provider,
      country: country,
    );
    final (mode, socksPort) = _route();
    try {
      final tracks = await _bridge.catalogChartsProvider(
        provider: provider,
        country: country.isEmpty ? null : country,
        mode: mode,
        socksPort: socksPort,
      );
      if (request != _requestId) return;
      state = HomeChartsState(
        tracks: tracks,
        loading: false,
        provider: provider,
        country: country,
      );
    } catch (error) {
      if (request != _requestId) return;
      final message = _decodeError(error);
      state = HomeChartsState(
        loading: false,
        provider: provider,
        country: country,
        // Rust messages from `catalog_charts_provider` already start with «Чарты:».
        error: message.toLowerCase().startsWith('чарты')
            ? message
            : 'Чарты: $message',
      );
    }
  }
}

final homeChartsControllerProvider =
    NotifierProvider<HomeChartsController, HomeChartsState>(
      HomeChartsController.new,
    );
