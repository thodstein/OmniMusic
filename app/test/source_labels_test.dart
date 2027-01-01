import 'package:flutter_test/flutter_test.dart';
import 'package:omnimusic/core/source_labels.dart';
import 'package:omnimusic/features/player/player_controller.dart';
import 'package:omnimusic/src/rust/api.dart' as rust;

rust.CanonicalTrack _track(Map<String, String> hints) {
  return rust.CanonicalTrack(
    id: 't1',
    title: 'Track',
    artists: const ['Artist'],
    durationMs: BigInt.from(1000),
    isExplicit: false,
    hasCleanVersion: false,
    cacheStatus: rust.CacheStatus.metadata,
    addedAtMs: 1,
    sourceHints: hints,
  );
}

void main() {
  test('source labels prefer documented priority regardless of hint order', () {
    expect(sourceLabelForHints(const {'itunes': '1', 'deezer': '2'}), 'Deezer');
    expect(sourceLabelForHints(const {'deezer': '2', 'itunes': '1'}), 'Deezer');
    expect(
      sourceLabelForHints(const {'deezer': '2', 'jiosaavn': '1'}),
      'JioSaavn',
    );
    expect(
      sourceLabelForHints(const {'monochrome': '1', 'qobuz': '2'}),
      'Qobuz',
    );
    expect(
      sourceLabelForHints(const {'bandcamp': '1', 'soundcloud': '2'}),
      'SoundCloud',
    );
    expect(
      sourceLabelForHints(const {'musicbrainz': '1', 'itunes': '2'}),
      'iTunes',
    );
    expect(
      sourceLabelForHints(const {'deezer': '1', 'youtube': 'abc'}),
      'YouTube Music',
    );
    expect(
      sourceLabelForHints(const {'deezer': '1', 'ytm': 'abc'}),
      'YouTube Music',
    );
    expect(sourceLabelForHints(const {'zeta': '1', 'alpha': '2'}), 'alpha');
    expect(
      sourceLabelForHints(const {'zeta': '1'}, localPath: r'C:\a.flac'),
      'Локально',
    );
    expect(sourceLabelForHints(const {}), 'Каталог');
  });

  test('PlayerQueueItem catalog badge is deterministic and human readable', () {
    final known = PlayerQueueItem.fromCatalogTrack(
      _track(const {'itunes': '1', 'deezer': '2'}),
    );
    expect(known.sourceBadge, 'Deezer');
    expect(known.context, 'search');
    expect(known.kind, PlaybackKind.catalog);

    final jiosaavn = PlayerQueueItem.fromCatalogTrack(
      _track(const {'qobuz': '1', 'jiosaavn': '2'}),
    );
    expect(jiosaavn.sourceBadge, 'JioSaavn');

    final unknown = PlayerQueueItem.fromCatalogTrack(
      _track(const {'zeta': '1', 'alpha': '2'}),
    );
    expect(unknown.sourceBadge, 'alpha');

    final empty = PlayerQueueItem.fromCatalogTrack(_track(const {}));
    expect(empty.sourceBadge, 'Каталог');
  });
}
