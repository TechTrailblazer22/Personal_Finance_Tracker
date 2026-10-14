import React from 'react';
import { HelpCircle } from 'lucide-react';

export default function EmptyState({
  icon: Icon = HelpCircle,
  title = 'No records found',
  description = 'There is currently no activity recorded for this view.',
  actionText,
  onAction,
  iconColor = 'var(--primary-light)',
  iconBg = 'var(--primary-bg)',
}) {
  return (
    <div className="empty-state-container">
      <div
        className="empty-state-icon"
        style={{
          background: iconBg,
          color: iconColor,
        }}
      >
        <Icon size={28} />
      </div>
      <h3 className="empty-state-title">{title}</h3>
      <p className="empty-state-desc">{description}</p>
      {actionText && onAction && (
        <button className="btn btn-primary empty-state-btn" onClick={onAction}>
          {actionText}
        </button>
      )}
    </div>
  );
}
