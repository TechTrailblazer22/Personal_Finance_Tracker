/**
 * Nexus Finance - Centralized API Service Layer
 * Connects React frontend with the FastAPI backend.
 * Automatically injects Bearer JWT authentication tokens into all API requests.
 */

function resolveBaseUrl() {
  let host = import.meta.env.VITE_API_BASE_URL ? import.meta.env.VITE_API_BASE_URL.trim() : '';

  // If Render internal hostname was injected, map to the public HTTPS domain
  if (host === 'aditya-finance-backend' || host.startsWith('aditya-finance-backend:') || host === 'aditya-finance-backend.onrender.com') {
    host = 'https://aditya-finance-backend.onrender.com';
  } else if (host && !host.startsWith('http://') && !host.startsWith('https://') && !host.startsWith('/')) {
    host = `https://${host}`;
  }

  // If running in browser on Render frontend, default to backend URL
  if (!host && typeof window !== 'undefined' && window.location.hostname.includes('onrender.com')) {
    host = 'https://aditya-finance-backend.onrender.com';
  }

  const cleanHost = host ? host.replace(/\/+$/, '') : '';
  return cleanHost ? (cleanHost.endsWith('/api') ? cleanHost : `${cleanHost}/api`) : '/api';
}

export const BASE_URL = resolveBaseUrl();

let tokenGetter = null;

export function getActiveToken() {
  if (typeof window === 'undefined') return null;
  return localStorage.getItem('nexus_auth_token') || sessionStorage.getItem('nexus_auth_token') || null;
}

export function setAuthTokenGetter(getter) {
  tokenGetter = getter;
}

async function authFetch(url, options = {}) {
  const headers = { ...(options.headers || {}) };

  let token = null;
  if (tokenGetter) {
    try {
      token = await tokenGetter();
    } catch (err) {
      console.warn('Could not acquire auth token for request:', err);
    }
  }

  // Direct localStorage fallback to prevent tokenGetter race condition
  if (!token) {
    token = getActiveToken();
  }

  if (token) {
    headers['Authorization'] = `Bearer ${token}`;
  }

  return fetch(url, { ...options, headers });
}

async function handleResponse(response) {
  if (!response.ok) {
    const errorData = await response.json().catch(() => ({}));
    // FastAPI sends validation problems as a list of { msg }; show them as text
    const detail = Array.isArray(errorData.detail) ? errorData.detail.map((d) => d?.msg).filter(Boolean).join('; ') : errorData.detail;
    const message = detail || `Request failed with status ${response.status}`;

    // Auto-clear expired or invalid session token on 401 Unauthorized
    // ONLY for authenticated user sessions, NOT during login/register/config attempts
    if (response.status === 401) {
      if (typeof window !== 'undefined') {
        const isAuthAttempt = response.url && (
          response.url.includes('/auth/login') ||
          response.url.includes('/auth/register') ||
          response.url.includes('/auth/google') ||
          response.url.includes('/auth/forgot-password') ||
          response.url.includes('/auth/reset-password') ||
          response.url.includes('/auth/config')
        );
        if (!isAuthAttempt) {
          const hadToken = getActiveToken();
          if (hadToken && (message.includes('expired') || message.includes('Signature') || message.includes('Invalid authentication token') || message.includes('session has ended'))) {
            localStorage.removeItem('nexus_auth_token');
            localStorage.removeItem('nexus_auth_user');
            sessionStorage.removeItem('nexus_auth_token');
            sessionStorage.removeItem('nexus_auth_user');
            window.dispatchEvent(new CustomEvent('auth:expired', { detail: message }));
          }
        }
      }
    }

    throw new Error(message);
  }
  return response.json();
}

