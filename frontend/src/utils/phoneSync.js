/**
 * Words for the "is my phone sending data here?" widget, from the server's per-account phone status.
 *
 * `listener` is `health.listener`: { status, last_seen_str, sms_count, notification_count, hint, ... }.
 */

const HEADLINES = {
  active: 'Phone synced recently',
  idle: 'Nothing new today',
  warning: 'Phone not synced for over a week',
  pending: 'Waiting for your phone',
};

function plural(n, one, many) {
  return `${n} ${n === 1 ? one : many}`;
}

export function phoneSummary(listener) {
  if (!listener) {
    return { tone: 'connecting', headline: 'Connecting...', detail: '', counts: '' };
  }
  const tone = HEADLINES[listener.status] ? listener.status : 'idle';
  const sms = Number(listener.sms_count) || 0;
  const push = Number(listener.notification_count) || 0;

  const parts = [];
  if (sms) parts.push(`${plural(sms, 'transaction', 'transactions')} from SMS`);
  if (push) parts.push(`${plural(push, 'transaction', 'transactions')} from notifications`);

  const detail =
    tone === 'pending'
      ? 'Open the Android app and sign in with this account.'
      : listener.last_seen_str
        ? `Last sync: ${listener.last_seen_str}`
        : '';

  return { tone, headline: HEADLINES[tone], detail, counts: parts.join(' · ') };
}
