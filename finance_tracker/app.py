"""Personal Finance Tracker - Interactive Dashboard.

Built with Streamlit and Plotly.
Features:
1. Overview: KPI Cards, Category Donut Chart, Spend Trend Timeline.
2. Transactions: Searchable table with editable categories and CSV export.
3. Subscriptions: Recurring charges, billing intervals, and price hike alerts.
4. Bills & Due Dates: 7-day upcoming bill reminders and overdue alerts.
5. Investments: Mutual fund SIP counts, totals, and broker breakdowns.
6. Insights: Anomaly alerts (> +30% vs 3-month average) and weekly narrative brief.
7. One-Click 'Sync Now' Gmail fetch pipeline button.
8. Read-only AI Natural Language Chat Assistant over SQLite database.
"""

from __future__ import annotations

from datetime import date, datetime, timedelta, timezone
import json
import logging
import os
from pathlib import Path
import re
from typing import Any, Optional
import urllib.parse

import pandas as pd
import plotly.express as px
import plotly.graph_objects as go
from sqlalchemy import func, select, update
import streamlit as st

# Internal modules
from src.categorizer import VALID_CATEGORIES, Categorizer
from src.db import (
    Bill,
    Investment,
    ProcessedEmail,
    ProcessedNotification,
    Subscription,
    Transaction,
    get_all_transactions,
    get_db_path,
    get_engine,
    get_pending_bills,
    get_session_factory,
    init_db,
    wipe_all_data,
)
from src.insights import InsightsEngine
from src.llm_fallback import OllamaFallbackParser
from src.notifier import Notifier
from src.sync import run_sync

# Streamlit Page Configuration
st.set_page_config(
    page_title="Personal Finance Tracker",
    page_icon="💰",
    layout="wide",
    initial_sidebar_state="expanded",
)

# Initialize database
engine = get_engine()
init_db(engine)
SessionLocal = get_session_factory(engine)


# ------------------------------------------------------------------------------
# Premium CSS Styling (Glassmorphism, Dark Mode, Typography)
# ------------------------------------------------------------------------------

CUSTOM_CSS = """
<style>
@import url('https://fonts.googleapis.com/css2?family=Plus+Jakarta+Sans:wght@300;400;500;600;700;800&display=swap');

html, body, [class*="css"] {
    font-family: 'Plus Jakarta Sans', sans-serif;
}

/* Main background styling */
.stApp {
    background: radial-gradient(circle at 10% 20%, rgb(15, 23, 42) 0%, rgb(11, 15, 25) 90%);
    color: #f8fafc;
}

/* Metric Card Container */
.metric-card {
    background: rgba(30, 41, 59, 0.7);
    border: 1px solid rgba(255, 255, 255, 0.08);
    border-radius: 16px;
    padding: 20px 24px;
    backdrop-filter: blur(12px);
    box-shadow: 0 8px 32px 0 rgba(0, 0, 0, 0.37);
    transition: transform 0.2s ease, box-shadow 0.2s ease;
    margin-bottom: 12px;
}
.metric-card:hover {
    transform: translateY(-2px);
    border-color: rgba(99, 102, 241, 0.4);
    box-shadow: 0 12px 36px 0 rgba(99, 102, 241, 0.15);
}

.metric-title {
    font-size: 0.85rem;
    font-weight: 600;
    text-transform: uppercase;
    letter-spacing: 0.05em;
    color: #94a3b8;
    margin-bottom: 6px;
}

.metric-value {
    font-size: 1.85rem;
    font-weight: 800;
    color: #f8fafc;
}

.metric-sub {
    font-size: 0.8rem;
    margin-top: 4px;
    color: #64748b;
}

/* Anomaly / Alert Card */
.alert-card {
    background: linear-gradient(135deg, rgba(239, 68, 68, 0.15) 0%, rgba(30, 41, 59, 0.8) 100%);
    border: 1px solid rgba(239, 68, 68, 0.3);
    border-radius: 12px;
    padding: 16px;
    margin-bottom: 12px;
}

/* Badges */
.badge-debit {
    background: rgba(244, 63, 94, 0.2);
    color: #fb7185;
    padding: 3px 8px;
    border-radius: 6px;
    font-weight: 600;
    font-size: 0.75rem;
}
.badge-credit {
    background: rgba(16, 185, 129, 0.2);
    color: #34d399;
    padding: 3px 8px;
    border-radius: 6px;
    font-weight: 600;
    font-size: 0.75rem;
}
.badge-bill {
    background: rgba(245, 158, 11, 0.2);
    color: #fbbf24;
    padding: 3px 8px;
    border-radius: 6px;
    font-weight: 600;
    font-size: 0.75rem;
}

/* Chat bubble */
.chat-user {
    background: rgba(99, 102, 241, 0.25);
    border: 1px solid rgba(99, 102, 241, 0.4);
    border-radius: 12px;
    padding: 12px 16px;
    margin: 8px 0;
    color: #f1f5f9;
}
.chat-assistant {
    background: rgba(30, 41, 59, 0.75);
    border: 1px solid rgba(255, 255, 255, 0.1);
    border-radius: 12px;
    padding: 12px 16px;
    margin: 8px 0;
    color: #e2e8f0;
}
</style>
"""

st.markdown(CUSTOM_CSS, unsafe_allow_html=True)


# ------------------------------------------------------------------------------
# Data Loading Helpers
# ------------------------------------------------------------------------------

def load_transactions_df() -> pd.DataFrame:
    """Load transactions table into pandas DataFrame with source badges and UPI references."""
    with SessionLocal() as session:
        stmt = select(Transaction).order_by(Transaction.date.desc())
        records = list(session.scalars(stmt).all())
        if not records:
            return pd.DataFrame(
                columns=[
                    "id",
                    "date",
                    "amount",
                    "type",
                    "merchant",
                    "category",
                    "account_last4",
                    "source",
                    "sources",
                    "source_badge",
                    "upi_ref",
                    "confidence",
                ]
            )
        data = [
            {
                "id": r.id,
                "date": r.date,
                "amount": float(r.amount),
                "type": r.type,
                "merchant": r.merchant,
                "category": r.category,
                "account_last4": r.account_last4 or "----",
                "source": r.source or "email",
                "sources": r.sources or r.source or "email",
                "upi_ref": r.upi_ref or "----",
                "confidence": r.confidence,
                "dedup_hash": r.dedup_hash,
            }
            for r in records
        ]
        df = pd.DataFrame(data)
        df["date_dt"] = pd.to_datetime(df["date"], errors="coerce")
        df["month_key"] = df["date_dt"].dt.strftime("%Y-%m").fillna("Unknown")
        df["month_label"] = df["date_dt"].dt.strftime("%B %Y").fillna("Unknown")
        df["week_key"] = df["date_dt"].dt.strftime("%Y-W%W").fillna("Unknown")

        def _format_source_badge(s: str) -> str:
            s_str = str(s).lower()
            if "both" in s_str or ("notification" in s_str and "email" in s_str):
                return "⚡ Unified"
            elif "notification" in s_str:
                return "📱 Notification"
            else:
                return "✉️ Email"

        df["source_badge"] = df["sources"].apply(_format_source_badge)
        return df


