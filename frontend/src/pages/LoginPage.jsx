import React, { useEffect, useRef, useState } from 'react';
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
  ArrowLeft,
  LogIn,
  UserPlus,
  Fingerprint,
  CheckCircle2,
} from 'lucide-react';
import { useAuth } from '../auth/AuthProvider';
import { renderGoogleButton } from '../auth/googleIdentity';

export default function LoginPage() {
  const {
    register,
    login,
    loginWithGoogleCredential,
    forgotPassword,
    resetPassword,
    config,
    resetToken,
    clearResetToken,
    error: contextError,
    setError: setContextError,
  } = useAuth();

  // 'login' | 'signup' | 'forgot' | 'reset'
  const [mode, setMode] = useState(resetToken ? 'reset' : 'login');
  const [name, setName] = useState('');
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [showPassword, setShowPassword] = useState(false);
  const [isSubmitting, setIsSubmitting] = useState(false);
  const [errorMessage, setErrorMessage] = useState(null);
  const [notice, setNotice] = useState(null);
  const googleSlot = useRef(null);
  const minLength = config.minPasswordLength || 8;
  const showGoogle = config.googleEnabled && (mode === 'login' || mode === 'signup');

  const clearAllErrors = () => {
    setErrorMessage(null);
    setNotice(null);
    if (setContextError) setContextError(null);
  };

  const activeError = errorMessage || contextError;

  const handleTabSwitch = (newMode) => {
    setMode(newMode);
    clearAllErrors();
    setPassword('');
  };

  // Google's own button, redrawn when the wording (sign in / sign up) changes
  useEffect(() => {
    if (!showGoogle || !googleSlot.current) return undefined;
    let alive = true;
    renderGoogleButton(googleSlot.current, {
      clientId: config.googleClientId,
      text: mode === 'signup' ? 'signup_with' : 'signin_with',
      onCredential: async (credential) => {
        clearAllErrors();
        setIsSubmitting(true);
        try {
          await loginWithGoogleCredential(credential);
        } catch (err) {
          if (alive) setErrorMessage(err.message || 'Google sign-in failed. Please try again.');
        } finally {
          if (alive) setIsSubmitting(false);
        }
      },
    }).catch((err) => alive && setErrorMessage(err.message));
    return () => {
      alive = false;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [showGoogle, mode, config.googleClientId]);

  const handleForgot = async (e) => {
    e.preventDefault();
    clearAllErrors();
    const cleanEmail = email.trim();
    if (!cleanEmail) {
      setErrorMessage('Please enter your email address.');
      return;
    }
    try {
      setIsSubmitting(true);
      const res = await forgotPassword(cleanEmail);
      setNotice(res?.message || 'If an account exists for that email, we have sent a link to reset the password.');
      // Development servers with no email set up hand the link back so the flow can still be tried
      if (res?.dev_reset_link) setNotice(`${res.message} (Development: ${res.dev_reset_link})`);
    } catch (err) {
      setErrorMessage(err.message || 'Could not send the reset email. Please try again.');
    } finally {
      setIsSubmitting(false);
    }
  };

  const handleReset = async (e) => {
    e.preventDefault();
    clearAllErrors();
    if (password.length < minLength) {
      setErrorMessage(`Password must be at least ${minLength} characters long.`);
      return;
    }
    try {
      setIsSubmitting(true);
      await resetPassword({ token: resetToken, newPassword: password });
      clearResetToken(); // signed in: the app takes over
    } catch (err) {
      setErrorMessage(err.message || 'Could not change the password. Please ask for a new link.');
    } finally {
      setIsSubmitting(false);
    }
  };

  const handleSubmit = async (e) => {
    e.preventDefault();
    clearAllErrors();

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
      if (password.length < minLength) {
        setErrorMessage(`Password must be at least ${minLength} characters long.`);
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
    activeError && activeError.toLowerCase().includes('already have an account');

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
            <span>Private, secure personal finance</span>
          </div>
        </div>

        {/* Brand Icon & Name */}
        <div className="login-brand-header">
          <div className="login-brand-icon">
            <ShieldCheck size={32} className="brand-shield-svg" />
          </div>
          <h1 className="login-title">Nexus Finance</h1>
          <p className="login-subtitle">
            {mode === 'login' && 'Welcome back. Access your private personal finance ledger.'}
            {mode === 'signup' && 'Create your private account to start tracking transactions.'}
            {mode === 'forgot' && 'Enter your email and we will send you a link to choose a new password.'}
            {mode === 'reset' && 'Choose a new password for your account.'}
          </p>
        </div>

        {/* Log In / Sign Up Mode Switcher Tabs */}
        {(mode === 'login' || mode === 'signup') && (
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
        )}

        {/* Sign in / up with Google: shown only when the server is set up for it */}
        {showGoogle && (
          <>
            <div className="login-actions" style={{ display: 'flex', justifyContent: 'center', opacity: isSubmitting ? 0.6 : 1 }}>
              <div ref={googleSlot} aria-label={mode === 'signup' ? 'Sign up with Google' : 'Sign in with Google'} />
            </div>
            <div className="auth-divider">
              <span>or continue with email</span>
            </div>
          </>
        )}

        {/* Error Alert Banner with Direct Action */}
        {activeError && (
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
              <div style={{ fontWeight: 600 }}>{activeError}</div>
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

          </div>
        )}

        {notice && (
          <div className="auth-notice" role="status" style={{ background: 'rgba(16,185,129,0.12)', border: '1px solid rgba(16,185,129,0.4)', borderRadius: 12, padding: '12px 14px', color: '#6ee7b7', fontSize: '0.84rem', marginBottom: 20, display: 'flex', gap: 8, lineHeight: 1.45 }}>
            <CheckCircle2 size={16} style={{ marginTop: 2, flexShrink: 0 }} />
            <div style={{ wordBreak: 'break-word' }}>{notice}</div>
          </div>
        )}

        {mode === 'forgot' && (
          <form onSubmit={handleForgot} className="email-auth-form">
            <div className="auth-input-wrapper">
              <Mail size={16} className="auth-input-icon" />
              <input
                type="email"
                className="auth-input"
                placeholder="The email you signed up with"
                value={email}
                onChange={(e) => setEmail(e.target.value)}
                disabled={isSubmitting}
                autoComplete="email"
                autoFocus
                required
              />
            </div>
            <button type="submit" className="email-submit-btn" disabled={isSubmitting}>
              <span>{isSubmitting ? 'Sending…' : 'Send reset link'}</span>
              {!isSubmitting && <ArrowRight size={15} />}
            </button>
            <button type="button" className="auth-switch-btn" style={{ marginTop: 14 }} onClick={() => handleTabSwitch('login')}>
              <ArrowLeft size={13} style={{ verticalAlign: '-2px' }} /> Back to sign in
            </button>
          </form>
        )}

        {mode === 'reset' && (
          <form onSubmit={handleReset} className="email-auth-form">
            <div className="auth-input-wrapper">
              <Lock size={16} className="auth-input-icon" />
              <input
                type={showPassword ? 'text' : 'password'}
                className="auth-input"
                style={{ paddingRight: '42px' }}
                placeholder={`New password (minimum ${minLength} characters)`}
                value={password}
                onChange={(e) => setPassword(e.target.value)}
                disabled={isSubmitting}
                autoComplete="new-password"
                autoFocus
                required
              />
              <button type="button" className="auth-input-toggle" onClick={() => setShowPassword((p) => !p)} tabIndex={-1} title={showPassword ? 'Hide password' : 'Show password'}>
                {showPassword ? <EyeOff size={16} /> : <Eye size={16} />}
              </button>
            </div>
            <button type="submit" className="email-submit-btn" disabled={isSubmitting}>
              <span>{isSubmitting ? 'Saving…' : 'Change password and sign in'}</span>
              {!isSubmitting && <ArrowRight size={15} />}
            </button>
            <button type="button" className="auth-switch-btn" style={{ marginTop: 14 }} onClick={() => { clearResetToken(); handleTabSwitch('forgot'); }}>
              Ask for a new link
            </button>
          </form>
        )}

        {/* Authentication Form */}
        {(mode === 'login' || mode === 'signup') && (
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
              placeholder={mode === 'signup' ? `Password (minimum ${minLength} characters)` : 'Password'}
              autoComplete={mode === 'signup' ? 'new-password' : 'current-password'}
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
          {mode === 'login' && config.passwordResetAvailable !== false && (
            <button type="button" className="auth-switch-btn" style={{ marginTop: 12, alignSelf: 'center' }} onClick={() => handleTabSwitch('forgot')}>
              Forgot password?
            </button>
          )}
        </form>
        )}

        {/* Switcher Prompt */}
        {(mode === 'login' || mode === 'signup') && (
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
        )}

        {/* Security Specs List */}
        <div className="login-security-features">
          <div className="security-feat-item">
            <Fingerprint size={15} className="feat-icon" />
            <span>Passwords are salted and hashed, never stored</span>
          </div>
          <div className="security-feat-item">
            <Lock size={15} className="feat-icon" />
            <span>Each account sees only its own transactions</span>
          </div>
          <div className="security-feat-item">
            <ShieldCheck size={15} className="feat-icon" />
            <span>Sessions end when the password is changed</span>
          </div>
        </div>
      </div>
    </div>
  );
}
