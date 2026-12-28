// ignore_for_file: deprecated_member_use
import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../audio/audio_engine.dart';
import 'database/app_database.dart';

/// Initialized in `main()` (and overridden in tests).
final appDatabaseProvider = Provider<AppDatabase>((ref) {
  throw UnimplementedError(
    'appDatabaseProvider must be overridden in main() or tests',
  );
});

/// Initialized in `main()` (and overridden with a fake in widget tests).
final audioEngineProvider = Provider<AudioEngine>((ref) {
  throw UnimplementedError(
    'audioEngineProvider must be overridden in main() or tests',
  );
});

/// Directory for Flutter and Rust crash logs.
final crashLogDirProvider = Provider<String>((ref) {
  throw UnimplementedError(
    'crashLogDirProvider must be overridden in main() or tests',
  );
});

/// Application support directory used for downloads, recordings and storage scans.
final storageRootProvider = Provider<String>((ref) {
  throw UnimplementedError(
    'storageRootProvider must be overridden in main() or tests',
  );
});

/// Bottom navigation / navigation rail selection.
class TabIndexController extends Notifier<int> {
  @override
  int build() => 0;

  void select(int index) => state = index;
}

final tabIndexProvider = NotifierProvider<TabIndexController, int>(
  TabIndexController.new,
);

typedef DirectoryPicker = Future<String?> Function();

final directoryPickerProvider = Provider<DirectoryPicker>((ref) {
  return () =>
      FilePicker.getDirectoryPath(dialogTitle: 'Выберите папку с музыкой');
});
