/**
 * Which way a transaction reached the app: the same rules the server uses to total the channels, so a row
 * listed under a tab is always one of the rows counted on that tab's card.
 */

/** @returns {'unified'|'email'|'sms'|'push'|'other'} */
export function channelOf(sources) {
  const s = String(sources || '').toLowerCase();
  const email = s.includes('email') || s.includes('gmail');
  const sms = s.includes('sms');
  const push = s.includes('notification') || s.includes('mobile');
  if (s.includes('both') || (email && (sms || push))) return 'unified';
  if (push) return 'push';
  if (sms) return 'sms';
  if (email) return 'email';
  return 'other';
}

/** Tabs on the Channel Breakdown page: 'all' | 'email' | 'sms' | 'notification' | 'unified'. */
export function matchesChannelTab(tab, sources) {
  if (tab === 'all') return true;
  const channel = channelOf(sources);
  return tab === 'notification' ? channel === 'push' : channel === tab;
}
