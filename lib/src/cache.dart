import 'dart:async';
import 'dart:collection';

import 'metrics.dart';

class _Entry<V> {
  final V value;
  final DateTime expires;
  _Entry(this.value, this.expires);
}

/// Bounded, in-memory TTL cache with least-recently-used eviction.
/// Keys must include every input that changes the result, including the user
/// or account scope where applicable. Values should be immutable.
class TtlCache<K, V extends Object> {
  final int maxEntries;
  final Duration ttl;
  final DateTime Function() _now;
  final EfficiencyMetrics metrics;
  final _entries = LinkedHashMap<K, _Entry<V>>();
  final _pending = <K, Future<V>>{};

  TtlCache({
    this.maxEntries = 128,
    this.ttl = const Duration(minutes: 5),
    DateTime Function()? now,
    EfficiencyMetrics? metrics,
  })  : _now = now ?? DateTime.now,
        metrics = metrics ?? EfficiencyMetrics() {
    if (maxEntries < 1 || ttl <= Duration.zero) {
      throw ArgumentError('maxEntries and ttl must be positive');
    }
  }

  V? get(K key) {
    final entry = _entries.remove(key);
    if (entry == null || !_now().isBefore(entry.expires)) {
      metrics.cacheMisses++;
      return null;
    }
    _entries[key] = entry;
    metrics.cacheHits++;
    return entry.value;
  }

  void put(K key, V value) {
    final now = _now();
    _entries.removeWhere((_, entry) => !now.isBefore(entry.expires));
    _entries.remove(key);
    _entries[key] = _Entry(value, now.add(ttl));
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }

  /// Concurrent calls for the same key share one loader invocation.
  Future<V> getOrLoad(K key, Future<V> Function() load) {
    final value = get(key);
    if (value != null) return Future.value(value);
    final pending = _pending[key];
    if (pending != null) {
      metrics.coalescedRequests++;
      return pending;
    }
    final completer = Completer<V>();
    _pending[key] = completer.future;
    Future.sync(load).then((result) {
      // An invalidation while loading prevents a stale result being cached.
      if (identical(_pending[key], completer.future)) put(key, result);
      completer.complete(result);
    }, onError: (Object error, StackTrace stack) {
      completer.completeError(error, stack);
    }).whenComplete(() {
      if (identical(_pending[key], completer.future)) _pending.remove(key);
    });
    return completer.future;
  }

  void invalidate(K key) {
    _entries.remove(key);
    _pending.remove(key);
  }

  void clear() {
    _entries.clear();
    _pending.clear();
  }
}
