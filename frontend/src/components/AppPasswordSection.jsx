import React, { useState } from 'react';
import { Smartphone } from 'lucide-react';
import { api } from '../api';

/**
 * Lets any signed-in user (including Google / Microsoft accounts, which have no password)
 * choose the password used to sign in to the mobile app with their email.
 */
export default function AppPasswordSection({ email }) {
  const [currentPassword, setCurrentPassword] = useState('');
  const [newPassword, setNewPassword] = useState('');
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState(null); // { ok: boolean, text: string }

  const save = async (e) => {
    e.preventDefault();
    if (newPassword.length < 6) {
      setMessage({ ok: false, text: 'Use at least 6 characters.' });
      return;
    }
    try {
      setBusy(true);
      setMessage(null);
      await api.setAppPassword({ newPassword, currentPassword: currentPassword || undefined });
      setMessage({ ok: true, text: `Saved. In the app, sign in with ${email || 'your email'} and this password.` });
      setNewPassword('');
      setCurrentPassword('');
    } catch (err) {
      setMessage({ ok: false, text: err.message });
    } finally {
      setBusy(false);
    }
  };

  return (
    <form className="profile-guarantee-box" onSubmit={save} style={{ marginBottom: '14px' }}>
      <div style={{ fontWeight: 600, color: '#e2e8f0', fontSize: '0.8rem', marginBottom: '4px', display: 'flex', alignItems: 'center', gap: '6px' }}>
        <Smartphone size={14} /> Mobile app password
      </div>
      <div style={{ color: '#94a3b8', fontSize: '0.78rem', lineHeight: 1.5, marginBottom: '10px' }}>
        Sign in to the Android app with your email and a password. Signed in with Google or Microsoft? Set one here once.
      </div>
      <input
        className="form-input"
        type="password"
        autoComplete="current-password"
        placeholder="Current password (only if you already set one)"
        value={currentPassword}
        onChange={(e) => setCurrentPassword(e.target.value)}
        style={{ marginBottom: '8px' }}
      />
      <input
        className="form-input"
        type="password"
        autoComplete="new-password"
        placeholder="New app password (min 6 characters)"
        value={newPassword}
        onChange={(e) => setNewPassword(e.target.value)}
        style={{ marginBottom: '8px' }}
      />
      <button className="btn btn-primary" type="submit" disabled={busy || !newPassword}>
        {busy ? 'Saving...' : 'Save app password'}
      </button>
      {message && (
        <div role="status" style={{ marginTop: '8px', fontSize: '0.78rem', color: message.ok ? '#34d399' : '#fb7185' }}>
          {message.text}
        </div>
      )}
    </form>
  );
}