def get_listener_health() -> dict[str, Any]:
    """Query listener status and check if active or idle waiting for transactions."""
    with SessionLocal() as session:
        total_notifs = session.scalar(select(func.count(ProcessedNotification.id))) or 0
        latest_notif = session.scalars(
            select(ProcessedNotification).order_by(ProcessedNotification.posted_at_ms.desc()).limit(1)
        ).first()

        if not latest_notif or latest_notif.posted_at_ms <= 0:
            return {
                "status": "pending",
                "title": "📱 Ready • Waiting for Alerts",
                "message": "No notifications captured yet",
                "last_seen_str": "Never",
                "total_count": total_notifs,
                "hint": "Waiting for your first transaction alert.",
            }

        last_epoch_ms = latest_notif.posted_at_ms
        last_dt = datetime.fromtimestamp(last_epoch_ms / 1000.0, tz=timezone.utc)
        now_utc = datetime.now(timezone.utc)
        time_diff = now_utc - last_dt

        # Humanize elapsed time
        total_seconds = max(0, int(time_diff.total_seconds()))
        if total_seconds < 60:
            time_ago = "Just now"
        elif total_seconds < 3600:
            time_ago = f"{total_seconds // 60}m ago"
        elif total_seconds < 86400:
            time_ago = f"{total_seconds // 3600}h ago"
        else:
            time_ago = f"{time_diff.days}d ago"

        if time_diff <= timedelta(hours=24):
            status = "active"
            title = "🟢 Active • Receiving Alerts"
            hint = "Listener is actively capturing payment notifications."
        elif time_diff <= timedelta(days=7):
            status = "idle"
            title = "💤 Idle • Waiting for Transactions"
            hint = "No payment alerts received today. Will update automatically on next transaction."
        else:
            status = "warning"
            title = "⚠️ Inactive • No Alerts (>7d)"
            hint = "If you made payments recently, verify Notification Access in app settings."

        return {
            "status": status,
            "title": title,
            "message": title,
            "last_seen_str": f"{last_dt.strftime('%b %d, %H:%M')} ({time_ago})",
            "total_count": total_notifs,
            "hint": hint,
            "latest_package": latest_notif.package_name,
        }


def load_bills_df() -> pd.DataFrame:
    """Load bills table into DataFrame."""
    with SessionLocal() as session:
        stmt = select(Bill).order_by(Bill.due_date.asc())
        records = list(session.scalars(stmt).all())
        if not records:
            return pd.DataFrame(columns=["id", "biller_name", "amount_due", "minimum_due", "due_date", "status", "account_last4"])
        return pd.DataFrame([
            {
                "id": b.id,
                "biller_name": b.biller_name,
                "amount_due": float(b.amount_due),
                "minimum_due": float(b.minimum_due) if b.minimum_due else None,
                "due_date": b.due_date,
                "status": b.status,
                "account_last4": b.account_last4 or "----",
            }
            for b in records
        ])


def load_subscriptions_df() -> pd.DataFrame:
    """Load subscriptions table into DataFrame."""
    with SessionLocal() as session:
        stmt = select(Subscription).order_by(Subscription.amount.desc())
        records = list(session.scalars(stmt).all())
        if not records:
            return pd.DataFrame(columns=["id", "merchant", "amount", "frequency", "last_charge_date", "next_expected_date", "price_hike_detected"])
        return pd.DataFrame([
            {
                "id": s.id,
                "merchant": s.merchant,
                "amount": float(s.amount),
                "frequency": s.frequency,
                "last_charge_date": s.last_charge_date,
                "next_expected_date": s.next_expected_date or "----",
                "price_hike_detected": s.price_hike_detected,
                "previous_amount": s.previous_amount,
            }
            for s in records
        ])


def load_investments_df() -> pd.DataFrame:
    """Load investments table into DataFrame."""
    with SessionLocal() as session:
        stmt = select(Investment).order_by(Investment.date.desc())
        records = list(session.scalars(stmt).all())
        if not records:
            return pd.DataFrame(columns=["id", "date", "institution", "investment_type", "amount", "status"])
        return pd.DataFrame([
            {
                "id": inv.id,
                "date": inv.date,
                "institution": inv.institution,
                "type": inv.investment_type,
                "amount": float(inv.amount) if inv.amount else 0.0,
                "status": inv.status,
            }
            for inv in records
        ])


# ------------------------------------------------------------------------------
# Sidebar Navigation & Global Controls
# ------------------------------------------------------------------------------

with st.sidebar:
    st.markdown("### 💳 Personal Finance")
    st.caption("AI-Powered Gmail Financial Tracker")
    st.markdown("---")

    # One-Click 'Sync Now' Button
    if st.button("⚡ Sync Gmail Now", use_container_width=True, type="primary"):
        with st.spinner("Connecting to Gmail & parsing new alerts..."):
            try:
                new_records = run_sync(max_emails=50)
                st.success(f"Sync complete! Extracted {len(new_records)} financial records.")
                st.rerun()
            except Exception as e:
                st.error(f"Sync error: {e}")

    st.markdown("---")

    page = st.radio(
        "Navigation",
        options=[
            "📊 Overview",
            "💳 Transactions",
            "📬 Channel Breakdown",
            "🔄 Subscriptions",
            "📅 Bills & Due Dates",
            "📈 Investments",
            "💡 Insights & Alerts",
            "💬 Ask AI Financial Assistant",
        ],
        index=0,
    )

    st.markdown("---")
    st.markdown("#### Database Status")
    with SessionLocal() as session:
        tx_count = session.scalar(select(func.count(Transaction.id))) or 0
        em_count = session.scalar(select(func.count(ProcessedEmail.id))) or 0
        pn_count = session.scalar(select(func.count(ProcessedNotification.id))) or 0
        st.caption(f"💾 Stored Transactions: **{tx_count}**")
        st.caption(f"📬 Processed Emails: **{em_count}**")
        st.caption(f"🔔 Captured Notifications: **{pn_count}**")

    # Android Companion Listener Health Banner
    st.markdown("---")
    st.markdown("#### 📱 Android Listener")
    health = get_listener_health()
    if health["status"] == "active":
        badge_bg = "rgba(16, 185, 129, 0.12)"
        badge_border = "rgba(16, 185, 129, 0.4)"
        title_color = "#34d399"
    elif health["status"] == "idle":
        badge_bg = "rgba(99, 102, 241, 0.12)"
        badge_border = "rgba(99, 102, 241, 0.4)"
        title_color = "#818cf8"
    else:
        badge_bg = "rgba(245, 158, 11, 0.12)"
        badge_border = "rgba(245, 158, 11, 0.4)"
        title_color = "#fbbf24"

    st.markdown(
        f"""<div style="background: {badge_bg}; border: 1px solid {badge_border}; border-radius: 12px; padding: 12px 14px; margin-bottom: 8px;">
            <div style="color: {title_color}; font-weight: 700; font-size: 0.85rem;">{health['title']}</div>
            <div style="color: #cbd5e1; font-size: 0.75rem; margin-top: 4px;">Last alert: <b>{health['last_seen_str']}</b></div>
            <div style="color: #94a3b8; font-size: 0.72rem; margin-top: 4px; line-height: 1.3;">{health['hint']}</div>
        </div>""",
        unsafe_allow_html=True,
    )

    with st.expander("⚙️ Advanced Settings"):
        if st.button("🔔 Send Test Push to Phone", help="Send a test notification via ntfy.sh"):
            notifier = Notifier()
            res = notifier.send_test_alert()
            if any(res.values()):
                st.success("Test alert dispatched! Check your phone.")
            else:
                st.error("Could not reach push channel. Check config/alerts.yaml")

        if st.button("🗑️ Wipe All Database Data", help="Permanently reset database"):
            wipe_all_data()
            st.warning("All data wiped.")
            st.rerun()


