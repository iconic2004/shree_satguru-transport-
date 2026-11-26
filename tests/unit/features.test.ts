import { describe, it, expect } from 'vitest'
import { sanitizeSearch } from '@/lib/utils/search'
import { monthPeriod } from '@/lib/payroll'

describe('header search: sanitizeSearch', () => {
  it('strips characters that would break a PostgREST or()/ilike filter', () => {
    expect(sanitizeSearch('INV-2026,0901')).toBe('INV-2026 0901')
    expect(sanitizeSearch('a) or (b')).toBe('a or b')
    expect(sanitizeSearch('100% pure_foods*')).toBe('100 pure foods')
    expect(sanitizeSearch('name.ilike."x"')).toBe('name ilike x')
    expect(sanitizeSearch('back\\slash:colon')).toBe('back slash colon')
  })
  it('keeps normal text, trims and caps length', () => {
    expect(sanitizeSearch('  MH-04 GP 4521  ')).toBe('MH-04 GP 4521')
    expect(sanitizeSearch('x'.repeat(100))).toHaveLength(60)
    expect(sanitizeSearch(',,,')).toBe('')
  })
})

describe('payroll: monthPeriod', () => {
  it('builds the calendar month', () => {
    expect(monthPeriod('2026-11')).toEqual({ name: 'November 2026', start: '2026-11-01', end: '2026-11-30' })
    expect(monthPeriod('2026-12')).toEqual({ name: 'December 2026', start: '2026-12-01', end: '2026-12-31' })
  })
  it('handles February in leap and normal years', () => {
    expect(monthPeriod('2028-02').end).toBe('2028-02-29')
    expect(monthPeriod('2027-02').end).toBe('2027-02-28')
  })
})
