/** The reset secret from an emailed link like https://site/#reset=TOKEN, or null when the address has none. */
export function parseResetToken(hash) {
  const match = /[#&]reset=([^&]+)/.exec(hash || '');
  if (!match) return null;
  try {
    return decodeURIComponent(match[1]);
  } catch {
    return match[1];
  }
}
