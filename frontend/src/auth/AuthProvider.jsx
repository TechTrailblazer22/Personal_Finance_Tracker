import React, { createContext, useContext, useState, useEffect } from 'react';
import { Auth0Provider, useAuth0 } from '@auth0/auth0-react';
import { setAuthTokenGetter, api } from '../api';

const AuthContext = createContext(null);

export function useAuth() {
  const context = useContext(AuthContext);
  if (!context) {
    throw new Error('useAuth must be used within an AuthProvider');
  }
  return context;
}

// Preset demo accounts for zero-config evaluation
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

/**
 * Inner component active when real Auth0 tenant is configured.
 */
function RealAuth0Consumer({ children, authConfig }) {
  const {
    isAuthenticated,
    isLoading,
    user,
    error,
    loginWithRedirect,
    logout: auth0Logout,
    getAccessTokenSilently,
    getIdTokenClaims,
  } = useAuth0();

  useEffect(() => {
    if (error) {
      console.error('Auth0 Authentication Error:', error);
    }
  }, [error]);

  const getAuthToken = async () => {
    // 1. If an explicit custom API audience is configured, attempt access token first
    if (authConfig?.audience) {
      try {
        const accessToken = await getAccessTokenSilently();
        // Verify it is a valid 3-part base64url JWT
        if (accessToken && typeof accessToken === 'string' && accessToken.split('.').length === 3) {
          return accessToken;
        }
      } catch (err) {
        console.warn('Could not get access token for audience, falling back to ID token:', err);
      }
    }

    // 2. Fetch the standard RS256 OIDC ID Token from claims
    // The ID Token is always a signed 3-part RS256 JWT containing sub, email, name, picture
    try {
      const claims = await getIdTokenClaims();
      if (claims?.__raw) {
        return claims.__raw;
      }
    } catch (err) {
      console.warn('Error retrieving ID token claims:', err);
    }

    // 3. Fallback: try access token if it's a valid 3-part JWT
    try {
      const accessToken = await getAccessTokenSilently();
      if (accessToken && typeof accessToken === 'string' && accessToken.split('.').length === 3) {
        return accessToken;
      }
    } catch {
      // ignore
    }

    return null;
  };

  useEffect(() => {
    setAuthTokenGetter(async () => {
      if (isAuthenticated) {
        return await getAuthToken();
      }
      return null;
    });
  }, [isAuthenticated, getAccessTokenSilently, getIdTokenClaims, authConfig?.audience]);

  const loginWithGoogle = () => {
    return loginWithRedirect({
      authorizationParams: {
        connection: 'google-oauth2',
        redirect_uri: window.location.origin,
      },
    });
  };

  const signUpWithGoogle = () => {
    return loginWithRedirect({
      authorizationParams: {
        connection: 'google-oauth2',
        screen_hint: 'signup',
        redirect_uri: window.location.origin,
      },
    });
  };


  const loginWithEmail = ({ email } = {}) => {
    const params = {
      connection: 'Username-Password-Authentication',
      redirect_uri: window.location.origin,
    };
    if (email) {
      params.login_hint = email;
    }
    return loginWithRedirect({
      authorizationParams: params,
    });
  };

  const signUpWithEmail = ({ email } = {}) => {
    const params = {
      connection: 'Username-Password-Authentication',
      screen_hint: 'signup',
      redirect_uri: window.location.origin,
    };
    if (email) {
      params.login_hint = email;
    }
    return loginWithRedirect({
      authorizationParams: params,
    });
  };

  const logout = () => {
    auth0Logout({
      logoutParams: {
        returnTo: window.location.origin,
      },
    });
  };

  const normalizedUser = user
    ? {
        sub: user.sub,
        name: user.name || user.nickname || user.email || 'User',
        email: user.email,
        picture: user.picture,
        provider: user.sub?.startsWith('google') ? 'google' : user.sub?.startsWith('windowslive') ? 'microsoft' : 'auth0',
      }
    : null;

  const value = {
    isAuthenticated: Boolean(isAuthenticated),
    isLoading,
    user: normalizedUser,
    error,
    loginWithGoogle,
    signUpWithGoogle,
    loginWithEmail,
    signUpWithEmail,
    loginWithRedirect,
    logout,
    getToken: getAuthToken,
    isAuth0Configured: true,
    authConfig,
  };

  return <AuthContext.Provider value={value}>{children}</AuthContext.Provider>;
}

/**
 * Demo fallback auth provider for zero-configuration testing.
 */
