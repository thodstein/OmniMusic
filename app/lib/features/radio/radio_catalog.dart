import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Curated offline fallback station (assets/radio_stations_fallback.json).
class RadioStationEntry {
  const RadioStationEntry({
    required this.id,
    required this.name,
    required this.streamUrl,
    required this.countryCode,
    required this.tags,
    required this.codec,
    required this.bitrateKbps,
    required this.regionRoute,
    this.homepage,
    this.faviconUrl,
  });

  final String id;
  final String name;
  final String streamUrl;
  final String countryCode;
  final List<String> tags;
  final String codec;
  final int bitrateKbps;
  final String regionRoute;
  final String? homepage;
  final String? faviconUrl;

  bool get isRussian => countryCode == 'RU';
  bool get isLossless => codec.toUpperCase() == 'FLAC';
}

/// Parses the curated fallback catalog JSON. Throws [FormatException] on malformed data.
List<RadioStationEntry> parseRadioCatalog(String rawJson) {
  final decoded = jsonDecode(rawJson);
  if (decoded is! Map<String, dynamic>) {
    throw const FormatException('radio catalog root must be an object');
  }
  final stations = decoded['stations'];
  if (stations is! List) {
    throw const FormatException('radio catalog is missing stations[]');
  }
  final result = <RadioStationEntry>[];
  for (final item in stations) {
    if (item is! Map) continue;
    final id = item['id']?.toString() ?? '';
    final name = item['name']?.toString() ?? '';
    final url = item['stream_url']?.toString() ?? '';
    if (id.isEmpty ||
        name.isEmpty ||
        !(url.startsWith('https://') || url.startsWith('http://'))) {
      throw FormatException('invalid station entry: $id');
    }
    result.add(
      RadioStationEntry(
        id: id,
        name: name,
        streamUrl: url,
        countryCode: item['country_code']?.toString() ?? '',
        tags: (item['tags'] as List? ?? const [])
            .map((e) => e.toString())
            .toList(),
        codec: item['codec']?.toString() ?? '',
        bitrateKbps: (item['bitrate_kbps'] as num?)?.toInt() ?? 0,
        regionRoute: item['region_route']?.toString() ?? 'Auto',
        homepage: item['homepage']?.toString(),
        faviconUrl: item['favicon_url']?.toString(),
      ),
    );
  }
  return result;
}

enum RadioFilter { all, russia, world, lossless }

List<RadioStationEntry> filterRadioStations(
  List<RadioStationEntry> stations,
  RadioFilter filter,
) {
  switch (filter) {
    case RadioFilter.all:
      return stations;
    case RadioFilter.russia:
      return stations.where((s) => s.isRussian).toList();
    case RadioFilter.world:
      return stations.where((s) => !s.isRussian).toList();
    case RadioFilter.lossless:
      return stations.where((s) => s.isLossless).toList();
  }
}

final radioCatalogProvider = FutureProvider<List<RadioStationEntry>>((
  ref,
) async {
  final raw = await rootBundle.loadString(
    'assets/radio_stations_fallback.json',
  );
  return parseRadioCatalog(raw);
});
