import { useEffect, useRef } from 'react';

/**
 * Run [callback] whenever [key] changes after the first render. The page's own first load is not repeated:
 * this is for "the data changed on the server, load it again quietly".
 */
export function useRefreshOn(key, callback) {
  const last = useRef(key);
  const latest = useRef(callback);

  useEffect(() => {
    latest.current = callback;
  });

  useEffect(() => {
    if (last.current === key) return;
    last.current = key;
    latest.current();
  }, [key]);
}
