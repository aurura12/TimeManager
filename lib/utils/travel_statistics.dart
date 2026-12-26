import 'package:intl/intl.dart';

import '../models/travel_record.dart';

/// 一条出行记录可以包含多个地点。月份按出行计数，扇区按地点到访计数。
class TravelStatistics {
  TravelStatistics(List<TravelRecord> records) : trips = records.length {
    final monthFormat = DateFormat('yyyy-MM');
    final separator = RegExp(r'\s+');
    final months = <String, int>{};
    final locations = <String, int>{};
    var visits = 0;
    for (final record in records) {
      final month = monthFormat.format(record.date);
      months[month] = (months[month] ?? 0) + 1;
      for (final location in record.location.split(separator)) {
        if (location.isEmpty) continue;
        visits++;
        locations[location] = (locations[location] ?? 0) + 1;
        locationsByMonth.putIfAbsent(month, () => {}).add(location);
      }
    }
    monthCounts = months.entries.toList()
      ..sort((a, b) => b.key.compareTo(a.key));
    locationCount = locations.length;
    final sorted = locations.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final top = sorted.take(7).toList();
    final other = sorted.skip(7).fold<int>(0, (sum, e) => sum + e.value);
    if (other > 0) top.add(MapEntry('其他', other));
    distribution = [
      for (final entry in top)
        (
          name: entry.key,
          count: entry.value,
          percent: entry.value / visits * 100
        ),
    ];
  }

  final int trips;
  late final int locationCount;
  late final List<({String name, int count, double percent})> distribution;
  late final List<MapEntry<String, int>> monthCounts;
  final locationsByMonth = <String, Set<String>>{};
}
