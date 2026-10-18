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

function DashboardContent() {
  const { isAuthenticated, isLoading } = useAuth();
  const [activePage, setActivePage] = useState('overview');
  const [overviewData, setOverviewData] = useState(null);
  const [listenerHealth, setListenerHealth] = useState(null);
  const [systemStats, setSystemStats] = useState(null);
  const [isSyncing, setIsSyncing] = useState(false);
  const [isRefreshing, setIsRefreshing] = useState(false);
  const [toasts, setToasts] = useState([]);
  const [isProfileModalOpen, setIsProfileModalOpen] = useState(false);
  const [refreshKey, setRefreshKey] = useState(0);
  const [showAddModal, setShowAddModal] = useState(false);
  const [requestedPayee, setRequestedPayee] = useState(null);
  const lastCountRef = useRef(null);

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

  const loadGlobalData = async (silent = false) => {
    if (!isAuthenticated) return;
    try {
      if (!silent) setIsRefreshing(true);
      // The cheap health probe runs on every poll; the heavy overview aggregate is only
      // refetched on explicit/first loads or when the transaction count actually changed.
      const health = await api.getHealth().catch((err) => {
        console.warn('Health fetch notice:', err.message);
        return null;
      });
      const healthCount = health?.stats?.transactions;
      const countChanged =
        healthCount !== undefined && lastCountRef.current !== null && healthCount !== lastCountRef.current;
      const needOverview = !silent || countChanged || lastCountRef.current === null;
      const overview = needOverview
        ? await api.getOverview().catch((err) => {
            console.warn('Overview fetch notice:', err.message);
            return null;
          })
        : null;
      if (healthCount !== undefined) lastCountRef.current = healthCount;

      if (overview) {
        setOverviewData(overview);
      } else if (needOverview) {
        setOverviewData((prev) => prev || {
          kpis: { month_spend: 0, month_inflow: 0, net_balance: 0, total_spend: 0, total_credits: 0, pending_bills: 0, expense_count: 0 },
          channels: { notification_count: 0, email_count: 0, unified_count: 0, total_records: 0 },
          category_breakdown: [],
          monthly_trend: [],
          recent_transactions: [],
        });
      }

      if (health && health.stats) {
        setListenerHealth(health.listener);
        const currentCount = health.stats.transactions || 0;

        setSystemStats((prev) => {
          if (prev) {
            if (currentCount !== prev.transactions) {
              // Any change (imports, removals, clears) refreshes the open page; only additions get a toast
              if (currentCount > prev.transactions) {
                const diff = currentCount - prev.transactions;
                showToast(`⚡ ${diff > 1 ? `${diff} new transactions` : 'New transaction'} captured from phone in real-time!`, 'success');
              }
              setRefreshKey((k) => k + 1);
            }
          } else {
            // First load when reopening the browser or returning to PC
            const storedCountStr = localStorage.getItem('nexus_last_known_txns');
            if (storedCountStr !== null) {
              const storedCount = parseInt(storedCountStr, 10);
              if (currentCount > storedCount) {
                const diff = currentCount - storedCount;
                showToast(`🔔 Captured ${diff} new transaction${diff > 1 ? 's' : ''} from your phone while away!`, 'success');
              }
            }
          }
          localStorage.setItem('nexus_last_known_txns', currentCount.toString());
          return health.stats;
        });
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
      };
    }
  }, [isAuthenticated]);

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
          title: 'Financial Overview',
          subtitle: 'Real-time dashboard summarizing cashflow, expense categories, and recent transactions',
        };
      case 'transactions':
        return {
          title: 'Transaction Ledger',
          subtitle: 'Searchable ledger with multi-channel source badges, inline categorization, and CSV export',
        };
      case 'payees':
        return {
          title: 'Payees',
          subtitle: 'Search a payee, then see every transaction with them and the total credit, debit and net for any month or duration',
        };
      case 'channels':
        return {
          title: 'Channel Breakdown',
          subtitle: 'Monthly and weekly records of Gmail sync versus mobile push notifications individually',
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
              overviewData={overviewData}
              onNavigate={setActivePage}
              onSyncGmail={handleSyncGmail}
              isSyncing={isSyncing}
            />
          )}
          {activePage === 'transactions' && (
            <Transactions
              onShowToast={showToast}
              refreshKey={refreshKey}
              onSyncGmail={handleSyncGmail}
              onOpenPayee={(name) => {
                setRequestedPayee(name);
                setActivePage('payees');
              }}
            />
          )}
          {activePage === 'payees' && (
            <PayeeExplorer onShowToast={showToast} initialPayee={requestedPayee} key={requestedPayee || 'payees'} />
          )}
          {activePage === 'spending' && (
            <SpendingTimeline onNavigate={setActivePage} />
          )}
          {activePage === 'channels' && (
            <ChannelBreakdown onShowToast={showToast} refreshKey={refreshKey} />
          )}
          {activePage === 'subscriptions' && (
            <Subscriptions onShowToast={showToast} />
          )}
          {activePage === 'bills' && (
            <Bills onShowToast={showToast} />
          )}
          {activePage === 'investments' && (
            <Investments onShowToast={showToast} />
          )}
          {activePage === 'insights' && (
            <AiInsights onShowToast={showToast} />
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