# ------------------------------------------------------------------------------
# PAGE 1: Overview
# ------------------------------------------------------------------------------

if page == "📊 Overview":
    st.markdown("## 📊 Financial Overview")
    st.caption("Real-time summary of your inflows, outflows, and category breakdown.")

    df_txns = load_transactions_df()
    now_dt = datetime.now(timezone.utc)
    current_month_str = now_dt.strftime("%Y-%m")

    # Filter for current month
    if not df_txns.empty and "date" in df_txns.columns:
        current_m_df = df_txns[df_txns["date"].str.startswith(current_month_str, na=False)]
    else:
        current_m_df = pd.DataFrame()

    total_debits = current_m_df[current_m_df["type"].isin(["debit", "bill"])]["amount"].sum() if not current_m_df.empty else 0.0
    total_credits = current_m_df[current_m_df["type"] == "credit"]["amount"].sum() if not current_m_df.empty else 0.0
    net_savings = total_credits - total_debits

    bills_df = load_bills_df()
    pending_bills_count = len(bills_df[bills_df["status"] == "pending"]) if not bills_df.empty else 0

    # KPI Top Row
    col1, col2, col3, col4 = st.columns(4)
    with col1:
        st.markdown(
            f"""<div class="metric-card">
                <div class="metric-title">This Month's Spend</div>
                <div class="metric-value">₹{total_debits:,.2f}</div>
                <div class="metric-sub">{len(current_m_df[current_m_df['type'].isin(['debit', 'bill'])])} expense alerts</div>
            </div>""",
            unsafe_allow_html=True,
        )
    with col2:
        st.markdown(
            f"""<div class="metric-card">
                <div class="metric-title">This Month's Inflow</div>
                <div class="metric-value" style="color: #34d399;">₹{total_credits:,.2f}</div>
                <div class="metric-sub">Salary & Credits</div>
            </div>""",
            unsafe_allow_html=True,
        )
    with col3:
        savings_color = "#38bdf8" if net_savings >= 0 else "#f43f5e"
        st.markdown(
            f"""<div class="metric-card">
                <div class="metric-title">Net Balance</div>
                <div class="metric-value" style="color: {savings_color};">₹{net_savings:,.2f}</div>
                <div class="metric-sub">Inflow minus Outflow</div>
            </div>""",
            unsafe_allow_html=True,
        )
    with col4:
        st.markdown(
            f"""<div class="metric-card">
                <div class="metric-title">Pending Bills</div>
                <div class="metric-value" style="color: #fbbf24;">{pending_bills_count}</div>
                <div class="metric-sub">Upcoming Due Dates</div>
            </div>""",
            unsafe_allow_html=True,
        )

    # Source Channel Summary Pills
    if not df_txns.empty and "source_badge" in df_txns.columns:
        notif_count = len(df_txns[df_txns["source_badge"] == "📱 Notification"])
        email_count = len(df_txns[df_txns["source_badge"] == "✉️ Email"])
        both_count = len(df_txns[df_txns["source_badge"] == "⚡ Unified"])

        st.markdown(
            f"""<div style="display: flex; gap: 12px; margin-top: 6px; margin-bottom: 12px; flex-wrap: wrap;">
                <span style="background: rgba(99, 102, 241, 0.15); border: 1px solid rgba(99, 102, 241, 0.35); border-radius: 20px; padding: 5px 14px; font-size: 0.82rem; color: #a5b4fc;">
                    📱 <b>{notif_count}</b> via Android Notifications
                </span>
                <span style="background: rgba(14, 165, 233, 0.15); border: 1px solid rgba(14, 165, 233, 0.35); border-radius: 20px; padding: 5px 14px; font-size: 0.82rem; color: #7dd3fc;">
                    ✉️ <b>{email_count}</b> via Gmail Sync
                </span>
                <span style="background: rgba(16, 185, 129, 0.15); border: 1px solid rgba(16, 185, 129, 0.35); border-radius: 20px; padding: 5px 14px; font-size: 0.82rem; color: #6ee7b7;">
                    ⚡ <b>{both_count}</b> Cross-Source Unified
                </span>
            </div>""",
            unsafe_allow_html=True,
        )

    st.markdown("---")

    # Visualizations Row
    chart_col1, chart_col2 = st.columns([1, 1.3])

    with chart_col1:
        st.markdown("#### 🍩 Category Breakdown")
        if not df_txns.empty:
            cat_spend = df_txns[df_txns["type"].isin(["debit", "bill"])].groupby("category")["amount"].sum().reset_index()
            if not cat_spend.empty and cat_spend["amount"].sum() > 0:
                fig_donut = px.pie(
                    cat_spend,
                    names="category",
                    values="amount",
                    hole=0.55,
                    color_discrete_sequence=px.colors.qualitative.Prism,
                )
                fig_donut.update_layout(
                    paper_bgcolor="rgba(0,0,0,0)",
                    plot_bgcolor="rgba(0,0,0,0)",
                    font_color="#f8fafc",
                    margin=dict(t=10, b=10, l=10, r=10),
                    showlegend=True,
                    legend=dict(orientation="h", yanchor="bottom", y=-0.2, xanchor="center", x=0.5),
                )
                fig_donut.update_traces(textposition="inside", textinfo="percent+label")
                st.plotly_chart(fig_donut, use_container_width=True)
            else:
                st.info("No expense data available to display category chart.")
        else:
            st.info("No transactions found. Click '⚡ Sync Gmail Now' to fetch records.")

    with chart_col2:
        st.markdown("#### 📈 Expense Trend Line")
        if not df_txns.empty and "date_dt" in df_txns.columns:
            debits_only = df_txns[df_txns["type"].isin(["debit", "bill"])].dropna(subset=["date_dt"])
            if not debits_only.empty:
                daily_trend = debits_only.groupby(debits_only["date_dt"].dt.date)["amount"].sum().reset_index()
                daily_trend.rename(columns={"date_dt": "Date", "amount": "Spend (INR)"}, inplace=True)
                daily_trend.sort_values("Date", inplace=True)

                fig_line = px.area(
                    daily_trend,
                    x="Date",
                    y="Spend (INR)",
                    color_discrete_sequence=["#6366f1"],
                )
                fig_line.update_layout(
                    paper_bgcolor="rgba(0,0,0,0)",
                    plot_bgcolor="rgba(0,0,0,0)",
                    font_color="#f8fafc",
                    xaxis=dict(gridcolor="rgba(255,255,255,0.05)", showgrid=True),
                    yaxis=dict(gridcolor="rgba(255,255,255,0.05)", showgrid=True),
                    margin=dict(t=20, b=20, l=20, r=20),
                )
                fig_line.update_traces(
                    line=dict(width=3, color="#818cf8"),
                    fillcolor="rgba(99, 102, 241, 0.15)",
                )
                st.plotly_chart(fig_line, use_container_width=True)
            else:
                st.info("No expense dates recorded yet.")
        else:
            st.info("No transaction history recorded yet.")

    # Recent Transactions Preview
    st.markdown("#### 🕒 Recent Transactions")
    if not df_txns.empty:
        preview_df = df_txns[
            ["date", "type", "source_badge", "amount", "merchant", "category", "account_last4", "upi_ref"]
        ].head(8)
        st.dataframe(
            preview_df,
            use_container_width=True,
            column_config={
                "amount": st.column_config.NumberColumn("Amount (₹)", format="₹%.2f"),
                "date": st.column_config.TextColumn("Date"),
                "type": st.column_config.TextColumn("Type"),
                "source_badge": st.column_config.TextColumn("Source"),
                "merchant": st.column_config.TextColumn("Merchant"),
                "category": st.column_config.TextColumn("Category"),
                "account_last4": st.column_config.TextColumn("Account"),
                "upi_ref": st.column_config.TextColumn("UPI Ref"),
            },
            hide_index=True,
        )


