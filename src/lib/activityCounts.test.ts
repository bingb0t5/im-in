import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { Event } from '../types';
import { hydrateMissingEventCounts } from './activityCounts';

const supabaseMock = vi.hoisted(() => ({
  from: vi.fn(),
  rpc: vi.fn(),
}));

vi.mock('../supabase', () => ({
  supabase: supabaseMock,
}));

function makeEvent(overrides: Partial<Event> = {}): Event {
  return {
    id: 'event-1',
    slug: 'event-1',
    title: 'Event 1',
    starts_at: new Date().toISOString(),
    capacity: 10,
    host_user_id: 'host-1',
    allow_waitlist: true,
    is_public: true,
    status: 'scheduled',
    created_at: new Date().toISOString(),
    updated_at: new Date().toISOString(),
    ...overrides,
  };
}

describe('hydrateMissingEventCounts', () => {
  beforeEach(() => {
    supabaseMock.from.mockReset();
    supabaseMock.rpc.mockReset();
    vi.stubGlobal('localStorage', { getItem: () => null });
  });

  it('fills missing counts from event view RPCs', async () => {
    supabaseMock.rpc.mockImplementation((fn: string) => Promise.resolve({
      data: fn === 'list_event_attendees_for_view'
        ? [{ status: 'confirmed' }, { status: 'waitlist' }, { status: 'confirmed' }]
        : [{ id: 'interest-1' }, { id: 'interest-2' }],
      error: null,
    }));
    const result = await hydrateMissingEventCounts([makeEvent()]);

    expect(result[0].confirmed_count).toBe(2);
    expect(result[0].thinking_count).toBe(2);
    expect(supabaseMock.from).not.toHaveBeenCalled();
    expect(supabaseMock.rpc).toHaveBeenCalledTimes(2);
  });

  it('does nothing when counts are already present', async () => {
    const event = makeEvent({
      confirmed_count: 0,
      thinking_count: 4,
    });

    const result = await hydrateMissingEventCounts([event]);

    expect(result).toEqual([event]);
    expect(supabaseMock.from).not.toHaveBeenCalled();
    expect(supabaseMock.rpc).not.toHaveBeenCalled();
  });

  it('leaves the event unchanged when view RPCs fail', async () => {
    supabaseMock.rpc.mockImplementation((fn: string) => {
      if (fn === 'list_event_attendees_for_view') {
        return Promise.resolve({
          data: [{ status: 'confirmed' }, { status: 'waitlist' }, { status: 'confirmed' }],
          error: null,
        });
      }
      if (fn === 'list_event_interests_for_view') {
        return Promise.resolve({
          data: null,
          error: { message: 'permission denied' },
        });
      }
      return Promise.resolve({ data: [], error: null });
    });

    const event = makeEvent({ is_public: false, private_slug: 'private-code' });
    const result = await hydrateMissingEventCounts([event]);

    expect(result[0]).toEqual(event);
    expect(supabaseMock.rpc).toHaveBeenCalledTimes(2);
  });
});
