/**
 * Asking the phone app to check its messages when a search runs on the website.
 *
 * Pure helpers: which period to ask for, what to say about a request in each state, and how fast to poll it.
 * The request itself lives on the server (see the backend's phone_sync module); the phone app picks it up.
 */

import { dateParams } from './searchFilters.js';

const pad = (n) => String(n).padStart(2, '0');

/** Terminal states: nothing more will happen to the request. */
const FINISHED = new Set(['done', 'failed', 'expired']);

/** The period a search covers, as the phone is asked for it: { start_date?, end_date? } (open ends are left out). */
export function phoneWindow(filters, today = new Date()) {
  const params = dateParams(filters, today);
  if (params.month) {
    const [year, month] = params.month.split('-').map(Number);
    const lastDay = new Date(year, month, 0).getDate(); // day 0 of the next month is this month's last day
    return { start_date: `${year}-${pad(month)}-01`, end_date: `${year}-${pad(month)}-${pad(lastDay)}` };
  }
  const out = {};
  if (params.start_date) out.start_date = params.start_date;
  if (params.end_date) out.end_date = params.end_date;
  return out;
}

const shortDay = (iso) => new Date(`${iso}T00:00:00`).toLocaleDateString('en-IN', { day: 'numeric', month: 'short', year: 'numeric' });

/** "1 Oct 2026 – 18 Oct 2026", "since 1 Oct 2026", "until 18 Oct 2026" or "all time". */
export function describeWindow(w) {
  const start = w?.start_date;
  const end = w?.end_date;
  if (start && end) return start === end ? shortDay(start) : `${shortDay(start)} – ${shortDay(end)}`;
  if (start) return `since ${shortDay(start)}`;
  if (end) return `until ${shortDay(end)}`;
  return 'all time';
}

export function isFinished(request) {
  return Boolean(request) && (FINISHED.has(request.status) || request.status === 'unavailable' || request.status === 'error');
}

const plural = (n, one, many) => `${n} ${n === 1 ? one : many}`;

/**
 * What to tell the user about a request: { tone, text, canRetry }.
 * tone: 'none' (say nothing) | 'working' | 'waiting' | 'done' | 'failed'.
 * [request] is the server's answer, or null before anything was asked.
 */
export function describePhoneRequest(request) {
  if (!request) return { tone: 'none', text: '', canRetry: false };

  // Nobody ever connected a phone to this account, or the server is an older one: there is nothing to ask
  if (request.status === 'unavailable') return { tone: 'none', text: '', canRetry: false };

  const period = describeWindow(request);

  switch (request.status) {
    case 'claimed':
      return { tone: 'working', text: `Your phone is checking its messages for ${period}…`, canRetry: false };
    case 'pending':
      return request.phone_online
        ? { tone: 'working', text: `Asking your phone to check ${period}…`, canRetry: false }
        : {
            tone: 'waiting',
            text: `Your phone isn't connected right now. Open the Finance Tracker app on it and it will check ${period} by itself.`,
            canRetry: false,
          };
    case 'done':
      return Number(request.imported) > 0
        ? { tone: 'done', text: `Your phone found ${plural(Number(request.imported), 'new transaction', 'new transactions')} for ${period}.`, canRetry: false }
        : { tone: 'done', text: `Your phone checked ${period}: nothing new.`, canRetry: false };
    case 'failed':
      return {
        tone: 'failed',
        text: `Your phone could not finish checking ${period}${request.message ? `: ${request.message}` : '.'}`,
        canRetry: true,
      };
    case 'expired':
      return { tone: 'failed', text: `Your phone did not pick up the request for ${period}. Open the app and search again.`, canRetry: true };
    case 'error':
      return { tone: 'failed', text: `Could not ask your phone to check its messages${request.message ? ` (${request.message})` : ''}.`, canRetry: true };
    default:
      return { tone: 'none', text: '', canRetry: false };
  }
}

/** Milliseconds to wait before asking the server about a request again: quick at first, then relaxed. */
export function pollDelay(elapsedMs) {
  if (elapsedMs < 30_000) return 1500;
  if (elapsedMs < 120_000) return 3000;
  return 6000;
}

/** Stop watching after this long: the server forgets the request about then too. */
export const WATCH_LIMIT_MS = 30 * 60 * 1000;