# ------------------------------------------------------------------------------
# PAGE 2: Transactions
# ------------------------------------------------------------------------------

elif page == "💳 Transactions":
    st.markdown("## 💳 Transactions")
    st.caption("Search, filter, and modify transaction categories with automatic persistence.")

    df_txns = load_transactions_df()

    if df_txns.empty:
        st.info("No transactions found. Click '⚡ Sync Gmail Now' to fetch records.")
    else:
        # Search & Filter Controls
        f_col1, f_col2, f_col3, f_col4, f_col5 = st.columns([1.8, 1, 1, 1, 1])
        with f_col1:
            search_query = st.text_input("🔍 Search by merchant, UPI ref, or category:", "")
        with f_col2:
            type_filter = st.selectbox("Type Filter", ["All", "debit", "credit", "bill", "investment"])
        with f_col3:
            category_filter = st.selectbox("Category Filter", ["All"] + VALID_CATEGORIES)
        with f_col4:
            source_filter = st.selectbox("Source Filter", ["All", "📱 Notification", "✉️ Email", "⚡ Unified"])
        with f_col5:
            all_m = ["All Months"] + sorted([m for m in df_txns["month_label"].unique() if m != "Unknown"], reverse=True)
            month_filter = st.selectbox("Month Filter", all_m)

        filtered_df = df_txns.copy()

        if search_query.strip():
            q = search_query.strip().lower()
            filtered_df = filtered_df[
                filtered_df["merchant"].str.lower().str.contains(q, na=False)
                | filtered_df["category"].str.lower().str.contains(q, na=False)
                | filtered_df["upi_ref"].str.lower().str.contains(q, na=False)
            ]

        if type_filter != "All":
            filtered_df = filtered_df[filtered_df["type"] == type_filter]

        if category_filter != "All":
            filtered_df = filtered_df[filtered_df["category"] == category_filter]

        if source_filter != "All":
            filtered_df = filtered_df[filtered_df["source_badge"] == source_filter]

        if month_filter != "All Months":
            filtered_df = filtered_df[filtered_df["month_label"] == month_filter]

        st.caption(f"Showing **{len(filtered_df)}** transactions")

        # Editable Data Table for Category Updates
        st.markdown("##### ✏️ Editable Transaction Table (Edit category below and click 'Save Changes')")

        editable_columns = [
            "id",
            "date",
            "type",
            "source_badge",
            "amount",
            "merchant",
            "category",
            "account_last4",
            "upi_ref",
            "confidence",
        ]
        display_df = filtered_df[editable_columns].copy()

        edited_df = st.data_editor(
            display_df,
            column_config={
                "id": st.column_config.NumberColumn("ID", disabled=True),
                "date": st.column_config.TextColumn("Date", disabled=True),
                "type": st.column_config.TextColumn("Type", disabled=True),
                "source_badge": st.column_config.TextColumn("Source", disabled=True),
                "amount": st.column_config.NumberColumn("Amount (₹)", format="₹%.2f", disabled=True),
                "merchant": st.column_config.TextColumn("Merchant", disabled=True),
                "category": st.column_config.SelectboxColumn("Category", options=VALID_CATEGORIES, required=True),
                "account_last4": st.column_config.TextColumn("Account", disabled=True),
                "upi_ref": st.column_config.TextColumn("UPI Ref", disabled=True),
                "confidence": st.column_config.TextColumn("Confidence", disabled=True),
            },
            hide_index=True,
            use_container_width=True,
            key="txn_editor",
        )

        col_save, col_csv = st.columns([1, 4])
        with col_save:
            if st.button("💾 Save Category Changes", type="primary"):
                # Detect changed categories and persist to SQLite
                changed_count = 0
                categorizer = Categorizer()
                with SessionLocal() as session:
                    for idx, row in edited_df.iterrows():
                        orig_cat = df_txns.loc[df_txns["id"] == row["id"], "category"].values[0]
                        new_cat = row["category"]
                        if orig_cat != new_cat:
                            # Update transaction row
                            stmt = update(Transaction).where(Transaction.id == int(row["id"])).values(category=new_cat)
                            session.execute(stmt)
                            # Update Categorizer override for merchant
                            categorizer.set_override(row["merchant"], new_cat, persist=True)
                            changed_count += 1
                    session.commit()

                if changed_count > 0:
                    st.success(f"Updated {changed_count} transaction category(ies) and saved merchant rule!")
                    st.rerun()
                else:
                    st.info("No category modifications detected.")

        with col_csv:
            csv_data = filtered_df.to_csv(index=False).encode("utf-8")
            st.download_button(
                "📥 Export Filtered to CSV",
                data=csv_data,
                file_name=f"transactions_export_{datetime.now().strftime('%Y%m%d')}.csv",
                mime="text/csv",
            )


# ------------------------------------------------------------------------------
# PAGE 2.5: Channel Breakdown (Gmail vs Notifications)
# ------------------------------------------------------------------------------

