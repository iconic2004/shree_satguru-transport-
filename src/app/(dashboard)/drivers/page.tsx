'use client'

import { useState, useEffect } from 'react'
import { createClient } from '@/lib/supabase/client'
import { PageHeader } from '@/components/shared/page-header'
import { DataTable } from '@/components/shared/data-table'
import { StatusBadge } from '@/components/shared/status-badge'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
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
import { Plus, Phone, Truck } from 'lucide-react'
import { formatCurrency, formatDate } from '@/lib/utils/formatting'
import { toast } from '@/lib/hooks/use-toast'
import { getErrorMessage } from '@/lib/utils/errors'
import { parseAmount } from '@/lib/utils/validation'
import { useUser } from '@/lib/hooks/use-user'
import { RowActions, isInUseError } from '@/components/shared/row-actions'
import { ConfirmDialog } from '@/components/shared/confirm-dialog'
import Link from 'next/link'

interface DriverItem {
  id: string
  full_name: string
  phone: string
  licence_number: string
  licence_class: string
  licence_expiry: string
  salary_type: string
  monthly_salary: number | null
  daily_wage: number | null
  trip_rate: number | null
  assigned_vehicle_id: string | null
  assigned_vehicle: string
  employment_status: string
}

type EmploymentStatus = 'active' | 'on_leave' | 'inactive' | 'terminated'

const EMPLOYMENT_STATUS_LABELS: Record<EmploymentStatus, string> = {
  active: 'Active',
  on_leave: 'On Leave',
  inactive: 'Inactive',
  terminated: 'Terminated',
}

const DRIVER_SELECT = '*, vehicles!fk_drivers_assigned_vehicle(registration_number)'

// Tables whose rows point at a driver; any match means the driver has history.
const DRIVER_REFERENCE_TABLES = [
  'dispatches',
  'deliveries',
  'driver_attendance',
  'payroll_entries',
  'staff_advances',
  'vehicle_km_logs',
  'expenses',
] as const

function toDriverRow(d: any): DriverItem {
  return { ...d, assigned_vehicle: d.vehicles?.registration_number || '' }
}

const EMPTY_FORM = {
  full_name: '',
  phone: '',
  licence_number: '',
  licence_class: 'Heavy Transport (HMV)',
  licence_expiry: '',
  salary_type: 'monthly',
  rate_amount: '',
  assigned_vehicle: '',
  employment_status: 'active' as EmploymentStatus,
}

