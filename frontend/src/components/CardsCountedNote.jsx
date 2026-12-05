import React from 'react';
import { CreditCard } from 'lucide-react';

/**
 * A one-line reminder, shown only when the user counts credit cards at bill payment, that this page leaves card
 * purchases out. [mode] is the `cards_counted` the server sent with the page's data ('at_purchase' | 'at_payment').
 */
export default function CardsCountedNote({ mode }) {
  if (mode !== 'at_payment') return null;
  return (
    <div
      role="note"
      data-testid="cards-counted-note"
      style={{ display: 'flex', alignItems: 'center', gap: '8px', margin: '0 0 16px', fontSize: '0.78rem', color: '#94a3b8' }}
    >
      <CreditCard size={14} style={{ flexShrink: 0, color: '#7dd3fc' }} />
      <span>
        Credit-card purchases are not counted here: you count cards when the bill is paid, so the bank debit that pays the card is.
        You can change this in your profile.
      </span>
    </div>
  );
}