elif page == "📬 Channel Breakdown":
    st.markdown("## 📬 Channel Breakdown (Gmail vs Mobile Push)")
    st.caption("Inspect, analyze, and compare financial records captured via Gmail sync versus Android push notifications across monthly and weekly periods.")

    df_txns = load_transactions_df()

    if df_txns.empty:
        st.info("No transaction history recorded yet. Click '⚡ Sync Gmail Now' or trigger a mobile payment alert.")
    else:
        # 1. Granularity & Period Selector Bar
        st.markdown("### ⚙️ View Controls")
        c_col1, c_col2, c_col3, c_col4 = st.columns([1.2, 1.5, 1.5, 1.2])

        with c_col1:
            granularity = st.radio(
                "Timeframe",
                ["📅 Monthly", "📆 Weekly"],
                horizontal=True,
            )

        with c_col2:
            if granularity == "📅 Monthly":
                all_months = ["All Months"] + sorted([m for m in df_txns["month_label"].unique() if m != "Unknown"], reverse=True)
                selected_period = st.selectbox("Select Month", all_months, index=0)
            else:
                all_weeks = ["All Weeks"] + sorted([w for w in df_txns["week_key"].unique() if w != "Unknown"], reverse=True)
                selected_period = st.selectbox("Select Week", all_weeks, index=0)

        with c_col3:
            channel_view = st.selectbox(
                "Channel View",
                [
                    "📊 Compare Both (Side-by-Side)",
                    "✉️ Gmail Sync Records Only",
                    "📱 Mobile Push Records Only",
                ],
                index=0,
            )

        with c_col4:
            type_filter = st.selectbox("Type Filter", ["All", "debit", "credit", "bill", "investment"], key="channel_type_filter")

        # 2. Filter dataframe by selected period and type
        period_df = df_txns.copy()
        if granularity == "📅 Monthly" and selected_period != "All Months":
            period_df = period_df[period_df["month_label"] == selected_period]
        elif granularity == "📆 Weekly" and selected_period != "All Weeks":
            period_df = period_df[period_df["week_key"] == selected_period]

        if type_filter != "All":
            period_df = period_df[period_df["type"] == type_filter]

        st.markdown("---")

        # 3. Channel Segmentation Slices
        email_slice = period_df[period_df["sources"].str.lower().str.contains("email", na=False)]
        notif_slice = period_df[period_df["sources"].str.lower().str.contains("notification", na=False)]
        unified_slice = period_df[period_df["source_badge"] == "⚡ Unified"]

        email_total = float(email_slice[email_slice["type"].isin(["debit", "bill"])]["amount"].sum()) if not email_slice.empty else 0.0
        notif_total = float(notif_slice[notif_slice["type"].isin(["debit", "bill"])]["amount"].sum()) if not notif_slice.empty else 0.0
        unified_total = float(unified_slice[unified_slice["type"].isin(["debit", "bill"])]["amount"].sum()) if not unified_slice.empty else 0.0

        period_title = selected_period if (selected_period not in ["All Months", "All Weeks"]) else ("All-Time Aggregate" if granularity == "📅 Monthly" else "All Weeks Aggregate")
        st.markdown(f"#### 📊 Metrics Summary for **{period_title}**")

        kpi_col1, kpi_col2, kpi_col3, kpi_col4 = st.columns(4)

        with kpi_col1:
            st.markdown(
                f"""<div class="metric-card">
                    <div class="metric-title">✉️ Gmail Expenses</div>
                    <div class="metric-value" style="color: #38bdf8;">₹{email_total:,.2f}</div>
                    <div class="metric-sub">{len(email_slice)} transactions from Gmail</div>
                </div>""",
                unsafe_allow_html=True,
            )

        with kpi_col2:
            st.markdown(
                f"""<div class="metric-card">
                    <div class="metric-title">📱 Notification Expenses</div>
                    <div class="metric-value" style="color: #a78bfa;">₹{notif_total:,.2f}</div>
                    <div class="metric-sub">{len(notif_slice)} transactions from mobile push</div>
                </div>""",
                unsafe_allow_html=True,
            )

        with kpi_col3:
            st.markdown(
                f"""<div class="metric-card">
                    <div class="metric-title">⚡ Cross-Source Unified</div>
                    <div class="metric-value" style="color: #34d399;">₹{unified_total:,.2f}</div>
                    <div class="metric-sub">{len(unified_slice)} matched in both channels</div>
                </div>""",
                unsafe_allow_html=True,
            )

        with kpi_col4:
            if notif_total + email_total > 0:
                notif_share = (notif_total / (notif_total + email_total)) * 100.0
                lead_text = f"📱 Mobile Push ({notif_share:.0f}%)" if notif_total >= email_total else f"✉️ Gmail ({100 - notif_share:.0f}%)"
            else:
                lead_text = "No expenses recorded"
            st.markdown(
                f"""<div class="metric-card">
                    <div class="metric-title">Primary Ingestion Channel</div>
                    <div class="metric-value" style="font-size: 1.15rem; color: #fbbf24;">{lead_text}</div>
                    <div class="metric-sub">Total records: {len(period_df)}</div>
                </div>""",
                unsafe_allow_html=True,
            )

        st.markdown("---")

        # 4. Visual Comparative Analysis
        st.markdown("#### 📈 Channel Comparison Over Time")
        chart_col1, chart_col2 = st.columns([1.4, 1])

        with chart_col1:
            debit_period_df = period_df[period_df["type"].isin(["debit", "bill"])].copy()
            if not debit_period_df.empty:
                time_col = "month_label" if granularity == "📅 Monthly" else "week_key"
                records_list = []
                for _, r in debit_period_df.iterrows():
                    amt = float(r["amount"])
                    p_val = r[time_col]
                    s_val = str(r["sources"]).lower()
                    if "email" in s_val:
                        records_list.append({"Period": p_val, "Channel": "✉️ Gmail", "Amount": amt})
                    if "notification" in s_val:
                        records_list.append({"Period": p_val, "Channel": "📱 Mobile Push", "Amount": amt})

                if records_list:
                    chart_df = pd.DataFrame(records_list).groupby(["Period", "Channel"])["Amount"].sum().reset_index()
                    fig_bar = px.bar(
                        chart_df,
                        x="Period",
                        y="Amount",
                        color="Channel",
                        barmode="group",
                        color_discrete_map={"✉️ Gmail": "#38bdf8", "📱 Mobile Push": "#a78bfa"},
                    )
                    fig_bar.update_layout(
                        paper_bgcolor="rgba(0,0,0,0)",
                        plot_bgcolor="rgba(0,0,0,0)",
                        font_color="#f8fafc",
                        margin=dict(t=20, b=20, l=20, r=20),
                        yaxis=dict(gridcolor="rgba(255,255,255,0.06)", title="Spend (₹)"),
                        xaxis=dict(title=granularity.split()[1]),
                        legend=dict(orientation="h", yanchor="bottom", y=-0.25, xanchor="center", x=0.5),
                    )
                    st.plotly_chart(fig_bar, use_container_width=True)
                else:
                    st.info("No expense data available for timeline chart.")
            else:
                st.info("No expense records in this timeframe.")

        with chart_col2:
            st.markdown("##### 🍩 Category Breakdown by Channel")
            cat_choice = st.radio("Channel for Category Breakdown", ["✉️ Gmail", "📱 Mobile Push"], horizontal=True, key="cat_choice_radio")
            target_slice = email_slice if "Gmail" in cat_choice else notif_slice

            if not target_slice.empty:
                cat_summary = target_slice[target_slice["type"].isin(["debit", "bill"])].groupby("category")["amount"].sum().reset_index()
                if not cat_summary.empty and cat_summary["amount"].sum() > 0:
                    fig_donut = px.pie(
                        cat_summary,
                        names="category",
                        values="amount",
                        hole=0.5,
                        color_discrete_sequence=px.colors.qualitative.Prism,
                    )
                    fig_donut.update_layout(
                        paper_bgcolor="rgba(0,0,0,0)",
                        plot_bgcolor="rgba(0,0,0,0)",
                        font_color="#f8fafc",
                        margin=dict(t=10, b=10, l=10, r=10),
                        showlegend=True,
                        legend=dict(orientation="h", yanchor="bottom", y=-0.2, xanchor="center", x=0.5),
                    )
                    st.plotly_chart(fig_donut, use_container_width=True)
                else:
                    st.info(f"No expense data for {cat_choice} in this period.")
            else:
                st.info(f"Zero records captured from {cat_choice} in this period.")

        st.markdown("---")

        # 5. Detailed Individual Channel Records Table
        st.markdown("#### 📋 Individual Channel Records")

        def _render_channel_table(df_subset: pd.DataFrame, label: str, table_key: str):
            if df_subset.empty:
                st.info(f"No records captured from {label} for the selected period.")
                return

            t_cols = ["date", "type", "source_badge", "amount", "merchant", "category", "account_last4", "upi_ref", "confidence"]
            st.caption(f"Showing **{len(df_subset)}** {label} records for {period_title}")

            st.dataframe(
                df_subset[t_cols],
                use_container_width=True,
                column_config={
                    "amount": st.column_config.NumberColumn("Amount (₹)", format="₹%.2f"),
                    "date": st.column_config.TextColumn("Date"),
                    "type": st.column_config.TextColumn("Type"),
                    "source_badge": st.column_config.TextColumn("Channel"),
                    "merchant": st.column_config.TextColumn("Merchant / Payee"),
                    "category": st.column_config.TextColumn("Category"),
                    "account_last4": st.column_config.TextColumn("Account"),
                    "upi_ref": st.column_config.TextColumn("UPI Ref"),
                    "confidence": st.column_config.TextColumn("Confidence"),
                },
                hide_index=True,
                key=table_key,
            )

            csv_exp = df_subset[t_cols].to_csv(index=False).encode("utf-8")
            st.download_button(
                f"📥 Download {label} Records (CSV)",
                data=csv_exp,
                file_name=f"{label.lower().replace(' ', '_')}_{selected_period.lower().replace(' ', '_')}.csv",
                mime="text/csv",
                key=f"dl_{table_key}",
            )

        if channel_view == "📊 Compare Both (Side-by-Side)":
            tab_email, tab_notif, tab_unified = st.tabs([
                f"✉️ Gmail Records ({len(email_slice)})",
                f"📱 Mobile Push Records ({len(notif_slice)})",
                f"⚡ Unified Records ({len(unified_slice)})",
            ])
            with tab_email:
                _render_channel_table(email_slice, "Gmail", "tbl_email")
            with tab_notif:
                _render_channel_table(notif_slice, "Mobile Push", "tbl_notif")
            with tab_unified:
                _render_channel_table(unified_slice, "Unified", "tbl_unified")

        elif channel_view == "✉️ Gmail Sync Records Only":
            _render_channel_table(email_slice, "Gmail", "tbl_email_only")

        else:
            _render_channel_table(notif_slice, "Mobile Push", "tbl_notif_only")

        # 6. Raw Intake Ingestion Audit Expander
        with st.expander("🔍 Ingestion Health & Intake Audit"):
            st.caption("Underlying system records processed by Gmail fetcher and Android background listener.")
            with SessionLocal() as session:
                pe_count = session.scalar(select(func.count(ProcessedEmail.id))) or 0
                pn_count = session.scalar(select(func.count(ProcessedNotification.id))) or 0

            aud_col1, aud_col2 = st.columns(2)
            with aud_col1:
                st.markdown(
                    f"""<div style="background: rgba(30, 41, 59, 0.6); padding: 12px; border-radius: 8px;">
                        <b>✉️ Gmail Pipeline Audit:</b><br>
                        • Total processed emails tracked: <b>{pe_count}</b><br>
                        • Deduplication hashes indexed: Active<br>
                        • Raw email bodies stored: <b>0 (Privacy Guarantee)</b>
                    </div>""",
                    unsafe_allow_html=True,
                )
            with aud_col2:
                st.markdown(
                    f"""<div style="background: rgba(30, 41, 59, 0.6); padding: 12px; border-radius: 8px;">
                        <b>📱 Android Push Pipeline Audit:</b><br>
                        • Total raw notifications logged: <b>{pn_count}</b><br>
                        • Idempotency SHA-256 hashes: Active<br>
                        • Raw messages or OTPs stored: <b>0 (Privacy Guarantee)</b>
                    </div>""",
                    unsafe_allow_html=True,
                )


