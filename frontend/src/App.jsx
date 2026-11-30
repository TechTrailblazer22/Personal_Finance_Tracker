import React, { useState, useEffect, useRef } from 'react';
import { CheckCircle2, AlertCircle, Info, X } from 'lucide-react';
import './index.css';
import './App.css';

// Authentication Provider & Hooks
import { AuthProvider, useAuth } from './auth/AuthProvider';
import LoginPage from './pages/LoginPage';
import UserProfileModal from './components/UserProfileModal';

// Components
import Sidebar from './components/Sidebar';
import TopHeader from './components/TopHeader';
import OnboardingBanner from './components/OnboardingBanner';
import AddTransactionModal from './components/AddTransactionModal';
import ServerResetBanner from './components/ServerResetBanner';

// Pages
import Overview from './pages/Overview';
import Transactions from './pages/Transactions';
import ChannelBreakdown from './pages/ChannelBreakdown';
import Subscriptions from './pages/Subscriptions';
import Bills from './pages/Bills';
import Investments from './pages/Investments';
import AiInsights from './pages/AiInsights';
import AiChat from './pages/AiChat';
import SpendingTimeline from './pages/SpendingTimeline';
import PayeeExplorer from './pages/PayeeExplorer';

// API Client
import { api } from './api';
import { createLatestGate } from './utils/latestRequest';
import { snapshotOf, compareSnapshots } from './utils/dataVersion';
import {
  compareServerInstance,
  loadSavedInstance,
  saveInstance,
  rememberResetNotice,
  hasResetNotice,
  clearResetNotice,
} from './utils/serverReset';

const localDay = () => {
  const d = new Date();
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
};

