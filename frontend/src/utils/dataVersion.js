/**
 * Decide from two health reports whether the open page is out of date.
 *
 * The server sends `data_version`, a fingerprint of everything the website lists (transactions, bills,
 * investments, subscriptions), so a bill reminder the phone brought in is noticed even though the transaction
 * count did not change. An older server sends only the transaction count, which is used instead.
 */

export function snapshotOf(health) {
  return {
    version: health?.data_version ?? null,
    transactions: health?.stats?.transactions ?? null,
  };
}

/**
 * @returns {{changed: boolean, added: number}} `added` is how many new transactions arrived (never negative)
 */
export function compareSnapshots(previous, next) {
  if (!previous || !next) return { changed: false, added: 0 };
  const bothVersioned = previous.version !== null && next.version !== null;
  const changed = bothVersioned ? previous.version !== next.version : previous.transactions !== next.transactions;
  const added =
    previous.transactions !== null && next.transactions !== null ? Math.max(0, next.transactions - previous.transactions) : 0;
  return { changed, added };
}
