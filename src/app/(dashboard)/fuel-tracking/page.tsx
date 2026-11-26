'use client'

import { useState, useEffect, useMemo, useCallback } from 'react'
import { createClient } from '@/lib/supabase/client'
import { PageHeader } from '@/components/shared/page-header'
import { DataTable } from '@/components/shared/data-table'
import { KPICard } from '@/components/shared/kpi-card'
import { ConfirmDialog } from '@/components/shared/confirm-dialog'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { Card, CardContent, CardHeader, CardTitle, CardDescription } from '@/components/ui/card'
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from '@/components/ui/table'
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from '@/components/ui/dialog'
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from '@/components/ui/select'
import { ColumnDef } from '@tanstack/react-table'
import { Plus, Gauge, Fuel, IndianRupee, Route, Camera, Pencil, Trash2, Loader2, Download, ShieldCheck, AlertTriangle } from 'lucide-react'
import { toast } from '@/lib/hooks/use-toast'
import { getErrorMessage } from '@/lib/utils/errors'
import { parseAmount, todayIST } from '@/lib/utils/validation'
import { formatCurrency, formatDate, formatNumber } from '@/lib/utils/formatting'
import { toCsv, downloadCsv } from '@/lib/utils/csv'
import { useUser } from '@/lib/hooks/use-user'
import {
  ODOMETER_BUCKET,
  dailyDistance,
  odometerPhotoPath,
  periodRange,
  summarizeByVehicle,
  type FuelPeriod,
} from '@/lib/fuel'

interface VehicleOption {
  id: string
  registration_number: string
  current_odometer: number | null
}

interface DriverOption {
  id: string
  full_name: string
}

const NO_DRIVER = '__none__'
const ALL_VEHICLES = '__all__'
const MAX_PHOTO_BYTES = 5 * 1024 * 1024

const PERIOD_LABELS: Record<FuelPeriod, string> = {
  daily: 'Daily',
  weekly: 'Weekly',
  monthly: 'Monthly',
}

const SELECT = '*, vehicles(registration_number), drivers(full_name)'

function emptyForm(date = todayIST()) {
  return {
    vehicle_id: '',
    driver_id: NO_DRIVER,
    log_date: date,
    opening_km: '',
    closing_km: '',
    diesel_litres: '',
    fuel_amount: '',
    remarks: '',
  }
}

