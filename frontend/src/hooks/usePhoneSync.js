import { useCallback, useEffect, useRef, useState } from 'react';
import { api } from '../api';
import { WATCH_LIMIT_MS, isFinished, pollDelay } from '../utils/phoneSyncRequest';

/**
 * Ask the account's phone app to check its messages for a period, then watch the request until it ends.
 *
 * `ask({ start_date, end_date })` leaves the request on the server; the phone app, which polls while it runs,
 * does the scan and reports back. `request` is the server's latest word on it (or null before anything was asked),
 * and `onFinished(request)` runs once when it ends (done, failed or expired). Asking again replaces what is being
 * watched, so a slow old answer can never overwrite a newer one. Watching stops when the page goes away.
 */
export function usePhoneSync({ onFinished } = {}) {
  const [request, setRequest] = useState(null);
  const sequence = useRef(0);
  const timer = useRef(null);
  const lastParams = useRef(null);
  const finishedCallback = useRef(onFinished);
  useEffect(() => {
    finishedCallback.current = onFinished;
  });

  const stop = useCallback(() => {
    clearTimeout(timer.current);
    timer.current = null;
  }, []);

  useEffect(() => stop, [stop]);

  const watch = useCallback(
    function watchRequest(id, mine, startedAt) {
      const elapsed = Date.now() - startedAt;
      if (elapsed > WATCH_LIMIT_MS) return;
      timer.current = setTimeout(async () => {
        try {
          const next = await api.getPhoneSyncRequest(id);
          if (sequence.current !== mine) return; // a newer search took over
          setRequest(next);
          if (isFinished(next)) {
            finishedCallback.current?.(next);
            return;
          }
        } catch {
          if (sequence.current !== mine) return;
          // a hiccup: keep the last answer on screen and try again
        }
        watchRequest(id, mine, startedAt);
      }, pollDelay(elapsed));
    },
    []
  );

  const ask = useCallback(
    async (params = {}) => {
      const mine = ++sequence.current;
      stop();
      lastParams.current = params;
      try {
        const first = await api.requestPhoneSync(params);
        if (sequence.current !== mine) return;
        setRequest(first);
        if (!isFinished(first)) watch(first.id, mine, Date.now());
      } catch (err) {
        if (sequence.current !== mine) return;
        setRequest({ status: 'error', message: String(err?.message || ''), ...params });
      }
    },
    [stop, watch]
  );

  const retry = useCallback(() => ask(lastParams.current || {}), [ask]);

  return { request, ask, retry };
}
