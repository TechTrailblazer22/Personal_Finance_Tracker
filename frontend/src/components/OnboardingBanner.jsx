import React, { useState } from 'react';
import { Sparkles, Mail, Smartphone, Check, X, ArrowRight } from 'lucide-react';

export default function OnboardingBanner({ onSyncGmail, isSyncing, onNavigate, transactionCount = 0 }) {
  const [isDismissed, setIsDismissed] = useState(() => {
    return localStorage.getItem('nexus_onboarding_dismissed') === 'true';
  });

  if (isDismissed || transactionCount > 5) {
    return null;
  }

  const handleDismiss = () => {
    setIsDismissed(true);
    localStorage.setItem('nexus_onboarding_dismissed', 'true');
  };

  return (
    <div className="onboarding-card">
      <div className="onboarding-header">
        <div className="onboarding-title-group">
          <div className="onboarding-badge">
            <Sparkles size={14} /> Quick Setup
          </div>
          <h2 className="onboarding-title">Welcome to Nexus Finance Intelligence!</h2>
          <p className="onboarding-subtitle">
            Capture all your expenses automatically via Gmail Sync & real-time Android push notifications.
          </p>
        </div>
        <button className="onboarding-close" onClick={handleDismiss} title="Dismiss">
          <X size={16} />
        </button>
      </div>

      <div className="onboarding-steps-grid">
        {/* Step 1: Gmail Sync */}
        <div className="onboarding-step-box">
          <div className="step-num">Step 1</div>
          <div className="step-content">
            <div className="step-title">
              <Mail size={16} style={{ color: 'var(--cyan)' }} /> Sync Gmail Statements
            </div>
            <div className="step-desc">
              Parses bank transaction alerts and credit card statement emails automatically.
            </div>
            <button
              className="btn btn-primary step-btn"
              onClick={onSyncGmail}
              disabled={isSyncing}
            >
              {isSyncing ? 'Syncing Now...' : 'Run First Gmail Sync'}
            </button>
          </div>
        </div>

        {/* Step 2: Android Companion */}
        <div className="onboarding-step-box">
          <div className="step-num">Step 2</div>
          <div className="step-content">
            <div className="step-title">
              <Smartphone size={16} style={{ color: 'var(--violet)' }} /> Android Push Listener
            </div>
            <div className="step-desc">
              Listens live to UPI alerts (GPay, PhonePe, Paytm, HDFC, SBI) within 2 seconds of payment.
            </div>
            <button
              className="btn btn-secondary step-btn"
              onClick={() => onNavigate('channels')}
            >
              View Ingestion Channels <ArrowRight size={14} />
            </button>
          </div>
        </div>
      </div>
    </div>
  );
}
