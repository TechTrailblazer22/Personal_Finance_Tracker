/**
 * Notice when the server's database is not the one the website saw last time.
 *
 * Free hosting erases a service's disk whenever it restarts or is redeployed, so everything the phone uploaded
 * is gone and the website would just look empty. The server reports an id for its database (`instance_id`); a
 * different id than last time means the data was reset and the phone has to upload again.
 */

export const INSTANCE_KEY = 'nexus_server_instance';

/**
 * @param {string|null|undefined} previous the id saved from the last visit
 * @param {string|null|undefined} current the id the server reports now
 * @returns {'unknown'|'first'|'same'|'reset'}
 */
export function compareServerInstance(previous, current) {
  if (!current) return 'unknown'; // the server did not say (offline, or an older server)
  if (!previous) return 'first';
  return previous === current ? 'same' : 'reset';
}

export function loadSavedInstance(storage = typeof localStorage !== 'undefined' ? localStorage : null) {
  try {
    return storage?.getItem(INSTANCE_KEY) || null;
  } catch {
    return null;
  }
}

export function saveInstance(id, storage = typeof localStorage !== 'undefined' ? localStorage : null) {
  try {
    if (id) storage?.setItem(INSTANCE_KEY, id);
  } catch {
    // storage blocked: the check simply starts over next visit
  }
}

const NOTICE_KEY = 'nexus_server_reset_notice';

/** Remember that a reset was seen, so the notice stays until the person dismisses it (even across a reload). */
export function rememberResetNotice(storage = typeof localStorage !== 'undefined' ? localStorage : null) {
  try {
    storage?.setItem(NOTICE_KEY, new Date().toISOString());
  } catch {
    // storage blocked: the notice shows for this visit only
  }
}

export function hasResetNotice(storage = typeof localStorage !== 'undefined' ? localStorage : null) {
  try {
    return Boolean(storage?.getItem(NOTICE_KEY));
  } catch {
    return false;
  }
}

export function clearResetNotice(storage = typeof localStorage !== 'undefined' ? localStorage : null) {
  try {
    storage?.removeItem?.(NOTICE_KEY);
  } catch {
    // nothing to clear
  }
}
