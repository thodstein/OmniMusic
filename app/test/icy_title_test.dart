import 'package:flutter_test/flutter_test.dart';
import 'package:omnimusic/audio/audio_engine.dart';

void main() {
  test('extractIcyTitle parses mpv metadata formats', () {
    expect(extractIcyTitle(''), isNull);
    expect(extractIcyTitle('   '), isNull);
    expect(
      extractIcyTitle('icy-title: Daft Punk - Around The World'),
      'Daft Punk - Around The World',
    );
    expect(extractIcyTitle('StreamTitle=Artist - Song'), 'Artist - Song');
    expect(
      extractIcyTitle('{"icy-title":"JSON Artist - JSON Song","bitrate":128}'),
      'JSON Artist - JSON Song',
    );
    expect(
      extractIcyTitle('title: Plain Title\nartist: Someone'),
      'Plain Title',
    );
    expect(
      extractIcyTitle('media-title=Radio Station - Live'),
      'Radio Station - Live',
    );
    expect(extractIcyTitle('Artist - Bare Title'), 'Artist - Bare Title');
    expect(extractIcyTitle('unknown: value'), isNull);
  });

  test('AudioSnapshot copyWith tracks and clears icyTitle', () {
    const base = AudioSnapshot(playing: true);
    final withTitle = base.copyWith(icyTitle: 'Artist - Song');
    expect(withTitle.icyTitle, 'Artist - Song');
    final replaced = withTitle.copyWith(icyTitle: 'Next - Track');
    expect(replaced.icyTitle, 'Next - Track');
    final cleared = replaced.copyWith(clearIcyTitle: true);
    expect(cleared.icyTitle, isNull);
    expect(cleared.playing, isTrue);
  });
}
