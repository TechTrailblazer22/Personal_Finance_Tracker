import React, { createContext, useContext, useState, useEffect } from 'react';
import { setAuthTokenGetter, api } from '../api';

const AuthContext = createContext(null);

export function useAuth() {
  const context = useContext(AuthContext);
  if (!context) {
    throw new Error('useAuth must be used within an AuthProvider');
  }
  return context;
}

// Preset demo accounts for zero-config preview
const DEMO_ACCOUNTS = {
  google: {
    sub: 'google-oauth2|10928374659281726354',
    name: 'Alex Morgan',
    email: 'alex.morgan@gmail.com',
    picture: 'https://images.unsplash.com/photo-1534528741775-53994a69daeb?w=150&auto=format&fit=crop&q=80',
    provider: 'google',
    token: 'demo-token-google',
  },
  microsoft: {
    sub: 'windowslive|98765432101234567890',
    name: 'Alex Morgan',
    email: 'alex.morgan@outlook.com',
    picture: 'https://images.unsplash.com/photo-1507003211169-0a1dd7228f2d?w=150&auto=format&fit=crop&q=80',
    provider: 'microsoft',
    token: 'demo-token-microsoft',
  },
};

export function AuthProvider({ children }) {
  const [user, setUser] = useState(() => {
    try {
      const saved = localStorage.getItem('nexus_auth_user') || sessionStorage.getItem('nexus_auth_user');
      return saved ? JSON.parse(saved) : null;
    } catch {
      return null;
    }
  });

  const [token, setToken] = useState(() => {
    return localStorage.getItem('nexus_auth_token') || sessionStorage.getItem('nexus_auth_token') || null;
  });

  const [isLoading, setIsLoading] = useState(false);
  const [error, setError] = useState(null);

  // Synchronize API client token getter with current active token
  useEffect(() => {
    setAuthTokenGetter(async () => token);
  }, [token]);

  // Check URL for OAuth callbacks (Google OAuth / Auth0 redirect)
  useEffect(() => {
    if (typeof window === 'undefined') return;

    const hash = window.location.hash ? window.location.hash.substring(1) : '';
    if (hash && (hash.includes('id_token=') || hash.includes('access_token='))) {
      const params = new URLSearchParams(hash);
      const idToken = params.get('id_token') || params.get('access_token');
      if (idToken) {
        try {
          const parts = idToken.split('.');
          if (parts.length === 3) {
            const payload = JSON.parse(decodeURIComponent(escape(atob(parts[1].replace(/-/g, '+').replace(/_/g, '/')))));
            const email = payload.email || 'google.user@example.com';
            const googleUser = {
              sub: payload.sub || `google|${email}`,
              name: payload.name || payload.nickname || email.split('@')[0],
              email: email,
              picture: payload.picture || `https://api.dicebear.com/7.x/bottts/svg?seed=${encodeURIComponent(email)}`,
              provider: 'google',
            };
            setUser(googleUser);
            setToken(idToken);
            localStorage.setItem('nexus_auth_user', JSON.stringify(googleUser));
            localStorage.setItem('nexus_auth_token', idToken);
            window.history.replaceState(null, '', window.location.pathname);
          }
        } catch (e) {
          console.error('Failed to decode OAuth callback token:', e);
        }
      }
    }

    // Capture OAuth error query/hash params if any
    const searchParams = new URLSearchParams(window.location.search);
    const hashParams = new URLSearchParams(hash);
    const oauthError = searchParams.get('error_description') || hashParams.get('error_description') || searchParams.get('error');
    if (oauthError) {
      setError(decodeURIComponent(oauthError));
      window.history.replaceState(null, '', window.location.pathname);
    }
  }, []);

  // Listen for global auth:expired events from api service
  useEffect(() => {
    const handleAuthExpired = (e) => {
      logout();
      setError('Your session has expired. Please log in again.');
    };
    window.addEventListener('auth:expired', handleAuthExpired);
    return () => window.removeEventListener('auth:expired', handleAuthExpired);
  }, []);

  // If a token was loaded from storage, verify it in the background
  useEffect(() => {
    if (!token) return;

    let isMounted = true;
    api.getAuthMe()
      .then((res) => {
        if (isMounted && res?.user) {
          setUser((prev) => ({
            ...(prev || {}),
            ...res.user,
          }));
        }
      })
      .catch((err) => {
        console.warn('Session verification notice:', err.message);
        // If server says unauthorized or invalid token, clean up
        const msg = String(err.message || '');
        if (
          msg.includes('401') ||
          msg.includes('expired') ||
          msg.includes('Signature') ||
          msg.includes('Invalid') ||
          msg.includes('token')
        ) {
          logout();
        }
      });

    return () => {
      isMounted = false;
    };
  }, [token]);


  /**
   * Register a new user account with Name, Email, and Password.
   */
  const register = async ({ name, email, password }) => {
    setError(null);
    try {
      const res = await api.register({ name, email, password });
      if (res?.token && res?.user) {
        setUser(res.user);
        setToken(res.token);
        localStorage.setItem('nexus_auth_user', JSON.stringify(res.user));
        localStorage.setItem('nexus_auth_token', res.token);
      }
      return res;
    } catch (err) {
      setError(err.message);
      throw err;
    }
  };

  /**
   * Log in with existing Email and Password.
   */
  const login = async ({ email, password }) => {
    setError(null);
    try {
      const res = await api.login({ email, password });
      if (res?.token && res?.user) {
        setUser(res.user);
        setToken(res.token);
        localStorage.setItem('nexus_auth_user', JSON.stringify(res.user));
        localStorage.setItem('nexus_auth_token', res.token);
      }
      return res;
    } catch (err) {
      setError(err.message);
      throw err;
    }
  };

  /**
   * Login with Google (Cloud OAuth with Sandbox fallback)
   */
  const loginWithGoogle = () => {
    setError(null);
    const domain = import.meta.env.VITE_AUTH0_DOMAIN || 'dev-tpvqv1smr5acmli1.us.auth0.com';
    const clientId = import.meta.env.VITE_AUTH0_CLIENT_ID || 'rxa0dhIV3PrURcrDhQHamDBAe9qoTzF4';

    if (domain && clientId && !domain.includes('your-tenant') && !domain.includes('placeholder')) {
      const redirectUri = encodeURIComponent(window.location.origin);
      const authUrl = `https://${domain}/authorize?client_id=${clientId}&response_type=token%20id_token&redirect_uri=${redirectUri}&scope=openid%20profile%20email&connection=google-oauth2&nonce=${Date.now()}`;
      window.location.href = authUrl;
    } else {
      loginWithDemo('google');
    }
  };

  const signUpWithGoogle = loginWithGoogle;

  /**
   * Demo one-click access
   */
  const loginWithDemo = (type = 'google') => {
    const demo = DEMO_ACCOUNTS[type] || DEMO_ACCOUNTS.google;
    setUser(demo);
    setToken(demo.token);
    localStorage.setItem('nexus_auth_user', JSON.stringify(demo));
    localStorage.setItem('nexus_auth_token', demo.token);
  };

  const logout = () => {
    setUser(null);
    setToken(null);
    setError(null);
    localStorage.removeItem('nexus_auth_user');
    localStorage.removeItem('nexus_auth_token');
    sessionStorage.removeItem('nexus_auth_user');
    sessionStorage.removeItem('nexus_auth_token');
  };

  const value = {
    isAuthenticated: Boolean(user && token),
    isLoading,
    user,
    error,
    setError,
    register,
    login,
    loginWithGoogle,
    signUpWithGoogle,
    loginWithDemo,
    logout,
    getToken: async () => token,
    isAuth0Configured: true,
    authConfig: {
      domain: import.meta.env.VITE_AUTH0_DOMAIN || 'dev-tpvqv1smr5acmli1.us.auth0.com',
      clientId: import.meta.env.VITE_AUTH0_CLIENT_ID || 'rxa0dhIV3PrURcrDhQHamDBAe9qoTzF4',
      isConfigured: true,
    },
  };

  return <AuthContext.Provider value={value}>{children}</AuthContext.Provider>;
}