function DemoAuthProvider({ children, authConfig }) {
  const [user, setUser] = useState(() => {
    const saved = sessionStorage.getItem('nexus_auth_user');
    return saved ? JSON.parse(saved) : null;
  });
  const [token, setToken] = useState(() => {
    return sessionStorage.getItem('nexus_auth_token') || null;
  });

  useEffect(() => {
    setAuthTokenGetter(async () => token);
  }, [token]);

  const loginWithGoogle = () => {
    const demo = DEMO_ACCOUNTS.google;
    setUser(demo);
    setToken(demo.token);
    sessionStorage.setItem('nexus_auth_user', JSON.stringify(demo));
    sessionStorage.setItem('nexus_auth_token', demo.token);
  };

  const signUpWithGoogle = () => {
    const demo = {
      ...DEMO_ACCOUNTS.google,
      isNew: true,
    };
    setUser(demo);
    setToken(demo.token);
    sessionStorage.setItem('nexus_auth_user', JSON.stringify(demo));
    sessionStorage.setItem('nexus_auth_token', demo.token);
  };


  const loginWithEmail = ({ email } = {}) => {
    const emailAddr = email || 'alex.morgan@nexusfinance.local';
    const demo = {
      sub: `auth0|demo_user_${Date.now()}`,
      name: emailAddr.split('@')[0],
      email: emailAddr,
      picture: `https://api.dicebear.com/7.x/bottts/svg?seed=${encodeURIComponent(emailAddr)}`,
      provider: 'email',
      token: 'demo-token-email',
    };
    setUser(demo);
    setToken(demo.token);
    sessionStorage.setItem('nexus_auth_user', JSON.stringify(demo));
    sessionStorage.setItem('nexus_auth_token', demo.token);
  };

  const signUpWithEmail = ({ email } = {}) => {
    const emailAddr = email || 'alex.morgan@nexusfinance.local';
    const demo = {
      sub: `auth0|demo_user_${Date.now()}`,
      name: emailAddr.split('@')[0],
      email: emailAddr,
      picture: `https://api.dicebear.com/7.x/bottts/svg?seed=${encodeURIComponent(emailAddr)}`,
      provider: 'email',
      token: 'demo-token-email',
      isNew: true,
    };
    setUser(demo);
    setToken(demo.token);
    sessionStorage.setItem('nexus_auth_user', JSON.stringify(demo));
    sessionStorage.setItem('nexus_auth_token', demo.token);
  };

  const logout = () => {
    setUser(null);
    setToken(null);
    sessionStorage.removeItem('nexus_auth_user');
    sessionStorage.removeItem('nexus_auth_token');
  };

  const value = {
    isAuthenticated: Boolean(user),
    isLoading: false,
    user,
    error: null,
    loginWithGoogle,
    signUpWithGoogle,
    loginWithEmail,
    signUpWithEmail,
    loginWithRedirect: loginWithGoogle,
    logout,
    getToken: async () => token,
    isAuth0Configured: false,
    authConfig,
  };

  return <AuthContext.Provider value={value}>{children}</AuthContext.Provider>;
}

/**
 * Root AuthProvider that dynamically mounts either live Auth0 or the Demo Provider.
 */
export function AuthProvider({ children }) {
  const envDomain = import.meta.env.VITE_AUTH0_DOMAIN || '';
  const envClientId = import.meta.env.VITE_AUTH0_CLIENT_ID || '';
  const envAudience = import.meta.env.VITE_AUTH0_AUDIENCE || '';

  const [backendConfig, setBackendConfig] = useState(null);
  const [isChecking, setIsChecking] = useState(true);

  useEffect(() => {
    let isMounted = true;
    api
      .getAuthConfig()
      .then((cfg) => {
        if (isMounted) setBackendConfig(cfg);
      })
      .catch((err) => {
        console.warn('Could not fetch auth config from backend:', err);
      })
      .finally(() => {
        if (isMounted) setIsChecking(false);
      });

    return () => {
      isMounted = false;
    };
  }, []);

  const activeDomain = envDomain && !envDomain.includes('your-tenant') ? envDomain : backendConfig?.domain;
  const activeClientId = envClientId && !envClientId.includes('xxxx') ? envClientId : backendConfig?.clientId;
  const activeAudience = envAudience && !envAudience.includes('placeholder') ? envAudience : '';

  const isLiveConfigured = Boolean(
    activeDomain &&
    activeClientId &&
    !activeDomain.includes('your-tenant') &&
    !activeDomain.includes('placeholder')
  );

  const authConfig = {
    domain: activeDomain,
    clientId: activeClientId,
    audience: activeAudience,
    isConfigured: isLiveConfigured,
  };

  if (isChecking) {
    return (
      <div style={{ display: 'flex', height: '100vh', alignItems: 'center', justifyContent: 'center', background: '#0a0d14', color: '#94a3b8' }}>
        <div style={{ display: 'flex', flexDirection: 'column', alignItems: 'center', gap: '16px' }}>
          <div style={{ width: '36px', height: '36px', border: '3px solid rgba(99,102,241,0.2)', borderTopColor: '#6366f1', borderRadius: '50%', animation: 'spin 1s linear infinite' }}></div>
          <div style={{ fontSize: '0.9rem', letterSpacing: '0.05em', textTransform: 'uppercase' }}>Initializing Security Vault...</div>
        </div>
      </div>
    );
  }

  if (isLiveConfigured) {
    // Only pass audience if non-empty
    const authParams = {
      redirect_uri: window.location.origin,
      scope: 'openid profile email',
    };
    if (activeAudience) {
      authParams.audience = activeAudience;
    }

    return (
      <Auth0Provider
        domain={activeDomain}
        clientId={activeClientId}
        authorizationParams={authParams}
      >
        <RealAuth0Consumer authConfig={authConfig}>{children}</RealAuth0Consumer>
      </Auth0Provider>
    );
  }

  return <DemoAuthProvider authConfig={authConfig}>{children}</DemoAuthProvider>;
}
