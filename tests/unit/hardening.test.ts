import { describe, it, expect } from 'vitest'
import { escapeLike } from '@/lib/utils/search'
import { isValidMobile, normalizeMobile } from '@/lib/utils/phone'
import { fetchAll, countRows, istDayStart } from '@/lib/supabase/fetch-all'
import { getErrorMessage } from '@/lib/utils/errors'
import { getCurrentMonthRange } from '@/lib/utils/formatting'

describe('escapeLike', () => {
  it('escapes %, _ and backslash so names match literally', () => {
    expect(escapeLike('50% A_B')).toBe('50\\% A\\_B')
    expect(escapeLike('back\\slash')).toBe('back\\\\slash')
    expect(escapeLike('Plain Name')).toBe('Plain Name')
  })
})

describe('mobile numbers', () => {
  it('normalises Indian formats to 10 digits', () => {
    for (const v of ['9876543210', '98765 43210', '+91 98765-43210', '919876543210', '09876543210']) {
      expect(normalizeMobile(v)).toBe('9876543210')
    }
    expect(normalizeMobile(null)).toBe('')
  })
  it('validates plausible numbers only', () => {
    expect(isValidMobile('98765 43210')).toBe(true)
    expect(isValidMobile('+44 20 7946 0958')).toBe(true)
    expect(isValidMobile('call me')).toBe(false)
    expect(isValidMobile('123')).toBe(false)
    expect(isValidMobile('')).toBe(false)
  })
})

describe('fetchAll (past the 1000-row API limit)', () => {
  const makeQuery = (total: number, seen: Array<[number, number]>) => () => {
    const q: any = {
      order: () => q,
      range: async (from: number, to: number) => {
        seen.push([from, to])
        const n = Math.max(0, Math.min(to, total - 1) - from + 1)
        return { data: Array.from({ length: n }, (_, i) => ({ i: from + i })), error: null }
      },
    }
    return q
  }

  it('pages until a short page and returns every row', async () => {
    const seen: Array<[number, number]> = []
    const rows = await fetchAll(makeQuery(2350, seen))
    expect(rows).toHaveLength(2350)
    expect(seen).toEqual([[0, 999], [1000, 1999], [2000, 2999]])
  })

  it('handles an exact multiple of the page size', async () => {
    const seen: Array<[number, number]> = []
    expect(await fetchAll(makeQuery(1000, seen))).toHaveLength(1000)
    expect(seen).toHaveLength(2)
  })

  it('throws query errors instead of returning partial data', async () => {
    const failing = () => ({ order: () => ({ range: async () => ({ data: null, error: { message: 'boom' } }) }) })
    await expect(fetchAll(failing)).rejects.toMatchObject({ message: 'boom' })
  })

  it('countRows returns the exact count', async () => {
    expect(await countRows(() => Promise.resolve({ count: 4321, error: null }))).toBe(4321)
    expect(await countRows(() => Promise.resolve({ count: null, error: null }))).toBe(0)
  })

  it('istDayStart is midnight IST', () => {
    expect(istDayStart('2026-11-21')).toBe('2026-11-21T00:00:00+05:30')
    expect(new Date(istDayStart('2026-11-21')).toISOString()).toBe('2026-11-20T18:30:00.000Z')
  })
})

describe('getErrorMessage — missing-migration detection is specific', () => {
  it('flags only errors about migration 00012 objects', () => {
    expect(getErrorMessage({ code: '42883', message: 'function public.foo() does not exist' })).not.toContain('Database update missing')
    expect(getErrorMessage({ code: '42703', message: 'column drivers.nickname does not exist' })).not.toContain('Database update missing')
    expect(getErrorMessage({ code: 'PGRST204', message: "Could not find the 'party_name' column of 'goods_receipts' in the schema cache" }))
      .toContain('Database update missing')
  })
  it('points to the combined update file when the dispatch functions are missing', () => {
    const msg = getErrorMessage({ code: 'PGRST202', message: 'Could not find the function public.plan_dispatch(p_dispatch_number, ...) in the schema cache' })
    expect(msg).toContain('supabase/APPLY_PENDING_UPDATES.sql')
  })
  it('explains numeric overflow', () => {
    expect(getErrorMessage({ code: '22003', message: 'numeric field overflow' })).toMatch(/too large/)
  })
})

describe('getCurrentMonthRange', () => {
  it('returns first and last day of the IST month as YYYY-MM-DD', () => {
    const { start, end } = getCurrentMonthRange()
    expect(start).toMatch(/^\d{4}-\d{2}-01$/)
    expect(end.slice(0, 7)).toBe(start.slice(0, 7))
    const last = new Date(`${end}T00:00:00Z`)
    const next = new Date(last.getTime() + 86400000)
    expect(next.getUTCDate()).toBe(1)
  })
})
