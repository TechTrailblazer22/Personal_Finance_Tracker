import React from 'react';
import { describePhoneRequest } from '../utils/phoneSyncRequest';

/**
 * One line about the phone's part in the current search: asking it, waiting for it, or what it found.
 * Says nothing when there is nothing to say (no phone connected, nothing asked yet), and never blocks the list.
 */
export default function PhoneSyncBanner({ request, onRetry }) {
  const { tone, text, canRetry } = describePhoneRequest(request);
  if (tone === 'none') return null;

  return (
    <div
      className={`dx-notice${tone === 'failed' || tone === 'waiting' ? ' warn' : ''}`}
      role={tone === 'failed' ? 'alert' : 'status'}
      data-testid="phone-sync-banner"
      data-tone={tone}
      style={{ marginBottom: 12 }}
    >
      <div>
        <span aria-hidden="true" style={{ marginRight: 8 }}>
          {tone === 'working' ? '📱' : tone === 'done' ? '✅' : tone === 'waiting' ? '📵' : '⚠️'}
        </span>
        {text}
      </div>
      {canRetry && onRetry && (
        <button type="button" className="btn btn-secondary" onClick={onRetry}>
          Try again
        </button>
      )}
    </div>
  );
}