export default function DriversPage() {
  const [drivers, setDrivers] = useState<DriverItem[]>([])
  const [loading, setLoading] = useState(true)

  const [vehicleOptions, setVehicleOptions] = useState<Array<{ id: string; registration_number: string }>>([])

  const loadVehicleOptions = async () => {
    // Only trucks not already given to another driver
    const { data, error } = await createClient()
      .from('vehicles')
      .select('id, registration_number')
      .is('assigned_driver_id', null)
      .neq('status', 'inactive')
      .order('registration_number')
    if (error) {
      console.warn('Failed to load vehicle options:', error)
      return
    }
    setVehicleOptions((data as any) || [])
  }

  const loadDrivers = async () => {
    try {
      const supabase = createClient()
      const [driversRes] = await Promise.all([
        supabase
          .from('drivers')
          .select(DRIVER_SELECT)
          .order('created_at', { ascending: false }),
        loadVehicleOptions(),
      ])

      if (driversRes.error) throw driversRes.error
      setDrivers((driversRes.data || []).map(toDriverRow))
    } catch (err) {
      console.warn('Failed to load drivers:', err)
      setDrivers([])
      toast({ title: 'Could not load drivers', description: getErrorMessage(err), variant: 'error' })
    } finally {
      setLoading(false)
    }
  }

  // Load once on mount; later reloads are triggered explicitly after saves.
  useEffect(() => {
    loadDrivers()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])

  const [isOpen, setIsOpen] = useState(false)
  const [submitting, setSubmitting] = useState(false)
  const { can } = useUser()
  const canManage = can('MANAGE_DRIVERS')
  const [formData, setFormData] = useState(EMPTY_FORM)
  const [editingId, setEditingId] = useState<string | null>(null)
  // mode 'delete' = no history; 'deactivate' = has trips, attendance, payroll etc.
  const [removeTarget, setRemoveTarget] = useState<{ row: DriverItem; mode: 'delete' | 'deactivate' } | null>(null)
  const [removing, setRemoving] = useState(false)

  const editingDriver = editingId ? drivers.find(d => d.id === editingId) : undefined
  // In edit mode the driver's current truck must stay selectable.
  const vehicleChoices =
    editingDriver?.assigned_vehicle_id && !vehicleOptions.some(v => v.id === editingDriver.assigned_vehicle_id)
      ? [
          { id: editingDriver.assigned_vehicle_id, registration_number: editingDriver.assigned_vehicle || 'Current vehicle' },
          ...vehicleOptions,
        ]
      : vehicleOptions

  const openCreate = () => {
    setEditingId(null)
    setFormData(EMPTY_FORM)
    setIsOpen(true)
  }

  const openEdit = (d: DriverItem) => {
    const rate =
      d.salary_type === 'monthly' ? d.monthly_salary : d.salary_type === 'daily' ? d.daily_wage : d.trip_rate
    const status = (Object.keys(EMPLOYMENT_STATUS_LABELS) as EmploymentStatus[]).includes(d.employment_status as EmploymentStatus)
      ? (d.employment_status as EmploymentStatus)
      : 'active'
    setEditingId(d.id)
    setFormData({
      full_name: d.full_name || '',
      phone: d.phone || '',
      licence_number: d.licence_number || '',
      licence_class: d.licence_class || EMPTY_FORM.licence_class,
      licence_expiry: d.licence_expiry || '',
      salary_type: d.salary_type || 'monthly',
      rate_amount: rate == null ? '' : String(rate),
      assigned_vehicle: d.assigned_vehicle_id || '',
      employment_status: status,
    })
    setIsOpen(true)
  }

  // Deleting a driver with history would either fail (dispatches/deliveries)
  // or silently wipe attendance, so such drivers are set inactive instead.
  const askRemove = async (d: DriverItem) => {
    try {
      const supabase = createClient()
      const counts = await Promise.all(
        DRIVER_REFERENCE_TABLES.map(async table => {
          const { count, error } = await (supabase.from(table) as any)
            .select('id', { count: 'exact', head: true })
            .eq('driver_id', d.id)
          // A table this role cannot read counts as "may have history".
          return error ? 1 : count ?? 0
        })
      )
      setRemoveTarget({ row: d, mode: counts.some(n => n > 0) ? 'deactivate' : 'delete' })
    } catch (err) {
      toast({ title: 'Could not check driver history', description: getErrorMessage(err), variant: 'error' })
    }
  }

  const handleRemove = async () => {
    if (!removeTarget || removing) return
    setRemoving(true)
    const { row, mode } = removeTarget
    try {
      const supabase = createClient()
      if (mode === 'delete') {
        const { data, error } = await (supabase.from('drivers') as any).delete().eq('id', row.id).select('id')
        if (error) throw error
        if (!data?.length) throw new Error('You do not have permission to change this driver.')
        setDrivers(prev => prev.filter(d => d.id !== row.id))
      } else {
        const { data, error } = await (supabase.from('drivers') as any)
          .update({ employment_status: 'inactive', assigned_vehicle_id: null })
          .eq('id', row.id)
          .select(DRIVER_SELECT)
        if (error) throw error
        if (!data?.[0]) throw new Error('You do not have permission to change this driver.')
        setDrivers(prev => prev.map(d => (d.id === row.id ? toDriverRow(data[0]) : d)))
      }
      // A freed truck becomes available to other drivers.
      if (row.assigned_vehicle_id) await loadVehicleOptions()
      toast({ title: mode === 'delete' ? 'Driver deleted' : 'Driver set inactive', variant: 'success' })
      setRemoveTarget(null)
    } catch (err) {
      toast({
        title: 'Could not remove driver',
        description: isInUseError(err)
          ? 'This driver is still referenced by other records. Set the driver inactive instead.'
          : getErrorMessage(err),
        variant: 'error',
      })
    } finally {
      setRemoving(false)
    }
  }

  const reactivate = async (d: DriverItem) => {
    const { data, error } = await (createClient().from('drivers') as any)
      .update({ employment_status: 'active' })
      .eq('id', d.id)
      .select(DRIVER_SELECT)
    if (error || !data?.[0]) {
      toast({ title: 'Could not reactivate driver', description: getErrorMessage(error, 'Permission denied'), variant: 'error' })
      return
    }
    setDrivers(prev => prev.map(x => (x.id === d.id ? toDriverRow(data[0]) : x)))
    toast({ title: 'Driver reactivated', variant: 'success' })
  }

  const handleCreate = async (e: React.FormEvent) => {
    e.preventDefault()
    if (submitting) return

    const rate = parseAmount(formData.rate_amount)
    if (!formData.full_name.trim() || !formData.phone.trim() || !formData.licence_number.trim()) {
      toast({ title: 'Missing details', description: 'Name, phone and licence number are required.', variant: 'error' })
      return
    }
    if (Number.isNaN(rate) || rate < 0) {
      toast({ title: 'Invalid rate', description: 'Enter the salary / wage / trip rate as a number.', variant: 'error' })
      return
    }

    setSubmitting(true)
    try {
      const supabase = createClient()
      const status: EmploymentStatus = editingId ? formData.employment_status : 'active'
      // Inactive / terminated drivers should not keep a truck.
      const vehicleId = status === 'inactive' || status === 'terminated' ? null : formData.assigned_vehicle || null
      const newRecord = {
        full_name: formData.full_name.trim(),
        phone: formData.phone.trim(),
        licence_number: formData.licence_number.trim().toUpperCase(),
        licence_class: formData.licence_class,
        licence_expiry: formData.licence_expiry || null,
        salary_type: formData.salary_type,
        monthly_salary: formData.salary_type === 'monthly' ? rate : null,
        daily_wage: formData.salary_type === 'daily' ? rate : null,
        trip_rate: formData.salary_type === 'trip_based' ? rate : null,
        employment_status: status,
        assigned_vehicle_id: vehicleId,
      }

      const query = editingId
        ? (supabase.from('drivers') as any).update(newRecord).eq('id', editingId).select(DRIVER_SELECT)
        : (supabase.from('drivers') as any).insert([newRecord]).select(DRIVER_SELECT)
      const { data, error } = await query
      if (error) throw error
      if (!data?.[0]) throw new Error('The driver was not saved. You may not have permission.')

      const saved = toDriverRow(data[0])
      setDrivers(prev => (editingId ? prev.map(d => (d.id === editingId ? saved : d)) : [saved, ...prev]))
      // Truck assignments changed, so refresh the list of free trucks.
      await loadVehicleOptions()
      toast({
        title: editingId ? 'Driver Updated' : 'Driver Enrolled',
        description: `${newRecord.full_name} ${editingId ? 'updated' : 'registered'} successfully.`,
        variant: 'success',
      })
      setFormData(EMPTY_FORM)
      setEditingId(null)
      setIsOpen(false)
    } catch (err) {
      toast({
        title: editingId ? 'Error updating driver' : 'Error adding driver',
        description: getErrorMessage(err, 'Failed to save to database'),
        variant: 'error',
      })
    } finally {
      setSubmitting(false)
    }
  }

  const columns: ColumnDef<any>[] = [
    {
      accessorKey: 'full_name',
      header: 'Driver Name & Phone',
      cell: ({ row }) => (
        <div>
          <span className="font-bold text-navy-950 block">{row.original.full_name}</span>
          <span className="text-[11px] text-gray-500 flex items-center gap-1">
            <Phone className="w-3 h-3" /> {row.original.phone}
          </span>
        </div>
      ),
    },
    {
      accessorKey: 'licence_number',
      header: 'Licence No & Expiry',
      cell: ({ row }) => (
        <div>
          <span className="font-mono text-xs font-semibold text-gray-900 block">
            {row.original.licence_number}
          </span>
          <span className="text-[11px] text-gray-500">
            {row.original.licence_class} • Exp: {formatDate(row.original.licence_expiry)}
          </span>
        </div>
      ),
    },
    {
      accessorKey: 'assigned_vehicle',
      header: 'Assigned Vehicle',
      cell: ({ row }) => (
        <span className="font-bold text-navy-800 text-xs flex items-center gap-1 bg-navy-50 px-2.5 py-1 rounded-md border border-navy-200 w-fit">
          <Truck className="w-3.5 h-3.5 text-navy-600" />
          {row.original.assigned_vehicle || 'Floating'}
        </span>
      ),
    },
    {
      accessorKey: 'salary_type',
      header: 'Payment Structure',
      cell: ({ row }) => {
        const type = row.original.salary_type
        const amount =
          type === 'monthly'
            ? `${formatCurrency(row.original.monthly_salary)} / mo`
            : type === 'daily'
            ? `${formatCurrency(row.original.daily_wage)} / day`
            : `${formatCurrency(row.original.trip_rate)} / trip`
        return (
          <div>
            <span className="text-xs font-bold text-gray-900 block">{amount}</span>
            <span className="text-[10px] text-gray-500 uppercase tracking-wider">{type}</span>
          </div>
        )
      },
    },
    {
      accessorKey: 'employment_status',
      header: 'Status',
      cell: ({ row }) => (
        <StatusBadge
          status={row.original.employment_status}
          colors={{
            active: 'bg-emerald-50 text-emerald-800 border-emerald-200',
            on_leave: 'bg-amber-50 text-amber-800 border-amber-200',
            inactive: 'bg-gray-100 text-gray-800 border-gray-200',
            terminated: 'bg-rose-50 text-rose-800 border-rose-200',
          }}
        />
      ),
    },
    {
      id: 'ledger',
      header: 'Ledger',
      cell: () => (
        <Button asChild variant="outline" size="sm" className="h-7 text-xs">
          <Link href="/staff/advances">View Ledger</Link>
        </Button>
      ),
    },
    {
      id: 'actions',
      header: '',
      cell: ({ row }) => {
        if (!canManage) return null
        const d: DriverItem = row.original
        const isOff = d.employment_status === 'inactive' || d.employment_status === 'terminated'
        return isOff ? (
          <div className="flex items-center gap-1 justify-end">
            <RowActions label={d.full_name} onEdit={() => openEdit(d)} />
            <Button variant="outline" size="sm" className="h-7 text-xs" onClick={() => reactivate(d)}>Reactivate</Button>
          </div>
        ) : (
          <RowActions label={d.full_name} onEdit={() => openEdit(d)} onDelete={() => askRemove(d)} deleteTitle="Remove" />
        )
      },
    },
  ]

  return (
    <div className="space-y-6">
      <PageHeader
        title="Driver Roster & Register"
        description="Heavy & commercial drivers, licences, assigned vehicles, trip allowances and salary structures"
        actions={
          <Button
            size="sm"
            className="bg-navy-900 hover:bg-navy-950 text-white font-semibold text-xs"
            onClick={openCreate}
            disabled={!canManage}
            title={canManage ? undefined : 'You do not have permission to add records here'}
          >
            <Plus className="w-4 h-4 mr-1.5" />
            Register Driver
          </Button>
        }
      />

      <DataTable
        columns={columns}
        data={drivers}
        loading={loading}
        searchColumn="full_name"
        searchPlaceholder="Search driver name or licence no..."
      />

      <Dialog
        open={isOpen}
        onOpenChange={(open) => {
          if (submitting) return
          setIsOpen(open)
          if (!open) setEditingId(null)
        }}
      >
        <DialogContent className="max-w-md">
          <DialogHeader>
            <DialogTitle className="text-lg font-bold text-navy-950">{editingId ? 'Edit Driver' : 'Register New Driver'}</DialogTitle>
            <DialogDescription className="text-xs text-gray-500">
              {editingId
                ? 'Update licence details, salary terms, assigned truck or employment status.'
                : 'Add commercial driver with licence details and agreed salary terms.'}
            </DialogDescription>
          </DialogHeader>
          <form onSubmit={handleCreate} className="space-y-3 pt-2">
            <div className="space-y-1">
              <Label className="text-xs font-semibold">Full Name *</Label>
              <Input
                required
                placeholder="e.g. Driver Full Name"
                value={formData.full_name}
                onChange={(e) => setFormData({ ...formData, full_name: e.target.value })}
              />
            </div>
            <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
              <div className="space-y-1">
                <Label className="text-xs font-semibold">Phone Number *</Label>
                <Input
                  required
                  placeholder="+91 97654 32100"
                  value={formData.phone}
                  onChange={(e) => setFormData({ ...formData, phone: e.target.value })}
                />
              </div>
              <div className="space-y-1">
                <Label className="text-xs font-semibold">Licence Number *</Label>
                <Input
                  required
                  placeholder="MH0420180045612"
                  value={formData.licence_number}
                  onChange={(e) => setFormData({ ...formData, licence_number: e.target.value })}
                />
              </div>
            </div>
            <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
              <div className="space-y-1">
                <Label className="text-xs font-semibold">Licence Class</Label>
                <Select
                  value={formData.licence_class}
                  onValueChange={(val) => setFormData({ ...formData, licence_class: val })}
                >
                  <SelectTrigger>
                    <SelectValue />
                  </SelectTrigger>
                  <SelectContent>
                    <SelectItem value="Heavy Transport (HMV)">Heavy Transport (HMV)</SelectItem>
                    <SelectItem value="Medium Goods Vehicle">Medium Goods Vehicle</SelectItem>
                    <SelectItem value="Light Motor Vehicle (LMV)">Light Motor Vehicle (LMV)</SelectItem>
                    {![
                      'Heavy Transport (HMV)',
                      'Medium Goods Vehicle',
                      'Light Motor Vehicle (LMV)',
                    ].includes(formData.licence_class) && (
                      <SelectItem value={formData.licence_class}>{formData.licence_class}</SelectItem>
                    )}
                  </SelectContent>
                </Select>
              </div>
              <div className="space-y-1">
                <Label className="text-xs font-semibold">Licence Expiry</Label>
                <Input
                  type="date"
                  value={formData.licence_expiry}
                  onChange={(e) => setFormData({ ...formData, licence_expiry: e.target.value })}
                />
              </div>
            </div>
            <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
              <div className="space-y-1">
                <Label className="text-xs font-semibold">Payment Structure</Label>
                <Select
                  value={formData.salary_type}
                  onValueChange={(val) => setFormData({ ...formData, salary_type: val })}
                >
                  <SelectTrigger>
                    <SelectValue />
                  </SelectTrigger>
                  <SelectContent>
                    <SelectItem value="monthly">Monthly Fixed Salary</SelectItem>
                    <SelectItem value="daily">Daily Wage</SelectItem>
                    <SelectItem value="trip_based">Trip-Based Rate</SelectItem>
                  </SelectContent>
                </Select>
              </div>
              <div className="space-y-1">
                <Label className="text-xs font-semibold">Rate Amount (₹)</Label>
                <Input
                  type="number"
                  placeholder="25000"
                  value={formData.rate_amount}
                  onChange={(e) => setFormData({ ...formData, rate_amount: e.target.value })}
                />
              </div>
            </div>
            <div className={editingId ? 'grid grid-cols-1 sm:grid-cols-2 gap-3' : ''}>
              <div className="space-y-1">
                <Label className="text-xs font-semibold">Assigned Truck</Label>
                <Select
                  value={formData.assigned_vehicle || 'none'}
                  onValueChange={(val) => setFormData({ ...formData, assigned_vehicle: val === 'none' ? '' : val })}
                >
                  <SelectTrigger>
                    <SelectValue placeholder="Select vehicle" />
                  </SelectTrigger>
                  <SelectContent>
                    <SelectItem value="none">{editingId ? 'No vehicle' : 'Not assigned'}</SelectItem>
                    {vehicleChoices.map(v => (
                      <SelectItem key={v.id} value={v.id}>{v.registration_number}</SelectItem>
                    ))}
                  </SelectContent>
                </Select>
              </div>
              {editingId && (
                <div className="space-y-1">
                  <Label className="text-xs font-semibold">Employment Status</Label>
                  <Select
                    value={formData.employment_status}
                    onValueChange={(val) => setFormData({ ...formData, employment_status: val as EmploymentStatus })}
                  >
                    <SelectTrigger>
                      <SelectValue />
                    </SelectTrigger>
                    <SelectContent>
                      {(Object.keys(EMPLOYMENT_STATUS_LABELS) as EmploymentStatus[]).map(s => (
                        <SelectItem key={s} value={s}>{EMPLOYMENT_STATUS_LABELS[s]}</SelectItem>
                      ))}
                    </SelectContent>
                  </Select>
                </div>
              )}
            </div>
            {editingId && (formData.employment_status === 'inactive' || formData.employment_status === 'terminated') && formData.assigned_vehicle && (
              <p className="text-[11px] text-amber-700">The assigned truck will be released when this driver is saved as {EMPLOYMENT_STATUS_LABELS[formData.employment_status].toLowerCase()}.</p>
            )}
            <DialogFooter className="pt-2">
              <Button type="button" variant="outline" disabled={submitting} onClick={() => { setIsOpen(false); setEditingId(null) }}>
                Cancel
              </Button>
              <Button type="submit" disabled={submitting} className="bg-navy-900 hover:bg-navy-950 text-white font-semibold">
                {editingId ? 'Save Changes' : 'Enroll Driver'}
              </Button>
            </DialogFooter>
          </form>
        </DialogContent>
      </Dialog>

      <ConfirmDialog
        open={Boolean(removeTarget)}
        onOpenChange={(o) => !o && !removing && setRemoveTarget(null)}
        title={removeTarget?.mode === 'delete' ? 'Delete driver?' : 'Set driver inactive?'}
        description={
          removeTarget?.mode === 'delete'
            ? 'This driver has no trips, attendance, payroll, advances or expenses on record and will be deleted permanently.'
            : 'This driver has trips, attendance, payroll or other records, so they will be marked inactive (and their truck released) instead of deleted. You can reactivate them later.'
        }
        confirmLabel={removeTarget?.mode === 'delete' ? 'Delete' : 'Set inactive'}
        variant="destructive"
        loading={removing}
        onConfirm={handleRemove}
      />
    </div>
  )
}
