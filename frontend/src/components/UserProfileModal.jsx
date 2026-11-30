import React from 'react';
import {
  ShieldCheck,
  LogOut,
  Mail,
  UserCheck,
  Lock,
  Key,
  Calendar,
  CheckCircle2,
  X,
} from 'lucide-react';
import { useAuth } from '../auth/AuthProvider';
import AppPasswordSection from './AppPasswordSection';
import CardCountingSection from './CardCountingSection';

export default function UserProfileModal({ isOpen, onClose, onSettingsChanged }) {
  const { user, logout } = useAuth();

  if (!isOpen || !user) return null;

  const isGoogle = user.provider === 'google' || user.sub?.includes('google');
  const isMicrosoft = user.provider === 'microsoft' || user.sub?.includes('windowslive');

  return (
    <div className="auth-modal-overlay" onClick={onClose}>
      <div className="profile-modal-content" onClick={(e) => e.stopPropagation()}>
        {/* Header */}
        <div className="auth-modal-header">
          <div style={{ display: 'flex', alignItems: 'center', gap: '8px' }}>
            <ShieldCheck size={20} style={{ color: '#6366f1' }} />
            <span style={{ fontWeight: 700, fontSize: '1rem', color: '#f8fafc' }}>Identity & Security Profile</span>
          </div>
          <button className="modal-close-x" onClick={onClose}>
            <X size={18} />
          </button>
        </div>

        {/* User Card */}
        <div className="profile-user-hero">
          <div className="profile-avatar-wrapper">
            <img
              src={user.picture || 'https://api.dicebear.com/7.x/avataaars/svg?seed=Aditya'}
              alt={user.name}
              className="profile-avatar-img"
            />
            <div className={`profile-provider-badge ${isGoogle ? 'badge-google' : isMicrosoft ? 'badge-microsoft' : ''}`}>
              {isGoogle ? 'G' : isMicrosoft ? 'MS' : 'SSO'}
            </div>
          </div>
          <div className="profile-hero-info">
            <div className="profile-hero-name">{user.name}</div>
            <div className="profile-hero-email">{user.email}</div>
            <div className="profile-identity-tag">
              <CheckCircle2 size={13} style={{ color: '#34d399' }} />
              <span>Authenticated via {isGoogle ? 'Google OAuth2' : isMicrosoft ? 'Microsoft Account' : 'OAuth2 / OIDC'}</span>
            </div>
          </div>
        </div>

        {/* Security Specs */}
        <div className="profile-specs-grid">
          <div className="spec-item">
            <div className="spec-label">
              <Key size={13} /> Token Type
            </div>
            <div className="spec-val">RS256 Bearer JWT</div>
          </div>

          <div className="spec-item">
            <div className="spec-label">
              <Lock size={13} /> Session
            </div>
            <div className="spec-val">Signed token, ends when the password changes</div>
          </div>

          <div className="spec-item">
            <div className="spec-label">
              <ShieldCheck size={13} /> Sign-in method
            </div>
            <div className="spec-val">
              {String(user.provider || '').startsWith('google') ? 'Google' : 'Email and password'}
            </div>
          </div>

          <div className="spec-item">
            <div className="spec-label">
              <UserCheck size={13} /> User Subject ID
            </div>
            <div className="spec-val spec-mono" title={user.sub}>
              {user.sub?.length > 24 ? user.sub.slice(0, 24) + '...' : user.sub}
            </div>
          </div>
        </div>

        {/* How credit-card spending is counted */}
        <CardCountingSection onChanged={onSettingsChanged} />

        {/* Password for signing in to the mobile app */}
        <AppPasswordSection email={user.email} />

        {/* Compliance guarantees */}
        <div className="profile-guarantee-box">
          <div style={{ fontWeight: 600, color: '#e2e8f0', fontSize: '0.8rem', marginBottom: '4px' }}>
            🔒 Data Isolation & Privacy Guarantee
          </div>
          <div style={{ color: '#94a3b8', fontSize: '0.78rem', lineHeight: 1.5 }}>
            All ledger queries and personal finance intelligence are strictly scoped to your user ID. Raw notification and email credentials never leave your local environment.
          </div>
        </div>

        {/* Footer with Logout */}
        <div className="profile-modal-footer">
          <button className="btn btn-secondary" onClick={onClose}>
            Close
          </button>
          <button
            className="btn btn-danger-logout"
            onClick={() => {
              onClose();
              logout();
            }}
          >
            <LogOut size={16} />
            <span>Sign Out</span>
          </button>
        </div>
      </div>
    </div>
  );
}