# ------------------------------------------------------------------------------
# PAGE 3: Subscriptions
# ------------------------------------------------------------------------------

elif page == "🔄 Subscriptions":
    st.markdown("## 🔄 Subscriptions & Recurring Charges")
    st.caption("Monitors recurring monthly services and flags unexpected price hikes.")

    insights_engine = InsightsEngine()
    subs = insights_engine.detect_subscriptions()

    if not subs:
        st.info("No recurring monthly subscriptions identified yet. Subscriptions are automatically detected once 2 or more repeating charges appear.")
    else:
        total_monthly_recurring = sum(s.latest_amount for s in subs if s.frequency == "monthly")
        st.markdown(
            f"""<div class="metric-card" style="margin-bottom: 24px;">
                <div class="metric-title">Estimated Monthly Recurring Commitment</div>
                <div class="metric-value">₹{total_monthly_recurring:,.2f}</div>
                <div class="metric-sub">{len(subs)} detected recurring services</div>
            </div>""",
            unsafe_allow_html=True,
        )

        for sub in subs:
            card_border = "#f43f5e" if sub.price_hike_detected else "rgba(255,255,255,0.1)"
            hike_badge = (
                f"<span style='color: #f43f5e; font-weight: 700;'>🚨 Price Hike: +₹{sub.price_change:.2f}</span>"
                if sub.price_hike_detected
                else "<span style='color: #34d399;'>Stable Price</span>"
            )

            st.markdown(
                f"""<div class="metric-card" style="border-left: 4px solid {card_border};">
                    <div style="display: flex; justify-content: space-between; align-items: center;">
                        <h4 style="margin: 0; color: #f8fafc;">{sub.merchant}</h4>
                        <div style="font-size: 1.3rem; font-weight: 800; color: #818cf8;">₹{sub.latest_amount:,.2f}</div>
                    </div>
                    <div style="margin-top: 8px; font-size: 0.85rem; color: #94a3b8;">
                        Frequency: <strong>{sub.frequency.title()}</strong> ({sub.interval_days} day interval) | 
                        Last Charged: <strong>{sub.last_charged_date}</strong> | 
                        Next Expected: <strong>{sub.next_expected_date}</strong>
                    </div>
                    <div style="margin-top: 6px;">{hike_badge}</div>
                </div>""",
                unsafe_allow_html=True,
            )


