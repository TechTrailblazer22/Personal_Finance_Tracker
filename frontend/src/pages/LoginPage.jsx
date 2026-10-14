import React, { useState } from 'react';
import {
  ShieldCheck,
  Lock,
  Mail,
  User,
  Eye,
  EyeOff,
  Sparkles,
  AlertCircle,
  ArrowRight,
  LogIn,
  UserPlus,
  Zap,
  Fingerprint,
} from 'lucide-react';
import { useAuth } from '../auth/AuthProvider';

export default function LoginPage() {
  const { register, login, loginWithDemo } = useAuth();

  const [mode, setMode] = useState('login'); // 'login' | 'signup'
  const [name, setName] = useState('');
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [showPassword, setShowPassword] = useState(false);
  const [isSubmitting, setIsSubmitting] = useState(false);
  const [errorMessage, setErrorMessage] = useState(null);
  const [successMessage, setSuccessMessage] = useState(null);

  const handleTabSwitch = (newMode) => {
    setMode(newMode);
    setErrorMessage(null);
    setSuccessMessage(null);
  };

  const handleSubmit = async (e) => {
    e.preventDefault();
    setErrorMessage(null);
    setSuccessMessage(null);

    const cleanEmail = email.trim();
    if (!cleanEmail) {
      setErrorMessage('Please enter your email address.');
      return;
    }

    if (!password) {
      setErrorMessage('Please enter your password.');
      return;
    }

    if (mode === 'signup') {
      if (!name.trim()) {
        setErrorMessage('Please enter your name.');
        return;
      }
      if (password.length < 6) {
        setErrorMessage('Password must be at least 6 characters long.');
        return;
      }
    }

    try {
      setIsSubmitting(true);
      if (mode === 'signup') {
        await register({
          name: name.trim(),
          email: cleanEmail,
          password,
        });
      } else {
        await login({
          email: cleanEmail,
          password,
        });
      }
    } catch (err) {
      console.warn('Authentication error:', err.message);
      setErrorMessage(err.message || 'Authentication failed. Please try again.');
    } finally {
      setIsSubmitting(false);
    }
  };

  const isAlreadyRegisteredError =
    errorMessage && errorMessage.toLowerCase().includes('already have an account');
  const isNoAccountError =
    errorMessage && errorMessage.toLowerCase().includes('no account found');

  return (
    <div className="login-screen-wrapper">
      {/* Ambient background glow orbs */}
      <div className="login-bg-glow glow-1"></div>
      <div className="login-bg-glow glow-2"></div>
      <div className="login-bg-glow glow-3"></div>

      <div className="login-card">
        {/* Top Header Badge */}
        <div className="login-badge-container">
          <div className="security-status-badge">
            <span className="badge-pulse-dot"></span>
            <span>Local Vault & Multi-Tenant Security</span>
          </div>
        </div>

        {/* Brand Icon & Name */}
        <div className="login-brand-header">
          <div className="login-brand-icon">
            <ShieldCheck size={32} className="brand-shield-svg" />
          </div>
          <h1 className="login-title">Nexus Finance</h1>
          <p className="login-subtitle">
            {mode === 'login'
              ? 'Welcome back. Access your private personal finance ledger.'
              : 'Create your private account to start tracking transactions.'}
          </p>
        </div>

        {/* Log In / Sign Up Mode Switcher Tabs */}
        <div className="auth-tab-container" role="tablist">
          <button
            type="button"
            role="tab"
            aria-selected={mode === 'login'}
            className={`auth-tab-btn ${mode === 'login' ? 'active' : ''}`}
            onClick={() => handleTabSwitch('login')}
          >
            <LogIn size={15} />
            <span>Log In</span>
          </button>
          <button
            type="button"
            role="tab"
            aria-selected={mode === 'signup'}
            className={`auth-tab-btn ${mode === 'signup' ? 'active' : ''}`}
            onClick={() => handleTabSwitch('signup')}
          >
            <UserPlus size={15} />
            <span>Sign Up</span>
          </button>
        </div>

        {/* Error Alert Banner with Direct Action */}
        {errorMessage && (
          <div
            style={{
              background: 'rgba(244, 63, 94, 0.15)',
              border: '1px solid rgba(244, 63, 94, 0.45)',
              borderRadius: '12px',
              padding: '12px 14px',
              color: '#fb7185',
              fontSize: '0.84rem',
              marginBottom: '20px',
              lineHeight: 1.45,
              display: 'flex',
              flexDirection: 'column',
              gap: '4px',
            }}
          >
            <div style={{ display: 'flex', alignItems: 'flex-start', gap: '8px' }}>
              <AlertCircle size={16} style={{ marginTop: '2px', flexShrink: 0 }} />
              <div style={{ fontWeight: 600 }}>{errorMessage}</div>
            </div>

            {/* Smart shortcut if user tries to sign up with existing account */}
            {isAlreadyRegisteredError && (
              <button
                type="button"
                className="auth-alert-action-btn"
                onClick={() => handleTabSwitch('login')}
              >
                <LogIn size={13} />
                <span>Switch to Log In with this email</span>
              </button>
            )}

            {/* Smart shortcut if user tries to log into non-existent account */}
            {isNoAccountError && (
              <button
                type="button"
                className="auth-alert-action-btn"
                onClick={() => handleTabSwitch('signup')}
              >
                <UserPlus size={13} />
                <span>Create account with this email</span>
              </button>
            )}
          </div>
        )}

        {/* Authentication Form */}
        <form onSubmit={handleSubmit} className="email-auth-form">
          {/* Full Name input (Only shown during Sign Up) */}
          {mode === 'signup' && (
            <div className="auth-input-wrapper">
              <User size={16} className="auth-input-icon" />
              <input
                type="text"
                className="auth-input"
                placeholder="Full Name (e.g. Aditya Sharma)"
                value={name}
                onChange={(e) => {
                  setName(e.target.value);
                  if (errorMessage) setErrorMessage(null);
                }}
                disabled={isSubmitting}
                required
                autoFocus
              />
            </div>
          )}

          {/* Email input */}
          <div className="auth-input-wrapper">
            <Mail size={16} className="auth-input-icon" />
            <input
              type="email"
              className="auth-input"
              placeholder="Email address (e.g. name@gmail.com)"
              value={email}
              onChange={(e) => {
                setEmail(e.target.value);
                if (errorMessage) setErrorMessage(null);
              }}
              disabled={isSubmitting}
              required
            />
          </div>

          {/* Password input with visibility toggle */}
          <div className="auth-input-wrapper">
            <Lock size={16} className="auth-input-icon" />
            <input
              type={showPassword ? 'text' : 'password'}
              className="auth-input"
              style={{ paddingRight: '42px' }}
              placeholder={mode === 'signup' ? 'Password (minimum 6 characters)' : 'Password'}
              value={password}
              onChange={(e) => {
                setPassword(e.target.value);
                if (errorMessage) setErrorMessage(null);
              }}
              disabled={isSubmitting}
              required
            />
            <button
              type="button"
              className="auth-input-toggle"
              onClick={() => setShowPassword((prev) => !prev)}
              tabIndex={-1}
              title={showPassword ? 'Hide password' : 'Show password'}
            >
              {showPassword ? <EyeOff size={16} /> : <Eye size={16} />}
            </button>
          </div>

          {/* Submit button */}
          <button
            type="submit"
            className="email-submit-btn"
            disabled={isSubmitting}
          >
            {isSubmitting ? (
              <span style={{ display: 'flex', alignItems: 'center', gap: '8px' }}>
                <span
                  style={{
                    width: '14px',
                    height: '14px',
                    border: '2px solid rgba(255,255,255,0.3)',
                    borderTopColor: '#ffffff',
                    borderRadius: '50%',
                    animation: 'spin 0.8s linear infinite',
                    display: 'inline-block',
                  }}
                ></span>
                <span>{mode === 'signup' ? 'Creating Account...' : 'Logging in...'}</span>
              </span>
            ) : mode === 'signup' ? (
              <>
                <Sparkles size={16} />
                <span>Register Account</span>
                <ArrowRight size={15} />
              </>
            ) : (
              <>
                <LogIn size={16} />
                <span>Log In</span>
                <ArrowRight size={15} />
              </>
            )}
          </button>
        </form>

        {/* Switcher Prompt */}
        <div className="auth-switch-prompt">
          {mode === 'login' ? (
            <span>
              Don't have an account?{' '}
              <button
                type="button"
                className="auth-switch-btn"
                onClick={() => handleTabSwitch('signup')}
              >
                Sign up →
              </button>
            </span>
          ) : (
            <span>
              Already have an account?{' '}
              <button
                type="button"
                className="auth-switch-btn"
                onClick={() => handleTabSwitch('login')}
              >
                Log in →
              </button>
            </span>
          )}
        </div>

        {/* One-click Demo Sandbox Option */}
        <div className="auth-divider">
          <span>or evaluate quickly</span>
        </div>

        <div className="login-actions" style={{ marginBottom: '16px' }}>
          <button
            type="button"
            className="social-btn"
            onClick={() => loginWithDemo('google')}
            disabled={isSubmitting}
            style={{ fontSize: '0.84rem', padding: '10px 16px', background: 'rgba(30, 41, 59, 0.45)' }}
          >
            <Zap size={15} style={{ color: '#f59e0b' }} />
            <span>Explore Demo Sandbox (Alex Morgan)</span>
          </button>
        </div>

        {/* Security Specs List */}
        <div className="login-security-features">
          <div className="security-feat-item">
            <Fingerprint size={15} className="feat-icon" />
            <span>PBKDF2-HMAC-SHA256 Password Cryptography</span>
          </div>
          <div className="security-feat-item">
            <Lock size={15} className="feat-icon" />
            <span>Isolated Multi-Tenant Transaction Vault</span>
          </div>
          <div className="security-feat-item">
            <ShieldCheck size={15} className="feat-icon" />
            <span>Signed HS256 JWT Session Tokens</span>
          </div>
        </div>
      </div>
    </div>
  );
}
