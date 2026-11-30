import { beforeEach, describe, expect, it, vi } from 'vitest';

const { rpc } = vi.hoisted(() => ({ rpc: vi.fn() }));

vi.mock('../supabase', () => ({
  supabase: { rpc },
}));

import { guestService } from './guestService';

const profile = {
  id: 'profile-1',
  email: 'guest+profile-1@guest.im-in.local',
  first_name: 'Alex',
  last_name: 'Guest',
  full_name: 'Alex Guest',
};

describe('guestService session RPCs', () => {
  const storage = new Map<string, string>();

  beforeEach(() => {
    rpc.mockReset();
    storage.clear();
    vi.stubGlobal('localStorage', {
      getItem: (key: string) => storage.get(key) ?? null,
      setItem: (key: string, value: string) => storage.set(key, value),
      removeItem: (key: string) => storage.delete(key),
    });
  });

  it('validates a guest token through the profile-by-session RPC', async () => {
    rpc.mockResolvedValue({ data: [profile], error: null });

    await expect(guestService.validateSession('session-token')).resolves.toEqual(profile);
    expect(rpc).toHaveBeenCalledWith('get_guest_profile_by_session', {
      p_session_token: 'session-token',
    });
  });

  it('clears an expired stored token when validation returns no profile', async () => {
    rpc.mockResolvedValue({ data: [], error: null });
    guestService.setStoredSession('expired-token');

    await expect(guestService.getStoredGuestSession()).resolves.toBeNull();
    expect(guestService.getStoredSession()).toBeNull();
  });

  it('creates and stores the new token returned by guest bootstrap', async () => {
    rpc.mockResolvedValue({ data: { token: 'new-token', profile }, error: null });

    await expect(guestService.createGuestSession('Alex', 'Guest', { email: ' ALEX@EXAMPLE.COM ' }))
      .resolves.toEqual({ token: 'new-token', profile });
    expect(guestService.getStoredSession()).toBe('new-token');
    expect(rpc).toHaveBeenCalledWith('create_guest_session', {
      p_first_name: 'Alex',
      p_last_name: 'Guest',
      p_email: 'alex@example.com',
    });
  });

  it('updates the guest profile email using the stored session token', async () => {
    rpc.mockResolvedValue({ data: [profile], error: null });
    guestService.setStoredSession('session-token');

    await expect(guestService.addEmailToGuestProfile(' ALEX@EXAMPLE.COM ')).resolves.toEqual(profile);
    expect(rpc).toHaveBeenCalledWith('update_guest_profile_by_session', {
      p_session_token: 'session-token',
      p_email: 'alex@example.com',
    });
  });

  it('reissues and stores a rotated guest token without requiring sign-in', async () => {
    rpc.mockResolvedValue({ data: { token: 'rotated-token', profile }, error: null });
    guestService.setStoredSession('old-token');

    await expect(guestService.reissueGuestSession()).resolves.toEqual({
      token: 'rotated-token',
      profile,
    });
    expect(guestService.getStoredSession()).toBe('rotated-token');
    expect(rpc).toHaveBeenCalledWith('reissue_guest_session', {
      p_session_token: 'old-token',
    });
  });

  it('refuses guest session reissue when no token is available', async () => {
    await expect(guestService.reissueGuestSession()).rejects.toThrow(/guest session has expired/i);
    expect(rpc).not.toHaveBeenCalled();
  });
});
