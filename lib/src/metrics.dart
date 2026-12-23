/// In-process counters. Callers decide which measurements to collect or share.
class EfficiencyMetrics {
  int cacheHits = 0;
  int cacheMisses = 0;
  int coalescedRequests = 0;
  int originalMediaBytes = 0;
  int optimizedMediaBytes = 0;

  double get mediaSavingsPercent => originalMediaBytes == 0
      ? 0
      : (1 - optimizedMediaBytes / originalMediaBytes) * 100;

  Map<String, num> snapshot() => {
        'cacheHits': cacheHits,
        'cacheMisses': cacheMisses,
        'coalescedRequests': coalescedRequests,
        'originalMediaBytes': originalMediaBytes,
        'optimizedMediaBytes': optimizedMediaBytes,
        'mediaSavingsPercent': mediaSavingsPercent,
      };
}
