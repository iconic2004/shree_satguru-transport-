import { addDays } from '@/lib/utils/validation'
import { roundMoney } from '@/lib/utils/finance'

export type FuelPeriod = 'daily' | 'weekly' | 'monthly'

export const ODOMETER_BUCKET = 'odometer-photos'

export interface KmLogLike {
  vehicle_id: string
  log_date: string
  opening_km: number | string | null
  closing_km: number | string | null
  diesel_litres: number | string | null
  fuel_amount: number | string | null
  vehicles?: { registration_number?: string | null } | null
}

export interface VehicleMileage {
  vehicle_id: string
  registration_number: string
  days: number
  total_km: number
  diesel_litres: number
  fuel_amount: number
  /** Diesel filled on days whose closing KM is recorded (basis for mileage). */
  mileage_litres: number
  /** km per litre, or null when no diesel was recorded. */
  mileage_kmpl: number | null
  /** fuel cost per km, or null when no distance was recorded. */
  cost_per_km: number | null
}

const num = (v: unknown): number => {
  const n = Number(v)
  return Number.isFinite(n) ? n : 0
}

const round1 = (n: number) => Math.round(n * 10) / 10
const round2 = (n: number) => Math.round(n * 100) / 100

/** Distance for one day, or null while the closing reading is not yet entered. */
export function dailyDistance(log: Pick<KmLogLike, 'opening_km' | 'closing_km'>): number | null {
  if (log.closing_km === null || log.closing_km === undefined || log.closing_km === '') return null
  const d = num(log.closing_km) - num(log.opening_km)
  return d >= 0 ? round1(d) : null
}

/** Monday of the ISO week containing the date (YYYY-MM-DD). */
export function weekStart(isoDate: string): string {
  const [y, m, d] = isoDate.split('-').map(Number)
  const dow = new Date(Date.UTC(y, m - 1, d)).getUTCDay() // 0 = Sunday
  return addDays(isoDate, dow === 0 ? -6 : 1 - dow)
}

/** Inclusive date range for the period containing the anchor date. */
export function periodRange(period: FuelPeriod, anchor: string): { from: string; to: string } {
  if (period === 'daily') return { from: anchor, to: anchor }
  if (period === 'weekly') {
    const from = weekStart(anchor)
    return { from, to: addDays(from, 6) }
  }
  const [y, m] = anchor.split('-').map(Number)
  const from = `${anchor.slice(0, 7)}-01`
  const last = new Date(Date.UTC(y, m, 0)).getUTCDate()
  return { from, to: `${anchor.slice(0, 7)}-${String(last).padStart(2, '0')}` }
}

/** Bucket key for grouping logs into report rows. */
export function periodKey(period: FuelPeriod, isoDate: string): string {
  if (period === 'daily') return isoDate
  if (period === 'weekly') return weekStart(isoDate)
  return isoDate.slice(0, 7)
}

/** Truck-wise totals and mileage. Sorted by registration number. */
export function summarizeByVehicle(logs: KmLogLike[]): VehicleMileage[] {
  const map = new Map<string, VehicleMileage>()
  const completed = new Map<string, { litres: number; amount: number }>()
  const acc = (id: string) => {
    let a = completed.get(id)
    if (!a) completed.set(id, (a = { litres: 0, amount: 0 }))
    return a
  }
  for (const log of logs) {
    let row = map.get(log.vehicle_id)
    if (!row) {
      row = {
        vehicle_id: log.vehicle_id,
        registration_number: log.vehicles?.registration_number || '-',
        days: 0,
        total_km: 0,
        diesel_litres: 0,
        fuel_amount: 0,
        mileage_litres: 0,
        mileage_kmpl: null,
        cost_per_km: null,
      }
      map.set(log.vehicle_id, row)
    }
    const km = dailyDistance(log)
    row.days += 1
    row.total_km += km ?? 0
    row.diesel_litres += num(log.diesel_litres)
    row.fuel_amount += num(log.fuel_amount)
    // Mileage / cost per km only use days whose distance is known, so diesel
    // filled on a day still awaiting its closing KM doesn't drag km/L down.
    if (km !== null) {
      acc(log.vehicle_id).litres += num(log.diesel_litres)
      acc(log.vehicle_id).amount += num(log.fuel_amount)
    }
  }
  return Array.from(map.values())
    .map(r => {
      const done = completed.get(r.vehicle_id) ?? { litres: 0, amount: 0 }
      return {
        ...r,
        total_km: round1(r.total_km),
        diesel_litres: round2(r.diesel_litres),
        fuel_amount: roundMoney(r.fuel_amount),
        mileage_litres: round2(done.litres),
        mileage_kmpl: done.litres > 0 ? round2(r.total_km / done.litres) : null,
        cost_per_km: r.total_km > 0 ? round2(done.amount / r.total_km) : null,
      }
    })
    .sort((a, b) => a.registration_number.localeCompare(b.registration_number))
}

/** Truck-wise totals per period bucket (day / week / month), newest first. */
export function summarizeByPeriod(logs: KmLogLike[], period: FuelPeriod): Array<VehicleMileage & { period: string }> {
  const buckets = new Map<string, KmLogLike[]>()
  for (const log of logs) {
    const key = periodKey(period, log.log_date)
    const list = buckets.get(key)
    if (list) list.push(log)
    else buckets.set(key, [log])
  }
  return Array.from(buckets.entries())
    .sort((a, b) => b[0].localeCompare(a[0]))
    .flatMap(([key, list]) => summarizeByVehicle(list).map(r => ({ ...r, period: key })))
}

/** Storage path for an odometer photo: <vehicle>/<date>/<opening|closing>-<ts>.<ext> */
export function odometerPhotoPath(vehicleId: string, logDate: string, kind: 'opening' | 'closing', fileName: string, now = Date.now()): string {
  const dot = fileName.lastIndexOf('.')
  const ext = (dot >= 0 ? fileName.slice(dot + 1) : '').toLowerCase().replace(/[^a-z0-9]/g, '').slice(0, 5) || 'jpg'
  return `${vehicleId}/${logDate}/${kind}-${now}.${ext}`
}