# ------------------------------------------------------------------------------
# PAGE 4: Bills & Due Dates
# ------------------------------------------------------------------------------

elif page == "📅 Bills & Due Dates":
    st.markdown("## 📅 Bills & Payment Due Dates")
    st.caption("Never miss a payment: track credit card bills, utility statements, and upcoming due dates.")

    insights_engine = InsightsEngine()
    upcoming_bills = insights_engine.get_upcoming_bills(days_ahead=30)

    if not upcoming_bills:
        st.info("🎉 No pending bills due in the next 30 days!")
    else:
        overdue_bills = [b for b in upcoming_bills if b.is_overdue]
        due_7d = [b for b in upcoming_bills if 0 <= b.days_until_due <= 7]

        if overdue_bills:
            st.error(f"⚠️ You have {len(overdue_bills)} OVERDUE bill(s) requiring immediate attention!")

        col_b1, col_b2 = st.columns(2)
        total_due = sum(b.amount_due for b in upcoming_bills)

        with col_b1:
            st.markdown(
                f"""<div class="metric-card">
                    <div class="metric-title">Total Pending Due</div>
                    <div class="metric-value" style="color: #fbbf24;">₹{total_due:,.2f}</div>
                    <div class="metric-sub">{len(upcoming_bills)} pending bills found</div>
                </div>""",
                unsafe_allow_html=True,
            )
        with col_b2:
            st.markdown(
                f"""<div class="metric-card">
                    <div class="metric-title">Due in Next 7 Days</div>
                    <div class="metric-value">{len(due_7d)}</div>
                    <div class="metric-sub">Total ₹{sum(b.amount_due for b in due_7d):,.2f}</div>
                </div>""",
                unsafe_allow_html=True,
            )

        st.markdown("### 📋 Bills List")
        for b in upcoming_bills:
            if b.is_overdue:
                badge = "<span style='color: #f43f5e; font-weight: bold;'>OVERDUE</span>"
            elif b.days_until_due == 0:
                badge = "<span style='color: #fbbf24; font-weight: bold;'>DUE TODAY</span>"
            else:
                badge = f"<span style='color: #38bdf8;'>Due in {b.days_until_due} days</span>"

            col_card, col_action = st.columns([4, 1])
            with col_card:
                min_due_str = f" | Min Due: ₹{b.minimum_due:,.2f}" if b.minimum_due else ""
                acc_str = f" (A/C: **{b.account_last4}**)" if b.account_last4 != "----" else ""
                st.markdown(
                    f"""<div class="metric-card">
                        <div style="display: flex; justify-content: space-between; align-items: center;">
                            <h4 style="margin: 0; color: #f8fafc;">{b.biller_name}{acc_str}</h4>
                            <div style="font-size: 1.3rem; font-weight: 800; color: #fbbf24;">₹{b.amount_due:,.2f}</div>
                        </div>
                        <div style="margin-top: 8px; font-size: 0.85rem; color: #94a3b8;">
                            Due Date: <strong>{b.due_date}</strong> ({badge}){min_due_str}
                        </div>
                    </div>""",
                    unsafe_allow_html=True,
                )
            with col_action:
                st.markdown("<div style='height: 18px;'></div>", unsafe_allow_html=True)
                if st.button("Mark Paid", key=f"pay_{b.biller_name}_{b.due_date}"):
                    with SessionLocal() as session:
                        stmt = update(Bill).where(
                            Bill.biller_name == b.biller_name,
                            Bill.due_date == b.due_date,
                        ).values(status="paid")
                        session.execute(stmt)
                        session.commit()
                    st.success("Marked as paid!")
                    st.rerun()


# ------------------------------------------------------------------------------
# PAGE 5: Investments
# ------------------------------------------------------------------------------

elif page == "📈 Investments":
    st.markdown("## 📈 Investment Summary")
    st.caption("Tracks SIP investments, portfolio disclosures, broker buys/sells, and FD maturities.")

    insights_engine = InsightsEngine()
    summary = insights_engine.get_investment_summary()

    col_inv1, col_inv2, col_inv3 = st.columns(3)
    with col_inv1:
        st.markdown(
            f"""<div class="metric-card">
                <div class="metric-title">Total Recorded Invested</div>
                <div class="metric-value" style="color: #818cf8;">₹{summary.total_invested:,.2f}</div>
                <div class="metric-sub">{summary.sip_count} active SIP transactions</div>
            </div>""",
            unsafe_allow_html=True,
        )
    with col_inv2:
        st.markdown(
            f"""<div class="metric-card">
                <div class="metric-title">Failed / Missed SIPs</div>
                <div class="metric-value" style="color: {'#34d399' if summary.failed_sips == 0 else '#f43f5e'};">
                    {summary.failed_sips}
                </div>
                <div class="metric-sub">Alerts on auto-debit issues</div>
            </div>""",
            unsafe_allow_html=True,
        )
    with col_inv3:
        st.markdown(
            f"""<div class="metric-card">
                <div class="metric-title">Upcoming FD Maturities</div>
                <div class="metric-value" style="color: #38bdf8;">{summary.upcoming_fd_maturities}</div>
                <div class="metric-sub">Fixed deposits maturing soon</div>
            </div>""",
            unsafe_allow_html=True,
        )

    st.markdown("---")
    st.markdown("#### 🏢 Active Brokers & Mutual Fund Institutions")
    if summary.active_institutions:
        st.write(", ".join([f"**{inst}**" for inst in summary.active_institutions]))
    else:
        st.info("No investment broker records logged yet.")

    st.markdown("#### 📝 Recent Investment Activity")
    df_inv = load_investments_df()
    if not df_inv.empty:
        st.dataframe(df_inv, use_container_width=True, hide_index=True)
    else:
        st.caption("No individual investment transactions logged.")


# ------------------------------------------------------------------------------
# PAGE 6: Insights & Alerts
# ------------------------------------------------------------------------------

