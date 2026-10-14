import React from 'react';
import { Zap, Smartphone, Mail, FileText } from 'lucide-react';

export default function SourceBadge({ badgeText }) {
  const badge = String(badgeText || '').toLowerCase();

  if (badge.includes('statement') || badge.includes('upload')) {
    return (
      <span className="badge badge-statement" title="Imported via Bank Statement Upload (CSV/PDF)">
        <FileText size={12} /> Statement
      </span>
    );
  }

  if (badge.includes('unified') || badge.includes('both')) {
    return (
      <span className="badge badge-unified" title="Captured and merged from both Gmail and Mobile Notification">
        <Zap size={12} /> Unified
      </span>
    );
  }

  if (badge.includes('notification') || badge.includes('mobile')) {
    return (
      <span className="badge badge-mobile" title="Captured via Android Payment Notification">
        <Smartphone size={12} /> Mobile Push
      </span>
    );
  }

  return (
    <span className="badge badge-gmail" title="Captured via Gmail Sync">
      <Mail size={12} /> Gmail
    </span>
  );
}
