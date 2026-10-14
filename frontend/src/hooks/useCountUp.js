import { useState, useEffect } from 'react';

/**
 * Custom hook to smoothly animate a number counting up from start to end value
 * @param {number} end - Target number to count up to
 * @param {number} duration - Duration in milliseconds (default 750ms)
 * @param {number} decimals - Number of decimal places
 * @returns {number} The current animated value
 */
export function useCountUp(end = 0, duration = 750, decimals = 0) {
  const [count, setCount] = useState(0);

  useEffect(() => {
    const endVal = Number(end) || 0;
    if (endVal === 0) {
      setCount(0);
      return;
    }

    let startTimestamp = null;
    let startVal = 0;
    let animationFrameId;

    const step = (timestamp) => {
      if (!startTimestamp) startTimestamp = timestamp;
      const elapsed = timestamp - startTimestamp;
      const progress = Math.min(elapsed / duration, 1);

      // easeOutCubic curve
      const ease = 1 - Math.pow(1 - progress, 3);
      const current = startVal + (endVal - startVal) * ease;

      setCount(Number(current.toFixed(decimals)));

      if (progress < 1) {
        animationFrameId = requestAnimationFrame(step);
      } else {
        setCount(endVal);
      }
    };

    animationFrameId = requestAnimationFrame(step);

    return () => {
      if (animationFrameId) cancelAnimationFrame(animationFrameId);
    };
  }, [end, duration, decimals]);

  return count;
}
