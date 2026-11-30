// Loads Google Identity Services (the "Sign in with Google" button) once, on demand.

const SCRIPT_SRC = 'https://accounts.google.com/gsi/client';
let loading = null;

export function loadGoogleIdentity() {
  if (typeof window === 'undefined') return Promise.reject(new Error('No browser'));
  if (window.google?.accounts?.id) return Promise.resolve(window.google.accounts.id);
  if (!loading) {
    loading = new Promise((resolve, reject) => {
      const script = document.createElement('script');
      script.src = SCRIPT_SRC;
      script.async = true;
      script.defer = true;
      script.onload = () => (window.google?.accounts?.id ? resolve(window.google.accounts.id) : reject(new Error('Google sign-in did not start.')));
      script.onerror = () => {
        loading = null; // allow another try (offline, blocked by an extension...)
        reject(new Error('Could not reach Google. Check your connection or ad blocker and try again.'));
      };
      document.head.appendChild(script);
    });
  }
  return loading;
}

/**
 * Draws Google's own button into [element]. [onCredential] gets the ID token Google returns.
 * [text] is 'signin_with' | 'signup_with' | 'continue_with'.
 */
export async function renderGoogleButton(element, { clientId, text = 'continue_with', width = 340, onCredential }) {
  const gid = await loadGoogleIdentity();
  gid.initialize({
    client_id: clientId,
    callback: (response) => response?.credential && onCredential(response.credential),
    ux_mode: 'popup',
    auto_select: false,
    use_fedcm_for_prompt: true,
  });
  element.innerHTML = '';
  gid.renderButton(element, { type: 'standard', theme: 'filled_black', size: 'large', shape: 'pill', text, width, logo_alignment: 'left' });
}