elif page == "💡 Insights & Alerts":
    st.markdown("## 💡 Financial Insights & Anomaly Alerts")
    st.caption("Automated anomaly detection comparing current spending against your rolling 3-month average.")

    insights_engine = InsightsEngine()

    # Plain-language Weekly Brief Narrative
    st.markdown("### 📰 Weekly Financial Narrative Brief")
    weekly_brief = insights_engine.generate_weekly_summary(use_llm=True)
    st.info(f"**Advisor Briefing:**\n\n{weekly_brief}")

    st.markdown("---")
    st.markdown("### 🚨 Category Spend Anomalies (> +30% vs 3-Month Average)")

    spends = insights_engine.get_monthly_spend_by_category()
    anomalies = [s for s in spends if s.is_anomaly]

    if not anomalies:
        st.success("🎉 Great job! No unusual spending anomalies detected. All categories are within normal historical limits.")
    else:
        for a in anomalies:
            st.markdown(
                f"""<div class="alert-card">
                    <h4 style="margin: 0; color: #f87171;">⚠️ {a.category}: Significant Spend Increase</h4>
                    <p style="margin: 8px 0 0 0; color: #f1f5f9;">
                        Current month spend is <strong>₹{a.current_spend:,.2f}</strong>, which is
                        <strong style="color: #f87171;">+{a.pct_change:.1f}% higher</strong> than your 3-month average
                        of <strong>₹{a.avg_3m_spend:,.2f}</strong>.
                    </p>
                </div>""",
                unsafe_allow_html=True,
            )

    st.markdown("### 📊 Month vs 3-Month Average Comparison Table")
    if spends:
        spend_df = pd.DataFrame([asdict(s) for s in spends])
        st.dataframe(
            spend_df,
            column_config={
                "category": "Category",
                "current_spend": st.column_config.NumberColumn("Current Spend (₹)", format="₹%.2f"),
                "avg_3m_spend": st.column_config.NumberColumn("3-Month Average (₹)", format="₹%.2f"),
                "pct_change": st.column_config.NumberColumn("% Change vs Avg", format="%.1f%%"),
                "is_anomaly": st.column_config.CheckboxColumn("Anomaly Flag"),
                "status_flag": "Status",
            },
            use_container_width=True,
            hide_index=True,
        )


# ------------------------------------------------------------------------------
# PAGE 7: Ask AI Financial Assistant (Natural Language to SQL)
# ------------------------------------------------------------------------------

elif page == "💬 Ask AI Financial Assistant":
    st.markdown("## 💬 Ask AI Financial Assistant")
    st.caption("Ask natural language questions about your spending, bills, or investments.")

    st.markdown(
        """
        <div style="background: rgba(99, 102, 241, 0.1); border: 1px solid rgba(99, 102, 241, 0.2); border-radius: 12px; padding: 12px; margin-bottom: 16px;">
            💡 <strong>Example questions:</strong>
            <ul>
                <li>"How much did I spend on entertainment this month?"</li>
                <li>"Show all transactions above 500 rupees"</li>
                <li>"What was my total spend on BookMyShow?"</li>
                <li>"Show all pending credit card bills"</li>
            </ul>
        </div>
        """,
        unsafe_allow_html=True,
    )

    if "chat_history" not in st.session_state:
        st.session_state.chat_history = []

    # Display prior conversation
    for chat in st.session_state.chat_history:
        if chat["role"] == "user":
            st.markdown(f"<div class='chat-user'><strong>You:</strong> {chat['content']}</div>", unsafe_allow_html=True)
        else:
            st.markdown(f"<div class='chat-assistant'><strong>Assistant:</strong> {chat['content']}</div>", unsafe_allow_html=True)
            if "df" in chat and chat["df"] is not None:
                st.dataframe(chat["df"], use_container_width=True, hide_index=True)

    user_query = st.chat_input("Ask a question about your personal finances...")

    if user_query:
        st.session_state.chat_history.append({"role": "user", "content": user_query})

        # Answer Query using SQL Synthesis
        with st.spinner("Analyzing database..."):
            llm = OllamaFallbackParser()
            sql_query: Optional[str] = None

            # Try generating SQL with local LLM if available
            if llm.is_available():
                prompt = (
                    "You are a SQLite expert assistant. Write a READ-ONLY SQLite SELECT query to answer the user request.\n"
                    "Database schema:\n"
                    "- transactions(id, date, amount, currency, type, merchant, account_last4, category)\n"
                    "- bills(id, biller_name, amount_due, minimum_due, due_date, status)\n"
                    "- subscriptions(id, merchant, amount, frequency, last_charge_date)\n"
                    "- investments(id, date, institution, investment_type, amount, status)\n\n"
                    f"User question: '{user_query}'\n\n"
                    "Output ONLY the raw SQL query. No explanations. No markdown backticks. STRICT SELECT only."
                )
                try:
                    import requests
                    resp = requests.post(
                        f"{llm.base_url}/api/generate",
                        json={"model": llm.model, "prompt": prompt, "stream": False},
                        timeout=20,
                    )
                    if resp.status_code == 200:
                        sql_candidate = resp.json().get("response", "").strip()
                        # Clean backticks
                        sql_candidate = re.sub(r"```(?:sql)?", "", sql_candidate).replace("```", "").strip()
                        if sql_candidate.lower().startswith("select"):
                            sql_query = sql_candidate
                except Exception:
                    sql_query = None

            # Fallback rule-based queries if Ollama is offline or candidate failed
            if not sql_query:
                q_low = user_query.lower()
                if "entertainment" in q_low:
                    sql_query = "SELECT date, amount, merchant, category FROM transactions WHERE category = 'Entertainment' ORDER BY date DESC"
                elif "food" in q_low:
                    sql_query = "SELECT date, amount, merchant, category FROM transactions WHERE category = 'Food' ORDER BY date DESC"
                elif "bill" in q_low:
                    sql_query = "SELECT biller_name, amount_due, due_date, status FROM bills ORDER BY due_date ASC"
                elif "total" in q_low or "how much" in q_low:
                    sql_query = "SELECT category, SUM(amount) as total_amount FROM transactions WHERE type IN ('debit', 'bill') GROUP BY category ORDER BY total_amount DESC"
                else:
                    sql_query = "SELECT date, amount, merchant, category, type FROM transactions ORDER BY date DESC LIMIT 10"

            # Strict SQL Security Validation: Only ALLOW SELECT
            forbidden_keywords = ["drop", "delete", "insert", "update", "alter", "create", "truncate", "replace", "grant", ";"]
            is_safe = sql_query.lower().startswith("select") and not any(bad in sql_query.lower() for bad in forbidden_keywords)

            if not is_safe:
                response_msg = "For security and privacy reasons, only read-only SELECT queries are permitted."
                st.session_state.chat_history.append({"role": "assistant", "content": response_msg, "df": None})
            else:
                try:
                    import sqlite3
                    conn = sqlite3.connect(get_db_path())
                    result_df = pd.read_sql_query(sql_query, conn)
                    conn.close()

                    if result_df.empty:
                        response_msg = f"No matching records found for query: `{sql_query}`"
                        st.session_state.chat_history.append({"role": "assistant", "content": response_msg, "df": None})
                    else:
                        response_msg = f"Executed read-only query: `{sql_query}`"
                        st.session_state.chat_history.append({"role": "assistant", "content": response_msg, "df": result_df})
                except Exception as err:
                    response_msg = f"Could not execute query ({err})."
                    st.session_state.chat_history.append({"role": "assistant", "content": response_msg, "df": None})

        st.rerun()
