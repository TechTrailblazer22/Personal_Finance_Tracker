/**
 * Guards against out-of-order responses.
 *
 * Call `begin()` before starting a request and `isLatest(id)` when it finishes: only the most
 * recently started request may update the screen. Without this, a slow response for an old
 * filter (say October) can arrive after the response for the new one (September) and overwrite it.
 */
export function createLatestGate() {
  let latest = 0;
  return {
    begin() {
      latest += 1;
      return latest;
    },
    isLatest(id) {
      return id === latest;
    },
  };
}
