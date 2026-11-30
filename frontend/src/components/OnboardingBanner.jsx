import React, { useState } from 'react';
import { Sparkles, Mail, Smartphone, Check, X, ArrowRight, Database } from 'lucide-react';
import { api } from '../api';

export default function OnboardingBanner({ onSyncGmail, isSyncing, onNavigate, transactionCount = 0, onRefresh }) {
  const [isDismissed, setIsDismissed] = useState(() => {
    return localStorage.getItem('nexus_onboarding_dismissed') === 'true';
  });
  const [isSeeding, setIsSeeding] = useState(false);
  const [seedSuccess, setSeedSuccess] = useState(false);

  if (isDismissed || transactionCount > 5) {
    return null;
  }

  const handleDismiss = () => {
    setIsDismissed(true);
    localStorage.setItem('nexus_onboarding_dismissed', 'true');
  };

  const handleSeedData = async () => {
    try {
      setIsSeeding(true);
      await api.seedDemoData();
      setSeedSuccess(true);
      onRefresh?.();
    } catch (err) {
      console.warn('Seed data error:', err.message);
    } finally {
      setIsSeeding(false);
    }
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
            Capture all your expenses automatically from your bank SMS, real-time Android payment notifications and Gmail.
          </p>
        </div>
        <button className="onboarding-close" onClick={handleDismiss} title="Dismiss">
          <X size={16} />
        </button>
      </div>

      <div className="onboarding-steps-grid">
        {/* Step 1: Starter Sample Data */}
        <div className="onboarding-step-box">
          <div className="step-num">Step 1</div>
          <div className="step-content">
            <div className="step-title">
              <Database size={16} style={{ color: '#38bdf8' }} /> Starter Sample Data
            </div>
            <div className="step-desc">
              Populate 5 sample transactions (Swiggy, Amazon, Uber, Salary) to preview charts and cashflow immediately.
            </div>
            <button
              className="btn btn-primary step-btn"
              onClick={handleSeedData}
              disabled={isSeeding || seedSuccess}
            >
              {seedSuccess ? '✓ Loaded 5 Transactions' : isSeeding ? 'Loading Data...' : 'Load Starter Transactions'}
            </button>
          </div>
        </div>

        {/* Step 2: Android Companion */}
        <div className="onboarding-step-box">
          <div className="step-num">Step 2</div>
          <div className="step-content">
            <div className="step-title">
              <Smartphone size={16} style={{ color: 'var(--violet)' }} /> Android App (SMS + alerts)
            </div>
            <div className="step-desc">
              Sign in to the Android app with this account. It sends your past bank SMS and listens live to UPI alerts (GPay, PhonePe, Paytm, HDFC, SBI).
            </div>
            <button
              className="btn btn-secondary step-btn"
              onClick={() => onNavigate('channels')}
            >
              See what your phone sent <ArrowRight size={14} />
            </button>
          </div>
        </div>

        {/* Step 3: Gmail Sync */}
        <div className="onboarding-step-box">
          <div className="step-num">Step 3</div>
          <div className="step-content">
            <div className="step-title">
              <Mail size={16} style={{ color: 'var(--cyan)' }} /> Sync Gmail Statements
            </div>
            <div className="step-desc">
              Parses bank transaction alerts and credit card statement emails automatically.
            </div>
            <button
              className="btn btn-secondary step-btn"
              onClick={onSyncGmail}
              disabled={isSyncing}
            >
              {isSyncing ? 'Syncing Now...' : 'Run Gmail Sync'}
            </button>
          </div>
        </div>
      </div>
    </div>
  );
}
