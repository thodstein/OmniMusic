import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('media_kit forwards custom HTTP headers to the server', (
    tester,
  ) async {
    await tester.runAsync(() async {
      MediaKit.ensureInitialized();
      final received = Completer<Map<String, String>>();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        if (!received.isCompleted) {
          final map = <String, String>{};
          request.headers.forEach((name, values) {
            map[name] = values.join(',');
          });
          received.complete(map);
        }
        request.response.statusCode = 200;
        request.response.headers.contentType = ContentType('audio', 'mpeg');
        // 1 KB of invalid audio is enough: we only assert that the request headers arrived.
        request.response.add(List<int>.filled(1024, 0));
        await request.response.close();
      });
      final player = Player();
      await player.open(
        Media(
          'http://127.0.0.1:${server.port}/probe.mp3',
          httpHeaders: const {
            'X-Omni-Test': '1',
            'User-Agent': 'OmniMusic/probe',
          },
        ),
        play: true,
      );
      final headers = await received.future.timeout(const Duration(seconds: 8));
      // ignore: avoid_print
      print('HEADER PROBE: $headers');
      expect(headers['x-omni-test'], '1');
      expect(headers['user-agent'], contains('OmniMusic/probe'));
      await player.dispose();
      await server.close(force: true);
    });
  }, timeout: const Timeout(Duration(minutes: 2)));
}