export default function FuelTrackingPage() {
  const { user, can } = useUser()
  const canManage = can('MANAGE_FUEL')

  const [period, setPeriod] = useState<FuelPeriod>('daily')
  const [anchorDate, setAnchorDate] = useState(todayIST())
  const [vehicleFilter, setVehicleFilter] = useState(ALL_VEHICLES)

  const [logs, setLogs] = useState<any[]>([])
  const [loading, setLoading] = useState(true)
  const [vehicles, setVehicles] = useState<VehicleOption[]>([])
  const [drivers, setDrivers] = useState<DriverOption[]>([])

  const [isOpen, setIsOpen] = useState(false)
  const [editing, setEditing] = useState<any | null>(null)
  const [formData, setFormData] = useState(emptyForm())
  const [openingPhoto, setOpeningPhoto] = useState<File | null>(null)
  const [closingPhoto, setClosingPhoto] = useState<File | null>(null)
  const [submitting, setSubmitting] = useState(false)
  const [lastClosing, setLastClosing] = useState<number | null>(null)

  const [deleteTarget, setDeleteTarget] = useState<any | null>(null)
  const [deleting, setDeleting] = useState(false)

  const range = useMemo(() => periodRange(period, anchorDate), [period, anchorDate])

  const loadLogs = useCallback(async () => {
    try {
      setLoading(true)
      const supabase = createClient()
      let q = (supabase.from('vehicle_km_logs') as any)
        .select(SELECT)
        .gte('log_date', range.from)
        .lte('log_date', range.to)
        .order('log_date', { ascending: false })
      if (vehicleFilter !== ALL_VEHICLES) q = q.eq('vehicle_id', vehicleFilter)
      const { data, error } = await q
      if (error) throw error
      setLogs(data || [])
    } catch (err) {
      console.warn('Failed to load KM logs:', err)
      setLogs([])
      toast({ title: 'Could not load KM & fuel logs', description: getErrorMessage(err), variant: 'error' })
    } finally {
      setLoading(false)
    }
  }, [range.from, range.to, vehicleFilter])

  useEffect(() => {
    loadLogs()
  }, [loadLogs])

  useEffect(() => {
    const supabase = createClient()
    Promise.all([
      supabase.from('vehicles').select('id, registration_number, current_odometer').neq('status', 'inactive').order('registration_number'),
      supabase.from('drivers').select('id, full_name').eq('employment_status', 'active').order('full_name'),
    ]).then(([vRes, dRes]) => {
      if (vRes.error) {
        toast({ title: 'Could not load vehicles', description: getErrorMessage(vRes.error), variant: 'error' })
      }
      setVehicles(((vRes.data as any[]) || []).map(v => ({ ...v, current_odometer: v.current_odometer != null ? Number(v.current_odometer) : null })))
      setDrivers((dRes.data as any[]) || [])
    })
  }, [])

  // Prefill opening KM from the truck's previous closing reading.
  const onVehicleSelected = async (vehicleId: string, logDate: string) => {
    setFormData(f => ({ ...f, vehicle_id: vehicleId }))
    setLastClosing(null)
    try {
      const supabase = createClient()
      const { data } = await (supabase.from('vehicle_km_logs') as any)
        .select('closing_km, opening_km')
        .eq('vehicle_id', vehicleId)
        .lt('log_date', logDate)
        .order('log_date', { ascending: false })
        .limit(1)
      const prev = data?.[0]
      const fallback = vehicles.find(v => v.id === vehicleId)?.current_odometer ?? null
      const last = prev ? Number(prev.closing_km ?? prev.opening_km) : fallback
      setLastClosing(last)
      if (last != null) {
        setFormData(f => (f.vehicle_id === vehicleId && !f.opening_km ? { ...f, opening_km: String(last) } : f))
      }
    } catch {
      // Prefill is a convenience only.
    }
  }

  const openCreate = () => {
    setEditing(null)
    setFormData(emptyForm())
    setOpeningPhoto(null)
    setClosingPhoto(null)
    setLastClosing(null)
    setIsOpen(true)
  }

  const openEdit = (log: any) => {
    setEditing(log)
    setFormData({
      vehicle_id: log.vehicle_id,
      driver_id: log.driver_id || NO_DRIVER,
      log_date: log.log_date,
      opening_km: log.opening_km != null ? String(log.opening_km) : '',
      closing_km: log.closing_km != null ? String(log.closing_km) : '',
      diesel_litres: Number(log.diesel_litres) ? String(log.diesel_litres) : '',
      fuel_amount: Number(log.fuel_amount) ? String(log.fuel_amount) : '',
      remarks: log.remarks || '',
    })
    setOpeningPhoto(null)
    setClosingPhoto(null)
    setLastClosing(null)
    setIsOpen(true)
  }

  const pickPhoto = (setter: (f: File | null) => void) => (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0] || null
    if (file && !file.type.startsWith('image/')) {
      toast({ title: 'Photo must be an image', variant: 'error' })
      e.target.value = ''
      return setter(null)
    }
    if (file && file.size > MAX_PHOTO_BYTES) {
      toast({ title: 'Photo is too large', description: 'Maximum size is 5 MB.', variant: 'error' })
      e.target.value = ''
      return setter(null)
    }
    setter(file)
  }

  const handleSave = async (e: React.FormEvent) => {
    e.preventDefault()
    if (submitting) return
    if (!user) {
      toast({ title: 'Session expired', description: 'Please sign in again.', variant: 'error' })
      return
    }

    const opening = parseAmount(formData.opening_km)
    const closing = formData.closing_km.trim() === '' ? null : parseAmount(formData.closing_km)
    const diesel = formData.diesel_litres.trim() === '' ? 0 : parseAmount(formData.diesel_litres)
    const amount = formData.fuel_amount.trim() === '' ? 0 : parseAmount(formData.fuel_amount)

    if (!formData.vehicle_id) return toast({ title: 'Select a truck', variant: 'error' })
    if (!formData.log_date) return toast({ title: 'Select the date', variant: 'error' })
    if (formData.log_date > todayIST()) return toast({ title: 'Date cannot be in the future', variant: 'error' })
    if (Number.isNaN(opening) || opening < 0) return toast({ title: 'Enter a valid opening KM', variant: 'error' })
    if (closing !== null && (Number.isNaN(closing) || closing < opening)) {
      return toast({ title: 'Invalid closing KM', description: 'Closing KM must be equal to or more than opening KM.', variant: 'error' })
    }
    if (Number.isNaN(diesel) || diesel < 0) return toast({ title: 'Invalid diesel quantity', variant: 'error' })
    if (Number.isNaN(amount) || amount < 0) return toast({ title: 'Invalid fuel amount', variant: 'error' })
    if (amount > 0 && diesel <= 0) return toast({ title: 'Enter diesel litres for the fuel amount', variant: 'error' })

    // Odometer photo verification: each reading needs a photo.
    const hasOpeningPhoto = Boolean(openingPhoto || editing?.opening_photo_path)
    const hasClosingPhoto = Boolean(closingPhoto || editing?.closing_photo_path)
    if (!hasOpeningPhoto) return toast({ title: 'Opening odometer photo is required', variant: 'error' })
    if (closing !== null && !hasClosingPhoto) return toast({ title: 'Closing odometer photo is required', variant: 'error' })
    if (closing === null && closingPhoto) {
      return toast({ title: 'Enter the closing KM', description: 'A closing photo was chosen but closing KM is empty.', variant: 'error' })
    }
    // Column limits: NUMERIC(12,1) for KM, NUMERIC(8,2) litres, NUMERIC(15,2) amount
    if (opening > 99_999_999 || (closing ?? 0) > 99_999_999) return toast({ title: 'KM reading is too large', variant: 'error' })
    if (diesel > 999_999) return toast({ title: 'Diesel quantity is too large', variant: 'error' })
    if (amount > 9_999_999_999) return toast({ title: 'Fuel amount is too large', variant: 'error' })

    setSubmitting(true)
    const supabase = createClient()
    const uploaded: string[] = []
    try {
      const upload = async (file: File, kind: 'opening' | 'closing') => {
        const path = odometerPhotoPath(formData.vehicle_id, formData.log_date, kind, file.name)
        const { error } = await supabase.storage.from(ODOMETER_BUCKET).upload(path, file, { contentType: file.type, upsert: false })
        if (error) throw new Error(`Photo upload failed: ${error.message}`)
        uploaded.push(path)
        return path
      }
      const openingPath = openingPhoto ? await upload(openingPhoto, 'opening') : editing?.opening_photo_path ?? null
      const closingPath = closingPhoto ? await upload(closingPhoto, 'closing') : editing?.closing_photo_path ?? null

      const record = {
        vehicle_id: formData.vehicle_id,
        driver_id: formData.driver_id === NO_DRIVER ? null : formData.driver_id,
        log_date: formData.log_date,
        opening_km: opening,
        closing_km: closing,
        diesel_litres: diesel,
        fuel_amount: amount,
        opening_photo_path: openingPath,
        closing_photo_path: closing === null ? null : closingPath,
        remarks: formData.remarks.trim() || null,
      }

      const query = editing
        ? (supabase.from('vehicle_km_logs') as any).update(record).eq('id', editing.id).select(SELECT)
        : (supabase.from('vehicle_km_logs') as any).insert([{ ...record, created_by: user.id }]).select(SELECT)
      const { data, error } = await query
      if (error) {
        if (error.code === '23505') throw new Error('A log for this truck and date already exists. Edit that entry instead.')
        throw error
      }
      if (!data?.[0]) throw new Error('The log was not saved. Please try again.')

      // Replaced photos are no longer referenced.
      const stale = [
        openingPhoto && editing?.opening_photo_path,
        (closingPhoto || closing === null) && editing?.closing_photo_path,
      ].filter(Boolean) as string[]
      if (stale.length) await supabase.storage.from(ODOMETER_BUCKET).remove(stale)

      const dist = dailyDistance(data[0])
      toast({
        title: editing ? 'Daily log updated' : 'Daily log saved',
        description: `${data[0].vehicles?.registration_number || 'Truck'} on ${formatDate(formData.log_date)}${dist != null ? ` — ${formatNumber(dist)} km` : ' — closing KM pending'}.`,
        variant: 'success',
      })
      setIsOpen(false)
      await loadLogs()
    } catch (err) {
      if (uploaded.length) await supabase.storage.from(ODOMETER_BUCKET).remove(uploaded)
      toast({ title: 'Daily log NOT saved', description: getErrorMessage(err, 'Failed to save'), variant: 'error' })
    } finally {
      setSubmitting(false)
    }
  }

  const handleDelete = async () => {
    if (!deleteTarget) return
    setDeleting(true)
    try {
      const supabase = createClient()
      const { error } = await (supabase.from('vehicle_km_logs') as any).delete().eq('id', deleteTarget.id)
      if (error) throw error
      const photos = [deleteTarget.opening_photo_path, deleteTarget.closing_photo_path].filter(Boolean)
      if (photos.length) await supabase.storage.from(ODOMETER_BUCKET).remove(photos)
      toast({ title: 'Daily log deleted', variant: 'success' })
      setDeleteTarget(null)
      await loadLogs()
    } catch (err) {
      toast({ title: 'Could not delete log', description: getErrorMessage(err), variant: 'error' })
    } finally {
      setDeleting(false)
    }
  }

  const viewPhoto = async (path: string | null) => {
    if (!path) return
    const win = window.open('', '_blank')
    try {
      const supabase = createClient()
      const { data, error } = await supabase.storage.from(ODOMETER_BUCKET).createSignedUrl(path, 300)
      if (error || !data?.signedUrl) throw error || new Error('Photo not found')
      if (win) win.location.href = data.signedUrl
      else window.location.assign(data.signedUrl)
    } catch (err) {
      win?.close()
      toast({ title: 'Could not open photo', description: getErrorMessage(err), variant: 'error' })
    }
  }

  const summary = useMemo(() => summarizeByVehicle(logs), [logs])
  const totals = useMemo(() => {
    const km = summary.reduce((s, r) => s + r.total_km, 0)
    const litres = summary.reduce((s, r) => s + r.diesel_litres, 0)
    const amount = summary.reduce((s, r) => s + r.fuel_amount, 0)
    const mileageLitres = summary.reduce((s, r) => s + r.mileage_litres, 0)
    return { km, litres, amount, kmpl: mileageLitres > 0 ? km / mileageLitres : null }
  }, [summary])

  const rangeLabel = range.from === range.to ? formatDate(range.from) : `${formatDate(range.from)} – ${formatDate(range.to)}`

  const PhotoLink = ({ path, label }: { path: string | null; label: string }) =>
    path ? (
      <button
        type="button"
        onClick={() => viewPhoto(path)}
        className="inline-flex items-center gap-0.5 text-[11px] text-blue-700 hover:underline"
        aria-label={`View ${label} odometer photo`}
      >
        <Camera className="w-3 h-3" /> photo
      </button>
    ) : null

  const columns: ColumnDef<any>[] = [
    {
      accessorKey: 'log_date',
      header: 'Date & Truck',
      cell: ({ row }) => (
        <div>
          <span className="font-bold text-navy-950 block">{row.original.vehicles?.registration_number || '-'}</span>
          <span className="text-[11px] text-gray-500">{formatDate(row.original.log_date)} • {row.original.drivers?.full_name || 'No driver'}</span>
        </div>
      ),
    },
    {
      accessorKey: 'opening_km',
      header: 'Opening KM',
      cell: ({ row }) => (
        <div className="text-xs">
          <span className="font-semibold text-gray-900 block">{formatNumber(Number(row.original.opening_km))}</span>
          <PhotoLink path={row.original.opening_photo_path} label="opening" />
        </div>
      ),
    },
    {
      accessorKey: 'closing_km',
      header: 'Closing KM',
      cell: ({ row }) =>
        row.original.closing_km == null ? (
          <span className="text-[11px] font-semibold text-amber-700">Pending</span>
        ) : (
          <div className="text-xs">
            <span className="font-semibold text-gray-900 block">{formatNumber(Number(row.original.closing_km))}</span>
            <PhotoLink path={row.original.closing_photo_path} label="closing" />
          </div>
        ),
    },
    {
      id: 'distance',
      header: 'Distance',
      cell: ({ row }) => {
        const d = dailyDistance(row.original)
        return <span className="text-xs font-bold text-navy-900">{d == null ? '-' : `${formatNumber(d)} km`}</span>
      },
    },
    {
      accessorKey: 'diesel_litres',
      header: 'Diesel & Cost',
      cell: ({ row }) => (
        <div className="text-xs">
          <span className="font-semibold text-gray-900 block">{formatNumber(Number(row.original.diesel_litres))} L</span>
          <span className="text-[11px] text-gray-500">{formatCurrency(Number(row.original.fuel_amount))}</span>
        </div>
      ),
    },
    {
      id: 'verified',
      header: 'Photo Check',
      cell: ({ row }) => {
        const l = row.original
        const ok = Boolean(l.opening_photo_path) && (l.closing_km == null || Boolean(l.closing_photo_path))
        return ok ? (
          <span className="inline-flex items-center gap-1 text-[11px] font-semibold text-emerald-700"><ShieldCheck className="w-3.5 h-3.5" /> Verified</span>
        ) : (
          <span className="inline-flex items-center gap-1 text-[11px] font-semibold text-amber-700"><AlertTriangle className="w-3.5 h-3.5" /> Missing</span>
        )
      },
    },
    {
      id: 'actions',
      header: '',
      cell: ({ row }) =>
        canManage ? (
          <div className="flex items-center gap-1 justify-end">
            <Button variant="ghost" size="sm" className="h-7 px-2 text-xs" onClick={() => openEdit(row.original)} aria-label="Edit log">
              <Pencil className="w-3.5 h-3.5" />
            </Button>
            <Button variant="ghost" size="sm" className="h-7 px-2 text-xs text-red-600" onClick={() => setDeleteTarget(row.original)} aria-label="Delete log">
              <Trash2 className="w-3.5 h-3.5" />
            </Button>
          </div>
        ) : null,
    },
  ]

  const exportCsv = () => {
    const csv = toCsv(
      ['Truck', 'Days Logged', 'Total KM', 'Diesel (L)', 'Fuel Cost (INR)', 'Mileage (km/L)', 'Cost per KM (INR)'],
      summary.map(r => [r.registration_number, r.days, r.total_km, r.diesel_litres, r.fuel_amount, r.mileage_kmpl, r.cost_per_km]),
      [`Truck-wise mileage — ${PERIOD_LABELS[period]} (${range.from} to ${range.to})`]
    )
    downloadCsv(`truck_mileage_${period}_${range.from}.csv`, csv)
  }

  const editingDistance = (() => {
    const o = parseAmount(formData.opening_km)
    const c = parseAmount(formData.closing_km)
    return !Number.isNaN(o) && !Number.isNaN(c) && c >= o ? c - o : null
  })()
  const openingBelowLast = (() => {
    const o = parseAmount(formData.opening_km)
    return lastClosing != null && !Number.isNaN(o) && o < lastClosing
  })()

  return (
    <div className="space-y-6">
      <PageHeader
        title="Fuel & KM Log"
        description="Daily opening / closing odometer with photo proof, diesel filled, fuel expense and truck-wise mileage"
        actions={
          <div className="flex items-center gap-2">
            <Button variant="outline" size="sm" className="border-gray-300 text-xs" disabled={summary.length === 0} onClick={exportCsv}>
              <Download className="w-3.5 h-3.5 mr-1.5" />
              Export Mileage
            </Button>
            <Button
              size="sm"
              className="bg-navy-900 hover:bg-navy-950 text-white font-semibold text-xs"
              onClick={openCreate}
              disabled={!canManage}
              title={canManage ? undefined : 'Only Admin / Owner can record daily KM and fuel'}
            >
              <Plus className="w-4 h-4 mr-1.5" />
              Add Daily Log
            </Button>
          </div>
        }
      />

      {/* Filters */}
      <div className="flex flex-wrap items-end gap-3">
        <div className="flex items-center gap-1" role="group" aria-label="Report period">
          {(['daily', 'weekly', 'monthly'] as const).map(p => (
            <Button
              key={p}
              type="button"
              size="sm"
              variant={period === p ? 'default' : 'outline'}
              className={`text-xs ${period === p ? '' : 'border-gray-300'}`}
              aria-pressed={period === p}
              onClick={() => setPeriod(p)}
            >
              {PERIOD_LABELS[p]}
            </Button>
          ))}
        </div>
        <div className="space-y-1">
          <Label htmlFor="f-anchor" className="text-[11px] text-gray-500">{period === 'daily' ? 'Date' : period === 'weekly' ? 'Any day in week' : 'Any day in month'}</Label>
          <Input id="f-anchor" type="date" className="h-9 text-xs w-40" value={anchorDate} max={todayIST()} onChange={e => e.target.value && setAnchorDate(e.target.value)} />
        </div>
        <div className="space-y-1 w-48">
          <Label className="text-[11px] text-gray-500">Truck</Label>
          <Select value={vehicleFilter} onValueChange={setVehicleFilter}>
            <SelectTrigger className="h-9 text-xs"><SelectValue /></SelectTrigger>
            <SelectContent>
              <SelectItem value={ALL_VEHICLES}>All trucks</SelectItem>
              {vehicles.map(v => <SelectItem key={v.id} value={v.id}>{v.registration_number}</SelectItem>)}
            </SelectContent>
          </Select>
        </div>
        <p className="text-xs text-gray-500 pb-2">{rangeLabel}</p>
      </div>

      <div className="grid grid-cols-2 lg:grid-cols-4 gap-4">
        <KPICard title="Distance Covered" value={`${formatNumber(Math.round(totals.km * 10) / 10)} km`} subtitle={rangeLabel} icon={Route} />
        <KPICard title="Diesel Filled" value={`${formatNumber(Math.round(totals.litres * 100) / 100)} L`} subtitle={`${PERIOD_LABELS[period]} total`} icon={Fuel} />
        <KPICard title="Fuel Expense" value={formatCurrency(totals.amount)} subtitle="Also posted to Expenses" icon={IndianRupee} />
        <KPICard title="Average Mileage" value={totals.kmpl == null ? '-' : `${totals.kmpl.toFixed(2)} km/L`} subtitle="All trucks, this period" icon={Gauge} />
      </div>

      {/* Truck-wise mileage */}
      <Card className="border-gray-200/80 shadow-sm">
        <CardHeader className="pb-3">
          <CardTitle className="text-sm font-bold text-navy-950">Truck-wise Mileage</CardTitle>
          <CardDescription className="text-xs">{PERIOD_LABELS[period]} totals for {rangeLabel}</CardDescription>
        </CardHeader>
        <CardContent className="p-0 overflow-x-auto">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead className="text-xs uppercase">Truck</TableHead>
                <TableHead className="text-xs uppercase text-right">Days</TableHead>
                <TableHead className="text-xs uppercase text-right">Total KM</TableHead>
                <TableHead className="text-xs uppercase text-right">Diesel (L)</TableHead>
                <TableHead className="text-xs uppercase text-right">Fuel Cost</TableHead>
                <TableHead className="text-xs uppercase text-right">Mileage</TableHead>
                <TableHead className="text-xs uppercase text-right">Cost / KM</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {summary.length === 0 ? (
                <TableRow>
                  <TableCell colSpan={7} className="text-center text-xs text-gray-500 py-6">
                    {loading ? 'Loading…' : 'No logs recorded for this period.'}
                  </TableCell>
                </TableRow>
              ) : (
                summary.map(r => (
                  <TableRow key={r.vehicle_id}>
                    <TableCell className="text-xs font-bold text-navy-950">{r.registration_number}</TableCell>
                    <TableCell className="text-xs text-right">{r.days}</TableCell>
                    <TableCell className="text-xs text-right">{formatNumber(r.total_km)}</TableCell>
                    <TableCell className="text-xs text-right">{formatNumber(r.diesel_litres)}</TableCell>
                    <TableCell className="text-xs text-right">{formatCurrency(r.fuel_amount)}</TableCell>
                    <TableCell className="text-xs text-right font-semibold">{r.mileage_kmpl == null ? '-' : `${r.mileage_kmpl.toFixed(2)} km/L`}</TableCell>
                    <TableCell className="text-xs text-right">{r.cost_per_km == null ? '-' : formatCurrency(r.cost_per_km)}</TableCell>
                  </TableRow>
                ))
              )}
            </TableBody>
          </Table>
        </CardContent>
      </Card>

      <DataTable
        columns={columns}
        data={logs}
        loading={loading}
        emptyTitle="No daily logs for this period"
        emptyDescription="Opening / closing KM, diesel and fuel entries will show up here."
      />

      {/* Add / edit daily log */}
      <Dialog open={isOpen} onOpenChange={(o) => !submitting && setIsOpen(o)}>
        <DialogContent className="max-w-2xl max-h-[90vh] overflow-y-auto">
          <DialogHeader>
            <DialogTitle className="text-lg font-bold text-navy-950">{editing ? 'Edit Daily Log' : 'Add Daily Log'}</DialogTitle>
            <DialogDescription className="text-xs text-gray-500">
              Enter opening KM in the morning; add closing KM later by editing the entry. Each reading needs an odometer photo.
            </DialogDescription>
          </DialogHeader>
          <form onSubmit={handleSave} className="space-y-4 pt-2">
            <div className="grid grid-cols-1 sm:grid-cols-3 gap-3">
              <div className="space-y-1">
                <Label className="text-xs font-semibold">Truck *</Label>
                <Select
                  value={formData.vehicle_id}
                  onValueChange={(val) => onVehicleSelected(val, formData.log_date)}
                  disabled={Boolean(editing)}
                >
                  <SelectTrigger><SelectValue placeholder={vehicles.length ? 'Select truck' : 'No vehicles'} /></SelectTrigger>
                  <SelectContent>
                    {vehicles.map(v => <SelectItem key={v.id} value={v.id}>{v.registration_number}</SelectItem>)}
                  </SelectContent>
                </Select>
              </div>
              <div className="space-y-1">
                <Label htmlFor="k-date" className="text-xs font-semibold">Date *</Label>
                <Input
                  id="k-date"
                  type="date"
                  required
                  max={todayIST()}
                  disabled={Boolean(editing)}
                  value={formData.log_date}
                  onChange={(e) => {
                    const date = e.target.value
                    setFormData(f => ({ ...f, log_date: date, opening_km: '' }))
                    // Re-derive the opening KM prefill from the truck's previous day.
                    if (formData.vehicle_id && date) onVehicleSelected(formData.vehicle_id, date)
                  }}
                />
              </div>
              <div className="space-y-1">
                <Label className="text-xs font-semibold">Driver</Label>
                <Select value={formData.driver_id} onValueChange={(val) => setFormData({ ...formData, driver_id: val })}>
                  <SelectTrigger><SelectValue /></SelectTrigger>
                  <SelectContent>
                    <SelectItem value={NO_DRIVER}>No driver</SelectItem>
                    {drivers.map(d => <SelectItem key={d.id} value={d.id}>{d.full_name}</SelectItem>)}
                  </SelectContent>
                </Select>
              </div>
            </div>

            <div className="grid grid-cols-1 sm:grid-cols-2 gap-3 rounded-lg border border-gray-200 p-3">
              <div className="space-y-1">
                <Label htmlFor="k-open" className="text-xs font-semibold">Opening KM *</Label>
                <Input id="k-open" type="number" min="0" step="0.1" required value={formData.opening_km}
                  onChange={(e) => setFormData({ ...formData, opening_km: e.target.value })} />
                {openingBelowLast && (
                  <p className="text-[11px] text-amber-700">Lower than the last reading ({formatNumber(lastClosing!)} km). Please double-check.</p>
                )}
              </div>
              <div className="space-y-1">
                <Label htmlFor="k-open-photo" className="text-xs font-semibold">
                  Opening Odometer Photo {editing?.opening_photo_path ? '(replace)' : '*'}
                </Label>
                <Input id="k-open-photo" type="file" accept="image/*" capture="environment" className="text-xs" onChange={pickPhoto(setOpeningPhoto)} />
              </div>
              <div className="space-y-1">
                <Label htmlFor="k-close" className="text-xs font-semibold">Closing KM</Label>
                <Input id="k-close" type="number" min="0" step="0.1" placeholder="Leave blank until end of day" value={formData.closing_km}
                  onChange={(e) => setFormData({ ...formData, closing_km: e.target.value })} />
                <p className="text-[11px] text-gray-500">
                  Distance: <span className="font-semibold text-navy-900">{editingDistance == null ? '-' : `${formatNumber(Math.round(editingDistance * 10) / 10)} km`}</span>
                </p>
              </div>
              <div className="space-y-1">
                <Label htmlFor="k-close-photo" className="text-xs font-semibold">
                  Closing Odometer Photo {editing?.closing_photo_path ? '(replace)' : formData.closing_km.trim() ? '*' : ''}
                </Label>
                <Input id="k-close-photo" type="file" accept="image/*" capture="environment" className="text-xs" onChange={pickPhoto(setClosingPhoto)} />
              </div>
            </div>

            <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
              <div className="space-y-1">
                <Label htmlFor="k-diesel" className="text-xs font-semibold">Diesel Filled (Litres)</Label>
                <Input id="k-diesel" type="number" min="0" step="0.01" placeholder="0" value={formData.diesel_litres}
                  onChange={(e) => setFormData({ ...formData, diesel_litres: e.target.value })} />
              </div>
              <div className="space-y-1">
                <Label htmlFor="k-amount" className="text-xs font-semibold">Fuel Amount (₹)</Label>
                <Input id="k-amount" type="number" min="0" step="0.01" placeholder="0" value={formData.fuel_amount}
                  onChange={(e) => setFormData({ ...formData, fuel_amount: e.target.value })} />
              </div>
            </div>

            <div className="space-y-1">
              <Label htmlFor="k-remarks" className="text-xs font-semibold">Remarks</Label>
              <Input id="k-remarks" placeholder="e.g. Filled at HP pump, Bhiwandi" value={formData.remarks}
                onChange={(e) => setFormData({ ...formData, remarks: e.target.value })} />
            </div>

            <DialogFooter className="pt-2">
              <Button type="button" variant="outline" onClick={() => setIsOpen(false)} disabled={submitting}>Cancel</Button>
              <Button type="submit" disabled={submitting} className="bg-navy-900 hover:bg-navy-950 text-white font-semibold flex items-center gap-1.5">
                {submitting ? (<><Loader2 className="w-4 h-4 animate-spin" /><span>Saving...</span></>) : <span>Save Daily Log</span>}
              </Button>
            </DialogFooter>
          </form>
        </DialogContent>
      </Dialog>

      <ConfirmDialog
        open={Boolean(deleteTarget)}
        onOpenChange={(o) => !o && setDeleteTarget(null)}
        title="Delete daily log?"
        description="This removes the KM entry, its odometer photos, and the linked fuel expense. This cannot be undone."
        confirmLabel="Delete"
        variant="destructive"
        loading={deleting}
        onConfirm={handleDelete}
      />
    </div>
  )
}
