import React from 'react';
import { DatabaseBackup, X } from 'lucide-react';
import '../dashboard.css';

/**
 * Shown when the server's database is not the one this browser saw last time. Without it the website would just
 * look empty and nothing would say why the phone's data is "missing".
 */
export default function ServerResetBanner({ onDismiss }) {
  return (
    <div className="dx-notice warn" role="status" style={{ margin: '0 32px 16px' }}>
      <DatabaseBackup size={16} style={{ flexShrink: 0, marginTop: 1 }} />
      <div>
        <strong>The server's data was reset.</strong> Free hosting clears the database whenever the server restarts or
        is updated, so transactions saved before that are gone from this site. Open the Android app and it will
        send your messages again (a few minutes for a long history). Entries typed in by hand and Gmail-only
        records cannot be recovered that way.
      </div>
      <button type="button" className="btn btn-secondary btn-icon" onClick={onDismiss} title="Dismiss" aria-label="Dismiss">
        <X size={14} />
      </button>
    </div>
  );
}
