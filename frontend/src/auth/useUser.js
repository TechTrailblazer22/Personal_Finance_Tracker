import { useAuth } from './AuthProvider';

export function useUser() {
  const { user, isAuthenticated, isLoading, logout, getToken } = useAuth();
  return {
    user,
    isAuthenticated,
    isLoading,
    logout,
    getToken,
  };
}
