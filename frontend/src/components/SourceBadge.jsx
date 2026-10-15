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

  if (badge.includes('notification') || badge.includes('mobile') || badge.includes('sms')) {
    const isSms = badge.includes('sms');
    return (
      <span className="badge badge-mobile" title={isSms ? "Imported via Android SMS History" : "Captured via Android Payment Notification"}>
        <Smartphone size={12} /> {isSms ? "Mobile SMS" : "Mobile"}
      </span>
    );
  }

  if (badge.includes('manual')) {
    return (
      <span className="badge" style={{ background: 'rgba(245,158,11,0.15)', color: '#fbbf24', border: '1px solid rgba(245,158,11,0.3)' }} title="Manually Entered Transaction">
        ✍️ Manual
      </span>
    );
  }

  return (
    <span className="badge badge-gmail" title="Captured via Gmail Sync">
      <Mail size={12} /> Gmail
    </span>
  );
}
