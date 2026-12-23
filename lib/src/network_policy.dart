import 'media.dart';
import 'metrics.dart';

/// The host application supplies its observed connection condition.
enum ConnectionMode { normal, constrained, offline }

/// Suggested media settings. The host decides whether to load or defer data.
class NetworkPolicy {
  const NetworkPolicy();

  ImageOptimizer imageOptimizer(ConnectionMode mode,
      {EfficiencyMetrics? metrics}) {
    return switch (mode) {
      ConnectionMode.normal => ImageOptimizer(
          maxWidth: 1600, maxHeight: 1600, jpegQuality: 82, metrics: metrics),
      ConnectionMode.constrained || ConnectionMode.offline => ImageOptimizer(
          maxWidth: 800, maxHeight: 800, jpegQuality: 65, metrics: metrics),
    };
  }

  bool shouldFetch(ConnectionMode mode) => mode != ConnectionMode.offline;
}
