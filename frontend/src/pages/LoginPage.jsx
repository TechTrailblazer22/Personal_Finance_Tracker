import React, { useState } from 'react';
import {
  ShieldCheck,
  Lock,
  Zap,
  KeyRound,
  Fingerprint,
  ChevronRight,
  Sparkles,
  AlertCircle,
  Mail,
  ArrowRight,
  LogIn,
  UserPlus,
} from 'lucide-react';
import { useAuth } from '../auth/AuthProvider';

export default function LoginPage() {
  const {
    loginWithGoogle,
    signUpWithGoogle,
    loginWithEmail,
    signUpWithEmail,
    isAuth0Configured,
    authConfig,
    error,
  } = useAuth();

  const [mode, setMode] = useState('login'); // 'login' | 'signup'
  const [email, setEmail] = useState('');
  const [showConfigModal, setShowConfigModal] = useState(false);
  const [isLoggingIn, setIsLoggingIn] = useState(false);

  const urlParams = new URLSearchParams(window.location.search);
  const urlError = urlParams.get('error_description') || urlParams.get('error');
  const activeError = error?.message || urlError;

  const handleGoogleAuth = async () => {
    try {
      setIsLoggingIn(true);
      if (mode === 'signup') {
        await signUpWithGoogle();
      } else {
        await loginWithGoogle();
      }
    } catch (err) {
      console.error('Google auth error:', err);
    } finally {
      setIsLoggingIn(false);
    }
  };

  const handleEmailAuth = async (e) => {
    e.preventDefault();
    if (!email.trim()) return;
    try {
      setIsLoggingIn(true);
      if (mode === 'signup') {
        await signUpWithEmail({ email: email.trim() });
      } else {
        await loginWithEmail({ email: email.trim() });
      }
    } catch (err) {
      console.error('Email auth error:', err);
    } finally {
      setIsLoggingIn(false);
    }
  };

  return (
    <div className="login-screen-wrapper">
      {/* Dynamic Background Glow Orbs */}
      <div className="login-bg-glow glow-1"></div>
      <div className="login-bg-glow glow-2"></div>
      <div className="login-bg-glow glow-3"></div>

      <div className="login-card">
        {/* Top Header Badge */}
        <div className="login-badge-container">
          <div className="security-status-badge">
            <span className="badge-pulse-dot"></span>
            <span>{isAuth0Configured ? 'Auth0 Enterprise SSO Active' : 'Zero-Config Security Sandbox'}</span>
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
              ? 'Welcome back. Access your private financial intelligence ledger.'
              : 'Start your journey. Private, AI-powered financial intelligence & analytics.'}
          </p>
        </div>

        {/* Log In / Sign Up Mode Switcher Tabs */}
        <div className="auth-tab-container" role="tablist">
          <button
            type="button"
            role="tab"
            aria-selected={mode === 'login'}
            className={`auth-tab-btn ${mode === 'login' ? 'active' : ''}`}
            onClick={() => setMode('login')}
          >
            <LogIn size={15} />
            <span>Log In</span>
          </button>
          <button
            type="button"
            role="tab"
            aria-selected={mode === 'signup'}
            className={`auth-tab-btn ${mode === 'signup' ? 'active' : ''}`}
            onClick={() => setMode('signup')}
          >
            <UserPlus size={15} />
            <span>Sign Up</span>
          </button>
        </div>

        {/* Error Alert Banner if Auth0 returned an error */}
        {activeError && (
          <div
            style={{
              background: 'rgba(244, 63, 94, 0.15)',
              border: '1px solid rgba(244, 63, 94, 0.4)',
              borderRadius: '12px',
              padding: '12px 14px',
              color: '#fb7185',
              fontSize: '0.8rem',
              marginBottom: '20px',
              lineHeight: 1.45,
              display: 'flex',
              alignItems: 'flex-start',
              gap: '10px',
            }}
          >
            <AlertCircle size={16} style={{ marginTop: '2px', flexShrink: 0 }} />
            <div>
              <div style={{ fontWeight: 700, marginBottom: '2px' }}>Authentication Notice</div>
              <div>{activeError}</div>
            </div>
          </div>
        )}

        {/* Social Authentication Actions */}
        <div className="login-actions">
          {/* Google OAuth2 Button */}
          <button
            className="social-btn google-btn"
            onClick={handleGoogleAuth}
            disabled={isLoggingIn}
          >
            <svg className="social-svg-icon" viewBox="0 0 24 24" width="20" height="20">
              <path
                fill="#4285F4"
                d="M22.56 12.25c0-.78-.07-1.53-.2-2.25H12v4.26h5.92c-.26 1.37-1.04 2.53-2.21 3.31v2.77h3.57c2.08-1.92 3.28-4.74 3.28-8.09z"
              />
              <path
                fill="#34A853"
                d="M12 23c2.97 0 5.46-.98 7.28-2.66l-3.57-2.77c-.98.66-2.23 1.06-3.71 1.06-2.86 0-5.29-1.93-6.16-4.53H2.18v2.84C3.99 20.53 7.7 23 12 23z"
              />
              <path
                fill="#FBBC05"
                d="M5.84 14.09c-.22-.66-.35-1.36-.35-2.09s.13-1.43.35-2.09V7.06H2.18C1.43 8.55 1 10.22 1 12s.43 3.45 1.18 4.94l2.85-2.22.81-.63z"
              />
              <path
                fill="#EA4335"
                d="M12 5.38c1.62 0 3.06.56 4.21 1.64l3.15-3.15C17.45 2.09 14.97 1 12 1 7.7 1 3.99 3.47 2.18 7.06l3.66 2.84c.87-2.6 3.3-4.52 6.16-4.52z"
              />
            </svg>
            <span>{mode === 'signup' ? 'Sign up with Google' : 'Continue with Google'}</span>
          </button>
        </div>

        {/* Divider */}
        <div className="auth-divider">
          <span>or continue with email</span>
        </div>

        {/* Email Authentication Form */}
        <form onSubmit={handleEmailAuth} className="email-auth-form">
          <div className="auth-input-wrapper">
            <Mail size={16} className="auth-input-icon" />
            <input
              type="email"
              className="auth-input"
              placeholder="Enter your email address..."
              value={email}
              onChange={(e) => setEmail(e.target.value)}
              disabled={isLoggingIn}
              required
            />
          </div>

          <button
            type="submit"
            className="email-submit-btn"
            disabled={isLoggingIn || !email.trim()}
          >
            {isLoggingIn ? (
              <span>Redirecting to Auth0...</span>
            ) : mode === 'signup' ? (
              <>
                <Sparkles size={16} />
                <span>Create Account</span>
                <ArrowRight size={15} />
              </>
            ) : (
              <>
                <LogIn size={16} />
                <span>Log In with Email</span>
                <ArrowRight size={15} />
              </>
            )}
          </button>
        </form>

        {/* Contextual Mode Switcher Link */}
        <div className="auth-switch-prompt">
          {mode === 'login' ? (
            <span>
              Don't have an account?{' '}
              <button
                type="button"
                className="auth-switch-btn"
                onClick={() => setMode('signup')}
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
                onClick={() => setMode('login')}
              >
                Log in →
              </button>
            </span>
          )}
        </div>

        {/* Feature Security List */}
        <div className="login-security-features">
          <div className="security-feat-item">
            <Fingerprint size={16} className="feat-icon" />
            <span>PKCE Authorization Flow</span>
          </div>
          <div className="security-feat-item">
            <Lock size={16} className="feat-icon" />
            <span>256-Bit Scoped User Isolation</span>
          </div>
          <div className="security-feat-item">
            <Zap size={16} className="feat-icon" />
            <span>In-Memory Token Rotation</span>
          </div>
        </div>

        {/* Auth0 vs Sandbox info footer */}
        <div className="login-footer">
          <button
            className="config-info-toggle-btn"
            onClick={() => setShowConfigModal(true)}
          >
            <KeyRound size={14} />
            <span>{isAuth0Configured ? 'Tenant: ' + authConfig.domain : 'Setup Custom Auth0 Tenant'}</span>
            <ChevronRight size={13} />
          </button>
        </div>
      </div>

      {/* Cloud Auth0 Setup Instructions Modal */}
      {showConfigModal && (
        <div className="auth-modal-overlay" onClick={() => setShowConfigModal(false)}>
          <div className="auth-modal-content" onClick={(e) => e.stopPropagation()}>
            <div className="auth-modal-header">
              <div style={{ display: 'flex', alignItems: 'center', gap: '10px' }}>
                <KeyRound size={20} style={{ color: '#818cf8' }} />
                <h3>Auth0 Tenant Configuration</h3>
              </div>
              <button
                className="modal-close-x"
                onClick={() => setShowConfigModal(false)}
              >
                ×
              </button>
            </div>

            <div className="auth-modal-body">
              <p style={{ color: '#94a3b8', fontSize: '0.88rem', marginBottom: '14px', lineHeight: 1.6 }}>
                Nexus Finance supports seamless zero-config demo login out of the box, as well as production Auth0 OAuth2 with Google and Email/Password connections.
              </p>

              <div className="config-step-card">
                <div className="step-num">1</div>
                <div>
                  <div className="step-title">Create Free Auth0 Account</div>
                  <div className="step-desc">Register at <a href="https://auth0.com" target="_blank" rel="noreferrer" style={{ color: '#818cf8' }}>auth0.com</a> and create a Single Page Application.</div>
                </div>
              </div>

              <div className="config-step-card">
                <div className="step-num">2</div>
                <div>
                  <div className="step-title">Allowed URLs</div>
                  <div className="step-desc">Set Callback, Logout & Web Origin URLs to: <code style={{ color: '#38bdf8' }}>http://localhost:5173</code></div>
                </div>
              </div>

              <div className="config-step-card">
                <div className="step-num">3</div>
                <div>
                  <div className="step-title">Enable Email Database Connection</div>
                  <div className="step-desc">Under <strong>Authentication → Database</strong>, make sure <code style={{ color: '#38bdf8' }}>Username-Password-Authentication</code> is enabled and linked to your app.</div>
                </div>
              </div>

              <div className="config-step-card">
                <div className="step-num">4</div>
                <div>
                  <div className="step-title">Environment Variables</div>
                  <div className="step-desc">Add into <code style={{ color: '#34d399' }}>frontend/.env</code>:</div>
                  <pre className="env-code-block">
{`VITE_AUTH0_DOMAIN=your-tenant.us.auth0.com
VITE_AUTH0_CLIENT_ID=your_client_id_here
VITE_AUTH0_AUDIENCE=http://localhost:8000`}
                  </pre>
                </div>
              </div>
            </div>

            <div className="auth-modal-footer">
              <button
                className="btn btn-primary"
                onClick={() => setShowConfigModal(false)}
                style={{ width: '100%', justifyContent: 'center' }}
              >
                Got It
              </button>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}