function DashboardContent() {
  const { isAuthenticated, isLoading, user } = useAuth();
  const [activePage, setActivePage] = useState('overview');
  const [dashboard, setDashboard] = useState(null);
  const [dashboardLoading, setDashboardLoading] = useState(true);
  const [dashboardError, setDashboardError] = useState('');
  const [listenerHealth, setListenerHealth] = useState(null);
  const [systemStats, setSystemStats] = useState(null);
  const [isSyncing, setIsSyncing] = useState(false);
  const [isRefreshing, setIsRefreshing] = useState(false);
  const [toasts, setToasts] = useState([]);
  const [isProfileModalOpen, setIsProfileModalOpen] = useState(false);
  const [refreshKey, setRefreshKey] = useState(0);
  const [showAddModal, setShowAddModal] = useState(false);
  const [requestedPayee, setRequestedPayee] = useState(null);
  const [serverReset, setServerReset] = useState(() => hasResetNotice());
  // What the last health report said (data version + transaction count), to tell when the open page is stale
  const snapshotRef = useRef(null);
  const dashboardGate = useRef(createLatestGate());
  const dashboardDayRef = useRef(null);

  const showToast = (message, type = 'info') => {
    const id = Date.now() + Math.random().toString(36).substr(2, 4);
    setToasts((prev) => [...prev, { id, message, type }]);

    setTimeout(() => {
      setToasts((prev) => prev.filter((t) => t.id !== id));
    }, 4500);
  };

  const dismissToast = (id) => {
    setToasts((prev) => prev.filter((t) => t.id !== id));
  };

  const loadGlobalData = async (silent = false, forceDashboard = false) => {
    if (!isAuthenticated) return;
    try {
      if (!silent) setIsRefreshing(true);
      // The cheap health probe runs on every poll; the dashboard aggregate is only refetched on
      // explicit/first loads or when something the site lists actually changed on the server (a new
      // transaction, or a bill / investment the phone brought in).
      const health = await api.getHealth().catch((err) => {
        console.warn('Health fetch notice:', err.message);
        return null;
      });
      const next = health?.stats ? snapshotOf(health) : null;
      const { changed, added } = compareSnapshots(snapshotRef.current, next);
      const firstReport = snapshotRef.current === null;
      // The day rolling over changes what "this month" and "today" mean even if nothing new arrived
      const dayChanged = dashboardDayRef.current !== null && dashboardDayRef.current !== localDay();
      const needDashboard = !silent || forceDashboard || changed || dayChanged || firstReport;
      if (next) snapshotRef.current = next;

      // A different database id than last visit: the server lost its data (free hosting wipes its disk)
      if (health?.instance_id) {
        const verdict = compareServerInstance(loadSavedInstance(), health.instance_id);
        saveInstance(health.instance_id);
        if (verdict === 'reset') {
          rememberResetNotice();
          setServerReset(true);
          localStorage.removeItem(`nexus_last_known_txns:${user?.sub || ''}`);
        }
      }

      if (needDashboard) {
        const requestId = dashboardGate.current.begin();
        if (!silent) setDashboardLoading(true);
        try {
          const fresh = await api.getDashboard();
          if (dashboardGate.current.isLatest(requestId)) {
            setDashboard(fresh);
            dashboardDayRef.current = localDay();
            setDashboardError('');
          }
        } catch (err) {
          console.warn('Dashboard fetch notice:', err.message);
          if (dashboardGate.current.isLatest(requestId)) setDashboardError(err.message || 'The server could not be reached.');
        } finally {
          if (dashboardGate.current.isLatest(requestId)) setDashboardLoading(false);
        }
      }

      if (health && health.stats) {
        setListenerHealth(health.listener);
        const currentCount = health.stats.transactions || 0;
        const countKey = `nexus_last_known_txns:${user?.sub || ''}`;

        if (!firstReport) {
          // Any change (imports, removals, bills, clears) refreshes the open page; only additions get a toast
          if (added > 0) {
            showToast(`⚡ ${added > 1 ? `${added} new transactions` : 'New transaction'} received from your phone!`, 'success');
          }
          if (changed) setRefreshKey((k) => k + 1);
        } else {
          // First load when reopening the browser or returning to PC
          const storedCountStr = localStorage.getItem(countKey);
          if (storedCountStr !== null) {
            const diff = currentCount - parseInt(storedCountStr, 10);
            if (diff > 0) {
              showToast(`🔔 ${diff} new transaction${diff > 1 ? 's' : ''} arrived from your phone while you were away!`, 'success');
            }
          }
        }
        localStorage.setItem(countKey, currentCount.toString());
        setSystemStats(health.stats);
      }
    } catch (err) {
      console.error('Error fetching global data:', err);
    } finally {
      if (!silent) setIsRefreshing(false);
    }
  };

  useEffect(() => {
    if (isAuthenticated) {
      loadGlobalData();
      // Poll gently, and not at all while the tab is in the background
      const interval = setInterval(() => {
        if (!document.hidden) loadGlobalData(true);
      }, 10000);
      const onVisible = () => {
        if (!document.hidden) loadGlobalData(true);
      };
      document.addEventListener('visibilitychange', onVisible);
      return () => {
        clearInterval(interval);
        document.removeEventListener('visibilitychange', onVisible);
        // Signing out (or in as someone else) starts from a clean slate: nothing of the last account is compared
        snapshotRef.current = null;
        dashboardDayRef.current = null;
      };
    }
  }, [isAuthenticated]);

  // Home brings in new transactions by itself once per sign-in, so its figures never wait for the
  // Transactions page to be opened. (The server throttles this and reports "unavailable" quietly when
  // there is no connected source for the account.)
  useEffect(() => {
    if (!isAuthenticated) return;
    let cancelled = false;
    api
      .syncTransactions()
      .then((res) => {
        if (!cancelled && Number(res?.new_records_count) > 0) loadGlobalData(true, true);
      })
      .catch((err) => console.warn('Background sync notice:', err.message));
    return () => {
      cancelled = true;
    };
  }, [isAuthenticated]);

  // Coming back to Home shows fresh numbers (e.g. after a category was changed or rows were imported)
  useEffect(() => {
    if (isAuthenticated && activePage === 'overview' && snapshotRef.current !== null) {
      loadGlobalData(true, true);
    }
  }, [activePage]);

  const handleSyncGmail = async () => {
    try {
      setIsSyncing(true);
      showToast('Connecting to Gmail & parsing financial alerts...', 'info');
      const res = await api.syncGmail();
      showToast(res.message || 'Gmail sync complete!', 'success');
      loadGlobalData();
    } catch (err) {
      showToast(`Gmail sync error: ${err.message}`, 'error');
    } finally {
      setIsSyncing(false);
    }
  };

  const getPageMeta = () => {
    switch (activePage) {
      case 'overview':
        return {
          title: 'Home',
          subtitle: 'Where you stand this month and this year: cash flow, investments, spending and what is coming up',
        };
      case 'transactions':
        return {
          title: 'Transactions',
          subtitle: 'Search, import and review every transaction, with totals for exactly what you searched',
        };
      case 'payees':
        return {
          title: 'Payees',
          subtitle: 'Search a payee, then see every transaction with them and the total credit, debit and net for any month or duration',
        };
      case 'channels':
        return {
          title: 'Channel Breakdown',
          subtitle: 'Monthly and weekly records of Gmail, SMS and mobile push notifications, each counted separately',
        };
      case 'spending':
        return {
          title: 'Spending Timeline',
          subtitle: 'All-time spend breakdown by week, month, and year with bar chart visualization',
        };
      case 'add-transaction':
        return {
          title: 'Add Transaction',
          subtitle: 'Manually record a cash purchase, ATM withdrawal, or any untracked transaction',
        };
      case 'subscriptions':
        return {
          title: 'Recurring Subscriptions',
          subtitle: 'Track recurring charges, billing cycles, and detect stealth price hikes',
        };
      case 'bills':
        return {
          title: 'Bills & Due Dates',
          subtitle: 'Upcoming statement payment reminders, overdue alerts, and one-click payment logging',
        };
      case 'investments':
        return {
          title: 'Investment Portfolio',
          subtitle: 'Mutual fund SIPs, lump-sum investments, and broker statements',
        };
      case 'insights':
        return {
          title: 'AI Anomaly Insights',
          subtitle: '3-Month rolling spend comparison and automated plain-language weekly brief',
        };
      case 'chat':
        return {
          title: 'Ask AI Financial Assistant',
          subtitle: 'Natural language interface executing read-only SQLite queries over your personal finances',
        };
      default:
        return { title: 'Nexus Finance', subtitle: 'Personal Finance Intelligence' };
    }
  };

  if (isLoading) {
    return (
      <div style={{ display: 'flex', height: '100vh', width: '100vw', alignItems: 'center', justifyContent: 'center', background: '#090d16', color: '#94a3b8' }}>
        <div style={{ display: 'flex', flexDirection: 'column', alignItems: 'center', gap: '16px' }}>
          <div style={{ width: '40px', height: '40px', border: '3px solid rgba(99,102,241,0.2)', borderTopColor: '#6366f1', borderRadius: '50%', animation: 'spin 1s linear infinite' }}></div>
          <div style={{ fontSize: '0.86rem', letterSpacing: '0.06em', textTransform: 'uppercase', color: '#cbd5e1' }}>Authenticating Session...</div>
        </div>
      </div>
    );
  }

  // Not authenticated: Show Login Screen
  if (!isAuthenticated) {
    return <LoginPage />;
  }

  const pageMeta = getPageMeta();

  return (
    <div className="app-container">
      {/* Sidebar Navigation */}
      <Sidebar
        activePage={activePage}
        setActivePage={setActivePage}
        listenerHealth={listenerHealth}
        onSyncGmail={handleSyncGmail}
        isSyncing={isSyncing}
        stats={systemStats}
        onOpenProfile={() => setIsProfileModalOpen(true)}
      />

      {/* Main Content Area */}
      <div className="main-wrapper">
        <TopHeader
          title={pageMeta.title}
          subtitle={pageMeta.subtitle}
          onRefresh={loadGlobalData}
          isRefreshing={isRefreshing}
          onOpenProfile={() => setIsProfileModalOpen(true)}
        />

        {serverReset && (
          <ServerResetBanner
            onDismiss={() => {
              clearResetNotice();
              setServerReset(false);
            }}
          />
        )}

        {/* Global Onboarding Banner if zero/low transactions */}
        <div style={{ padding: '0 32px' }}>
          <OnboardingBanner
            onSyncGmail={handleSyncGmail}
            isSyncing={isSyncing}
            onNavigate={setActivePage}
            transactionCount={systemStats?.transactions || 0}
            onRefresh={loadGlobalData}
          />
        </div>

        {/* Page Views with transition */}
        <div key={activePage} className="page-transition-wrapper">
          {activePage === 'overview' && (
            <Overview
              dashboard={dashboard}
              loading={dashboardLoading}
              error={dashboardError}
              onRetry={() => loadGlobalData()}
              onNavigate={setActivePage}
            />
          )}
          {activePage === 'transactions' && (
            <Transactions
              onShowToast={showToast}
              refreshKey={refreshKey}
              onSyncGmail={handleSyncGmail}
              onSynced={() => {
                // New transactions arrived: the Home numbers must agree with the list
                loadGlobalData(true, true);
              }}
              onOpenPayee={(name) => {
                setRequestedPayee(name);
                setActivePage('payees');
              }}
            />
          )}
          {activePage === 'payees' && (
            <PayeeExplorer onShowToast={showToast} initialPayee={requestedPayee} refreshKey={refreshKey} key={requestedPayee || 'payees'} />
          )}
          {activePage === 'spending' && (
            <SpendingTimeline onNavigate={setActivePage} refreshKey={refreshKey} />
          )}
          {activePage === 'channels' && (
            <ChannelBreakdown onShowToast={showToast} refreshKey={refreshKey} />
          )}
          {activePage === 'subscriptions' && (
            <Subscriptions onShowToast={showToast} refreshKey={refreshKey} />
          )}
          {activePage === 'bills' && (
            <Bills onShowToast={showToast} refreshKey={refreshKey} />
          )}
          {activePage === 'investments' && (
            <Investments onShowToast={showToast} refreshKey={refreshKey} />
          )}
          {activePage === 'insights' && (
            <AiInsights onShowToast={showToast} refreshKey={refreshKey} />
          )}
          {activePage === 'chat' && (
            <AiChat onShowToast={showToast} />
          )}
          {activePage === 'add-transaction' && (
            <div className="page-container page-transition-wrapper">
              <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'center', minHeight: '60vh' }}>
                <div style={{ textAlign: 'center', color: '#64748b' }}>
                  <p style={{ marginBottom: '16px' }}>Click below to add a transaction manually.</p>
                  <button className="btn btn-primary" onClick={() => setShowAddModal(true)}>
                    + Open Add Transaction Form
                  </button>
                </div>
              </div>
            </div>
          )}
        </div>
      </div>

      {/* User Profile & Security Modal */}
      <UserProfileModal
        isOpen={isProfileModalOpen}
        onClose={() => setIsProfileModalOpen(false)}
        onSettingsChanged={() => {
          // Counting changed what every total means: reload Home and the open page
          loadGlobalData(true, true);
          setRefreshKey((k) => k + 1);
        }}
      />

      {/* Add Transaction Modal */}
      {showAddModal && (
        <AddTransactionModal
          onClose={() => setShowAddModal(false)}
          onSuccess={() => {
            loadGlobalData();
            setRefreshKey((k) => k + 1);
            showToast('Transaction added successfully!', 'success');
          }}
        />
      )}

      {/* Floating Multi-Toast Stack */}
      {toasts.length > 0 && (
        <div className="toast-stack">
          {toasts.map((t) => {
            const isSuccess = t.type === 'success';
            const isError = t.type === 'error';
            return (
              <div
                key={t.id}
                className="toast-item"
                style={{
                  borderColor: isError
                    ? 'rgba(244, 63, 94, 0.45)'
                    : isSuccess
                    ? 'rgba(16, 185, 129, 0.45)'
                    : 'rgba(99, 102, 241, 0.45)',
                }}
              >
                <div className="toast-icon">
                  {isSuccess ? (
                    <CheckCircle2 size={18} style={{ color: '#34d399' }} />
                  ) : isError ? (
                    <AlertCircle size={18} style={{ color: '#fb7185' }} />
                  ) : (
                    <Info size={18} style={{ color: '#818cf8' }} />
                  )}
                </div>
                <div className="toast-body">{t.message}</div>
                <button
                  className="toast-close-btn"
                  onClick={() => dismissToast(t.id)}
                  title="Close"
                >
                  <X size={14} />
                </button>
              </div>
            );
          })}
        </div>
      )}
    </div>
  );
}

export default function App() {
  return (
    <AuthProvider>
      <DashboardContent />
    </AuthProvider>
  );
}
