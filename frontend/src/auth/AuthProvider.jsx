import React, { createContext, useContext, useState, useEffect, useCallback } from 'react';
import { setAuthTokenGetter, api } from '../api';
import { parseResetToken } from '../utils/resetLink';

const AuthContext = createContext(null);

export function useAuth() {
  const context = useContext(AuthContext);
  if (!context) {
    throw new Error('useAuth must be used within an AuthProvider');
  }
  return context;
}

const readSaved = (key) => {
  try {
    return localStorage.getItem(key) || sessionStorage.getItem(key) || null;
  } catch {
    return null;
  }
};

/** A reset token in the page address (#reset=...), taken once and removed from the address bar. */
function takeResetTokenFromUrl() {
  if (typeof window === 'undefined') return null;
  const token = parseResetToken(window.location.hash);
  if (token) window.history.replaceState(null, '', window.location.pathname + window.location.search);
  return token;
}

export function AuthProvider({ children }) {
  const [user, setUser] = useState(() => {
    try {
      const saved = readSaved('nexus_auth_user');
      return saved ? JSON.parse(saved) : null;
    } catch {
      return null;
    }
  });
  const [token, setToken] = useState(() => readSaved('nexus_auth_token'));
  const [isLoading] = useState(false);
  const [error, setError] = useState(null);
  const [config, setConfig] = useState({ googleEnabled: false, googleClientId: '', passwordResetAvailable: true, minPasswordLength: 8, loaded: false });
  // Set when the person arrived from a "reset your password" email
  const [resetToken, setResetToken] = useState(() => takeResetTokenFromUrl());

  useEffect(() => {
    setAuthTokenGetter(async () => token);
  }, [token]);

  // What sign-in options this server offers (Google needs a client id; reset needs email)
  useEffect(() => {
    let alive = true;
    api
      .getAuthConfig()
      .then((c) => alive && setConfig({ ...c, loaded: true }))
      .catch(() => alive && setConfig((prev) => ({ ...prev, loaded: true })));
    return () => {
      alive = false;
    };
  }, []);

  const saveSession = useCallback((res) => {
    if (res?.token && res?.user) {
      try {
        localStorage.setItem('nexus_auth_user', JSON.stringify(res.user));
        localStorage.setItem('nexus_auth_token', res.token);
      } catch {
        // storage blocked: the session still works until the tab closes
      }
      setUser(res.user);
      setToken(res.token);
    }
    return res;
  }, []);

  const logout = useCallback(() => {
    setUser(null);
    setToken(null);
    setError(null);
    try {
      localStorage.removeItem('nexus_auth_user');
      localStorage.removeItem('nexus_auth_token');
      sessionStorage.removeItem('nexus_auth_user');
      sessionStorage.removeItem('nexus_auth_token');
    } catch {
      // nothing to clear
    }
  }, []);

  // The API client reports a rejected session (expired, or ended by a password change)
  useEffect(() => {
    const handleAuthExpired = () => {
      logout();
      setError('Your session has ended. Please sign in again.');
    };
    window.addEventListener('auth:expired', handleAuthExpired);
    return () => window.removeEventListener('auth:expired', handleAuthExpired);
  }, [logout]);

  // Check a saved session once on load
  useEffect(() => {
    if (!readSaved('nexus_auth_token')) return;
    let alive = true;
    api
      .getAuthMe()
      .then((res) => {
        if (alive && res?.user) setUser((prev) => ({ ...(prev || {}), ...res.user }));
      })
      .catch((err) => {
        const msg = String(err.message || '');
        if (msg.includes('401') || msg.includes('Invalid authentication token') || msg.includes('session has ended') || msg.includes('expired')) logout();
      });
    return () => {
      alive = false;
    };
  }, [logout]);

  const run = async (call) => {
    setError(null);
    try {
      return saveSession(await call());
    } catch (err) {
      setError(err.message);
      throw err;
    }
  };

  const value = {
    isAuthenticated: Boolean(user && token),
    isLoading,
    user,
    error,
    setError,
    config,
    resetToken,
    clearResetToken: () => setResetToken(null),
    register: ({ name, email, password }) => run(() => api.register({ name, email, password })),
    login: ({ email, password }) => run(() => api.login({ email, password })),
    /** [idToken] is the credential Google's button returned. */
    loginWithGoogleCredential: (idToken) => run(() => api.googleLogin(idToken)),
    forgotPassword: (email) => api.forgotPassword(email),
    resetPassword: ({ token: t, newPassword }) => run(() => api.resetPassword({ token: t, newPassword })),
    logout,
    getToken: async () => token,
  };

  return <AuthContext.Provider value={value}>{children}</AuthContext.Provider>;
}