export const api = {

  // Authentication & Configuration
  async register({ name, email, password }) {
    const res = await fetch(`${BASE_URL}/auth/register`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ name, email, password }),
    });
    return handleResponse(res);
  },

  async login({ email, password }) {
    const res = await fetch(`${BASE_URL}/auth/login`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ email, password }),
    });
    return handleResponse(res);
  },

  async googleLogin(idToken) {
    const res = await fetch(`${BASE_URL}/auth/google`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ id_token: idToken }),
    });
    return handleResponse(res);
  },

  async forgotPassword(email) {
    const res = await fetch(`${BASE_URL}/auth/forgot-password`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ email }),
    });
    return handleResponse(res);
  },

  async resetPassword({ token, newPassword }) {
    const res = await fetch(`${BASE_URL}/auth/reset-password`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ token, new_password: newPassword }),
    });
    return handleResponse(res);
  },

  async getAuthConfig() {
    const res = await fetch(`${BASE_URL}/auth/config`);
    return handleResponse(res);
  },

  async getAuthMe() {
    const res = await authFetch(`${BASE_URL}/auth/me`);
    return handleResponse(res);
  },

  // System & Health
  async getHealth() {
    const res = await authFetch(`${BASE_URL}/health`);
    return handleResponse(res);
  },

  async getListenerHealth() {
    const res = await authFetch(`${BASE_URL}/listener/health`);
    return handleResponse(res);
  },

  // Home dashboard: every KPI computed on the server so the website and the app agree
  async getDashboard() {
    const res = await authFetch(`${BASE_URL}/dashboard`);
    return handleResponse(res);
  },

  // Pulls anything new from the connected source (Gmail, if connected) before a search lists results.
  // Resolves with { status: 'synced' | 'skipped' | 'unavailable', ... }; a real failure rejects.
  async syncTransactions() {
    const res = await authFetch(`${BASE_URL}/sync/transactions`, { method: 'POST' });
    return handleResponse(res);
  },

  // Analytics Overview
  async getOverview() {
    const res = await authFetch(`${BASE_URL}/analytics/overview`);
    return handleResponse(res);
  },

  // Channel Breakdown (Gmail vs Mobile Push, Monthly & Weekly)
  async getChannelAnalytics() {
    const res = await authFetch(`${BASE_URL}/analytics/channels`);
    return handleResponse(res);
  },

  // Transactions
  async getTransactions(params = {}) {
    const searchParams = new URLSearchParams();
    if (params.q) searchParams.set('q', params.q);
    if (params.category && params.category !== 'All') searchParams.set('category', params.category);
    if (params.type && params.type !== 'All') searchParams.set('type', params.type);
    if (params.source && params.source !== 'All') searchParams.set('source', params.source);
    if (params.month && params.month !== 'All') searchParams.set('month', params.month);
    if (params.week && params.week !== 'All') searchParams.set('week', params.week);
    if (params.payee) searchParams.set('payee', params.payee);
    if (params.merchant) searchParams.set('merchant', params.merchant);
    if (params.min_amount !== undefined && params.min_amount !== '') searchParams.set('min_amount', params.min_amount);
    if (params.max_amount !== undefined && params.max_amount !== '') searchParams.set('max_amount', params.max_amount);
    if (params.account) searchParams.set('account', params.account);
    if (params.start_date) searchParams.set('start_date', params.start_date);
    if (params.end_date) searchParams.set('end_date', params.end_date);
    if (params.limit) searchParams.set('limit', params.limit);
    if (params.offset) searchParams.set('offset', params.offset);

    const queryStr = searchParams.toString();
    const url = queryStr ? `${BASE_URL}/transactions?${queryStr}` : `${BASE_URL}/transactions`;
    const res = await authFetch(url);
    return handleResponse(res);
  },

  // Payee search for the dropdown: distinct names with counts and totals
  async getPayees({ q = '', limit = 15 } = {}) {
    const searchParams = new URLSearchParams();
    if (q) searchParams.set('q', q);
    searchParams.set('limit', limit);
    const res = await authFetch(`${BASE_URL}/payees?${searchParams.toString()}`);
    return handleResponse(res);
  },

  async updateCategory(txnId, category) {
    const res = await authFetch(`${BASE_URL}/transactions/${txnId}/category`, {
      method: 'PUT',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ category }),
    });
    return handleResponse(res);
  },

  // Subscriptions
  async getSubscriptions() {
    const res = await authFetch(`${BASE_URL}/subscriptions`);
    return handleResponse(res);
  },

  // Bills
  async getBills() {
    const res = await authFetch(`${BASE_URL}/bills`);
    return handleResponse(res);
  },

  async payBill(billId) {
    const res = await authFetch(`${BASE_URL}/bills/${billId}/pay`, {
      method: 'PUT',
    });
    return handleResponse(res);
  },

  // Investments
  async getInvestments() {
    const res = await authFetch(`${BASE_URL}/investments`);
    return handleResponse(res);
  },

  // Insights & Anomaly Detection
  async getInsights() {
    const res = await authFetch(`${BASE_URL}/insights`);
    return handleResponse(res);
  },

  // Gmail Pipeline Sync
  async syncGmail() {
    const res = await authFetch(`${BASE_URL}/sync/gmail`, {
      method: 'POST',
    });
    return handleResponse(res);
  },

  // Seed Initial Demo Transactions for Account
  async seedDemoData() {
    const res = await authFetch(`${BASE_URL}/demo/seed`, {
      method: 'POST',
    });
    return handleResponse(res);
  },

  // Ask AI Chat Assistant
  async sendChatMessage(query) {
    const res = await authFetch(`${BASE_URL}/chat`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ query }),
    });
    return handleResponse(res);
  },

  // Send Test Alert to phone
  async triggerTestAlert(token) {
    const headers = {};
    if (token) headers['Authorization'] = `Bearer ${token}`;
    const res = await authFetch(`${BASE_URL}/alerts/test`, {
      method: 'POST',
      headers,
    });
    return handleResponse(res);
  },

  // Bank Statement Upload & Template (Phase 4)
  async uploadStatement(formData) {
    const res = await authFetch(`${BASE_URL}/statements/upload`, {
      method: 'POST',
      body: formData,
    });
    return handleResponse(res);
  },

  getStatementTemplateUrl() {
    return `${BASE_URL}/statements/template`;
  },

  // Spending Timeline: week/month/year aggregated analytics
  async getSpendingTimeline() {
    const res = await authFetch(`${BASE_URL}/analytics/spending`);
    return handleResponse(res);
  },

  // Delete a wrongly imported row and block look-alike SMS from being imported again
  async markNotTransaction(txnId) {
    const res = await authFetch(`${BASE_URL}/transactions/${txnId}/not-a-transaction`, {
      method: 'POST',
    });
    return handleResponse(res);
  },

  // Remove all of the user's SMS-imported rows so a fresh import can run with the current rules
  async clearSmsImports() {
    const res = await authFetch(`${BASE_URL}/transactions/imported/sms`, {
      method: 'DELETE',
    });
    return handleResponse(res);
  },

  // Ask the phone app to check its messages for a period (the app picks the request up while it runs)
  async requestPhoneSync({ start_date, end_date } = {}) {
    const res = await authFetch(`${BASE_URL}/phone/sync-requests`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ start_date: start_date || null, end_date: end_date || null }),
    });
    return handleResponse(res);
  },

  async getPhoneSyncRequest(id) {
    const res = await authFetch(`${BASE_URL}/phone/sync-requests/${id}`);
    return handleResponse(res);
  },

  // Preferences that change how the numbers are counted (e.g. credit cards at purchase or at bill payment)
  async getSettings() {
    const res = await authFetch(`${BASE_URL}/settings`);
    return handleResponse(res);
  },

  async updateSettings(settings) {
    const res = await authFetch(`${BASE_URL}/settings`, {
      method: 'PUT',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(settings),
    });
    return handleResponse(res);
  },

  // Say whether a transaction was made on a credit card (when the app could not tell by itself)
  async setTransactionCard(txnId, isCard) {
    const res = await authFetch(`${BASE_URL}/transactions/${txnId}/card`, {
      method: 'PUT',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ is_card: isCard }),
    });
    return handleResponse(res);
  },

  // Set or change the password used to sign in to the mobile app
  async setAppPassword({ newPassword, currentPassword }) {
    const res = await authFetch(`${BASE_URL}/auth/password`, {
      method: 'PUT',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ new_password: newPassword, current_password: currentPassword }),
    });
    return handleResponse(res);
  },

  // Manual transaction entry
  async addManualTransaction(data) {
    const res = await authFetch(`${BASE_URL}/transactions/manual`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(data),
    });
    return handleResponse(res);
  },
};
