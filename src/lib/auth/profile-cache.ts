import type { UserRole } from '@/lib/constants/roles'

/**
 * Tiny in-memory cache of each user's role / active flag, used by the middleware so
 * that every page click and link prefetch does not re-query the profiles table.
 *
 * - Lives per server instance (Edge/Node); a cold instance simply re-reads the DB.
 * - Entries expire after PROFILE_CACHE_TTL_MS, so a role change or deactivation is
 *   picked up by page routing within that window. Database RLS is unaffected and
 *   still enforces every read/write immediately.
 * - Only successful lookups are cached; errors are never cached.
 */
export const PROFILE_CACHE_TTL_MS = 30_000
const MAX_ENTRIES = 1000

export interface CachedProfile {
  role: UserRole
  is_active: boolean
}

interface Entry {
  value: CachedProfile | null
  expiresAt: number
}

const cache = new Map<string, Entry>()

export function getCachedProfile(userId: string, now: number = Date.now()): CachedProfile | null | undefined {
  const entry = cache.get(userId)
  if (!entry) return undefined
  if (entry.expiresAt <= now) {
    cache.delete(userId)
    return undefined
  }
  return entry.value
}

/** `value` null means "no profile row" (treated as inactive by the caller). */
export function setCachedProfile(userId: string, value: CachedProfile | null, now: number = Date.now()): void {
  if (cache.size >= MAX_ENTRIES) {
    // Drop the oldest entry (Map preserves insertion order).
    const oldest = cache.keys().next().value
    if (oldest !== undefined) cache.delete(oldest)
  }
  cache.set(userId, { value, expiresAt: now + PROFILE_CACHE_TTL_MS })
}

export function clearProfileCache(userId?: string): void {
  if (userId) cache.delete(userId)
  else cache.clear()
}
