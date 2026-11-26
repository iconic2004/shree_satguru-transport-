import { describe, it, expect } from 'vitest'
import {
  dailyDistance,
  odometerPhotoPath,
  periodKey,
  periodRange,
  summarizeByPeriod,
  summarizeByVehicle,
  weekStart,
} from '@/lib/fuel'

const log = (vehicle_id: string, log_date: string, opening_km: number, closing_km: number | null, diesel_litres = 0, fuel_amount = 0, reg = vehicle_id.toUpperCase()) => ({
  vehicle_id, log_date, opening_km, closing_km, diesel_litres, fuel_amount, vehicles: { registration_number: reg },
})

describe('dailyDistance', () => {
  it('is closing minus opening', () => {
    expect(dailyDistance({ opening_km: 10500, closing_km: 10742.5 })).toBe(242.5)
    expect(dailyDistance({ opening_km: '100', closing_km: '100' })).toBe(0)
  })
  it('is null while closing KM is pending or invalid', () => {
    expect(dailyDistance({ opening_km: 100, closing_km: null })).toBeNull()
    expect(dailyDistance({ opening_km: 100, closing_km: '' })).toBeNull()
    expect(dailyDistance({ opening_km: 100, closing_km: 90 })).toBeNull()
  })
})

describe('periods', () => {
  it('weeks start on Monday', () => {
    expect(weekStart('2026-11-21')).toBe('2026-11-16') // Saturday
    expect(weekStart('2026-11-22')).toBe('2026-11-16') // Sunday
    expect(weekStart('2026-11-16')).toBe('2026-11-16') // Monday
    expect(weekStart('2026-03-01')).toBe('2026-02-23') // across month boundary
  })
  it('periodRange covers day / week / month inclusively', () => {
    expect(periodRange('daily', '2026-11-21')).toEqual({ from: '2026-11-21', to: '2026-11-21' })
    expect(periodRange('weekly', '2026-11-21')).toEqual({ from: '2026-11-16', to: '2026-11-22' })
    expect(periodRange('monthly', '2026-11-21')).toEqual({ from: '2026-11-01', to: '2026-11-30' })
    expect(periodRange('monthly', '2028-02-10')).toEqual({ from: '2028-02-01', to: '2028-02-29' }) // leap year
    expect(periodRange('monthly', '2026-12-31')).toEqual({ from: '2026-12-01', to: '2026-12-31' })
  })
  it('periodKey buckets by day, Monday of week, or month', () => {
    expect(periodKey('daily', '2026-11-21')).toBe('2026-11-21')
    expect(periodKey('weekly', '2026-11-21')).toBe('2026-11-16')
    expect(periodKey('monthly', '2026-11-21')).toBe('2026-11')
  })
})

describe('summarizeByVehicle (truck-wise mileage)', () => {
  it('totals km, diesel and cost and computes km/L and cost/km per truck', () => {
    const rows = summarizeByVehicle([
      log('t2', '2026-11-20', 5000, 5200, 40, 3600, 'MH04 B 2'),
      log('t1', '2026-11-20', 1000, 1300, 50, 4500, 'MH04 A 1'),
      log('t1', '2026-11-21', 1300, 1500, 30, 2700, 'MH04 A 1'),
      log('t1', '2026-11-22', 1500, null, 0, 0, 'MH04 A 1'), // closing pending: counts the day, not km
    ])
    expect(rows.map(r => r.registration_number)).toEqual(['MH04 A 1', 'MH04 B 2'])
    expect(rows[0]).toMatchObject({ days: 3, total_km: 500, diesel_litres: 80, fuel_amount: 7200, mileage_kmpl: 6.25, cost_per_km: 14.4 })
    expect(rows[1]).toMatchObject({ days: 1, total_km: 200, diesel_litres: 40, mileage_kmpl: 5, cost_per_km: 18 })
  })
  it('returns null mileage / cost when there is no diesel or no distance', () => {
    const [r] = summarizeByVehicle([log('t1', '2026-11-20', 100, 150)])
    expect(r.mileage_kmpl).toBeNull()
    expect(r.cost_per_km).toBe(0)
    const [r2] = summarizeByVehicle([log('t1', '2026-11-20', 100, null, 20, 1800)])
    expect(r2.cost_per_km).toBeNull()
    expect(r2.mileage_kmpl).toBeNull() // diesel on a day with no closing KM is not used for mileage
  })
  it('handles numeric strings from Postgres NUMERIC columns', () => {
    const [r] = summarizeByVehicle([{ vehicle_id: 'x', log_date: '2026-11-01', opening_km: '10.5', closing_km: '110.5', diesel_litres: '12.5', fuel_amount: '1125.50' }])
    expect(r).toMatchObject({ total_km: 100, diesel_litres: 12.5, fuel_amount: 1125.5, mileage_kmpl: 8, registration_number: '-' })
  })
})

describe('mileage ignores diesel from days still awaiting closing KM', () => {
  it('300 km on 30 L stays 10 km/L when 100 L is filled on an open day', () => {
    const [r] = summarizeByVehicle([
      log('t1', '2026-11-20', 1000, 1300, 30, 2700),
      log('t1', '2026-11-21', 1300, null, 100, 9000),
    ])
    expect(r.mileage_kmpl).toBe(10)
    expect(r.mileage_litres).toBe(30)
    expect(r.diesel_litres).toBe(130) // totals still include all diesel
    expect(r.fuel_amount).toBe(11700)
    expect(r.cost_per_km).toBe(9) // 2700 / 300
  })
})

describe('summarizeByPeriod (weekly / monthly reports)', () => {
  it('groups per period and truck, newest period first', () => {
    const rows = summarizeByPeriod([
      log('t1', '2026-11-16', 0, 100, 10),
      log('t1', '2026-11-22', 100, 250, 15),
      log('t1', '2026-11-23', 250, 300, 5),
    ], 'weekly')
    expect(rows.map(r => [r.period, r.total_km, r.diesel_litres])).toEqual([
      ['2026-11-23', 50, 5],
      ['2026-11-16', 250, 25],
    ])
    const monthly = summarizeByPeriod([log('t1', '2026-10-31', 0, 10), log('t1', '2026-11-01', 10, 30)], 'monthly')
    expect(monthly.map(r => r.period)).toEqual(['2026-11', '2026-10'])
  })
})

describe('odometerPhotoPath', () => {
  it('builds a per-truck, per-day path with a safe extension', () => {
    expect(odometerPhotoPath('veh-1', '2026-11-21', 'opening', 'IMG_001.JPG', 42)).toBe('veh-1/2026-11-21/opening-42.jpg')
    expect(odometerPhotoPath('veh-1', '2026-11-21', 'closing', 'photo', 7)).toBe('veh-1/2026-11-21/closing-7.jpg')
    expect(odometerPhotoPath('veh-1', '2026-11-21', 'closing', 'a.p/../ng', 7)).toBe('veh-1/2026-11-21/closing-7.ng')
  })
})
