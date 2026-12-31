import 'package:flutter_test/flutter_test.dart';
import 'package:omnimusic/audio/audio_engine.dart';

void main() {
  test('playback errors redact signed stream URLs and query secrets', () {
    const raw =
        'Failed to open https://rr3---sn-oj5hn5.googlevideo.com/videoplayback'
        '?expire=1798712977&sig=SECRET: HTTP 403';
    final sanitized = sanitizePlaybackError(raw);
    expect(sanitized, contains('https://rr3---sn-oj5hn5.googlevideo.com/…'));
    expect(sanitized, isNot(contains('sig=')));
    expect(sanitized, isNot(contains('expire=')));
    expect(sanitized, contains('HTTP 403'));
    expect(sanitizePlaybackError('plain error'), 'plain error');
    expect(sanitizePlaybackError(''), '');
  });
}
