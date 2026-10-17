/// Guards against out-of-order responses.
///
/// Call [begin] before starting a request and [isLatest] when it finishes: only the most recently
/// started request may update the screen, so a slow answer for an old filter (say October) can
/// never overwrite the newer one (September).
class LatestGate {
  int _latest = 0;

  int begin() => ++_latest;

  bool isLatest(int id) => id == _latest;
}
