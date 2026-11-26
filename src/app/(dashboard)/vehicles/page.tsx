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
import { Plus, Gauge, Fuel } from 'lucide-react'
import { formatNumber, formatDate } from '@/lib/utils/formatting'
import { toast } from '@/lib/hooks/use-toast'
import { getErrorMessage } from '@/lib/utils/errors'
import { parseAmount } from '@/lib/utils/validation'
import { useUser } from '@/lib/hooks/use-user'
import { RowActions, isInUseError } from '@/components/shared/row-actions'
import { ConfirmDialog } from '@/components/shared/confirm-dialog'

const VEHICLE_SELECT = '*, drivers!vehicles_assigned_driver_id_fkey(full_name)'

// Statuses the user may pick; 'assigned' / 'on_trip' are driven by trips.
type EditableStatus = 'available' | 'under_maintenance' | 'inactive'

const STATUS_LABELS: Record<string, string> = {
  available: 'Available',
  assigned: 'Assigned',
  on_trip: 'On Trip',
  under_maintenance: 'Under Maintenance',
  inactive: 'Inactive',
}

const EDITABLE_STATUSES: EditableStatus[] = ['available', 'under_maintenance', 'inactive']

// Tables whose rows point at a vehicle; any match means the vehicle has history.
const VEHICLE_REFERENCE_TABLES = [
  'dispatches',
  'deliveries',
  'loading_unloading_operations',
  'expenses',
  'fuel_logs',
  'vehicle_km_logs',
  'vehicle_maintenance',
] as const

function toRow(v: any) {
  return {
    ...v,
    make_model: `${v.make || ''} ${v.model || ''}`.trim() || '-',
    assigned_driver: v.drivers?.full_name || 'Unassigned',
  }
}

function saveErrorMessage(err: unknown) {
  return (err as { code?: string } | null)?.code === '23505'
    ? 'A vehicle with this registration number already exists'
    : getErrorMessage(err, 'Failed to save to database')
}

const EMPTY_FORM = {
  registration_number: '',
  vehicle_type: 'truck',
  make_model: '',
  cargo_capacity_kg: '',
  fuel_type: 'diesel',
  current_odometer: '',
  insurance_expiry: '',
  fitness_expiry: '',
  puc_expiry: '',
  status: 'available',
}

export default function VehiclesPage() {
  const [vehicles, setVehicles] = useState<any[]>([])
  const [loading, setLoading] = useState(true)

  const loadVehicles = async () => {
    try {
      const supabase = createClient()
      const { data, error } = await supabase
        .from('vehicles')
        .select(VEHICLE_SELECT)
        .order('created_at', { ascending: false })

      if (error) throw error
      setVehicles((data || []).map(toRow))
    } catch (err) {
      console.warn('Failed to load vehicles:', err)
      setVehicles([])
      toast({ title: 'Could not load vehicles', description: getErrorMessage(err), variant: 'error' })
    } finally {
      setLoading(false)
    }
  }

  useEffect(() => {
    loadVehicles()
  }, [])

  const [isOpen, setIsOpen] = useState(false)
  const [submitting, setSubmitting] = useState(false)
  const { can } = useUser()
  const canManage = can('MANAGE_VEHICLES')
  const [formData, setFormData] = useState(EMPTY_FORM)
  const [editingId, setEditingId] = useState<string | null>(null)
  // mode 'delete' = no history; 'deactivate' = has trips, fuel, maintenance etc.
  const [removeTarget, setRemoveTarget] = useState<{ row: any; mode: 'delete' | 'deactivate' } | null>(null)
  const [removing, setRemoving] = useState(false)

  // 'assigned' / 'on_trip' are controlled by trips, so they are shown read-only.
  const statusLocked = Boolean(editingId) && !EDITABLE_STATUSES.includes(formData.status as EditableStatus)

  const openCreate = () => {
    setEditingId(null)
    setFormData(EMPTY_FORM)
    setIsOpen(true)
  }

  const openEdit = (v: any) => {
    setEditingId(v.id)
    setFormData({
      registration_number: v.registration_number || '',
      vehicle_type: v.vehicle_type || 'truck',
      // Create splits on the first space (make = first word), so rejoin with one.
      make_model: `${v.make || ''} ${v.model || ''}`.trim(),
      cargo_capacity_kg: v.cargo_capacity_kg == null ? '' : String(v.cargo_capacity_kg),
      fuel_type: v.fuel_type || 'diesel',
      current_odometer: v.current_odometer == null ? '' : String(v.current_odometer),
      insurance_expiry: v.insurance_expiry || '',
      fitness_expiry: v.fitness_expiry || '',
      puc_expiry: v.puc_expiry || '',
      status: v.status || 'available',
    })
    setIsOpen(true)
  }

  // Deleting a vehicle with history would fail or wipe records, so such
  // vehicles are set inactive instead.
  const askRemove = async (v: any) => {
    if (v.status === 'on_trip') {
      toast({ title: 'Vehicle is on a trip', description: 'Finish the trip first, then remove the vehicle.', variant: 'error' })
      return
    }
    try {
      const supabase = createClient()
      const counts = await Promise.all(
        VEHICLE_REFERENCE_TABLES.map(async table => {
          const { count, error } = await (supabase.from(table) as any)
            .select('id', { count: 'exact', head: true })
            .eq('vehicle_id', v.id)
          // A table this role cannot read counts as "may have history".
          return error ? 1 : count ?? 0
        })
      )
      setRemoveTarget({ row: v, mode: counts.some(n => n > 0) ? 'deactivate' : 'delete' })
    } catch (err) {
      toast({ title: 'Could not check vehicle history', description: getErrorMessage(err), variant: 'error' })
    }
  }

  const handleRemove = async () => {
    if (!removeTarget || removing) return
    setRemoving(true)
    const { row, mode } = removeTarget
    try {
      const supabase = createClient()
      if (mode === 'delete') {
        const { data, error } = await (supabase.from('vehicles') as any).delete().eq('id', row.id).select('id')
        if (error) throw error
        if (!data?.length) throw new Error('You do not have permission to change this vehicle.')
        setVehicles(prev => prev.filter(v => v.id !== row.id))
      } else {
        const { data, error } = await (supabase.from('vehicles') as any)
          .update({ status: 'inactive' })
          .eq('id', row.id)
          .select(VEHICLE_SELECT)
        if (error) throw error
        if (!data?.[0]) throw new Error('You do not have permission to change this vehicle.')
        setVehicles(prev => prev.map(v => (v.id === row.id ? toRow(data[0]) : v)))
      }
      toast({ title: mode === 'delete' ? 'Vehicle deleted' : 'Vehicle set inactive', variant: 'success' })
      setRemoveTarget(null)
    } catch (err) {
      toast({
        title: 'Could not remove vehicle',
        description: isInUseError(err)
          ? 'This vehicle is still referenced by other records. Set the vehicle inactive instead.'
          : getErrorMessage(err),
        variant: 'error',
      })
    } finally {
      setRemoving(false)
    }
  }

  const reactivate = async (v: any) => {
    const { data, error } = await (createClient().from('vehicles') as any)
      .update({ status: 'available' })
      .eq('id', v.id)
      .select(VEHICLE_SELECT)
    if (error || !data?.[0]) {
      toast({ title: 'Could not reactivate vehicle', description: getErrorMessage(error, 'Permission denied'), variant: 'error' })
      return
    }
    setVehicles(prev => prev.map(x => (x.id === v.id ? toRow(data[0]) : x)))
    toast({ title: 'Vehicle reactivated', variant: 'success' })
  }

  const handleCreate = async (e: React.FormEvent) => {
    e.preventDefault()
    if (submitting) return

    const registration = formData.registration_number.trim().toUpperCase()
    const capacity = parseAmount(formData.cargo_capacity_kg)
    const odometer = formData.current_odometer.trim() === '' ? 0 : parseAmount(formData.current_odometer)
    if (!registration) {
      toast({ title: 'Registration number is required', variant: 'error' })
      return
    }
    if (Number.isNaN(capacity) || capacity <= 0) {
      toast({ title: 'Invalid capacity', description: 'Enter the cargo capacity in kg (greater than 0).', variant: 'error' })
      return
    }
    if (Number.isNaN(odometer) || odometer < 0) {
      toast({ title: 'Invalid odometer reading', variant: 'error' })
      return
    }

    setSubmitting(true)
    try {
      const supabase = createClient()
      const [make, ...modelParts] = formData.make_model.trim().split(/\s+/)

      const baseRecord = {
        registration_number: registration,
        vehicle_type: formData.vehicle_type as any,
        make: make || null,
        model: modelParts.join(' ') || null,
        cargo_capacity_kg: capacity,
        fuel_type: formData.fuel_type as any,
        current_odometer: odometer,
        insurance_expiry: formData.insurance_expiry || null,
        fitness_expiry: formData.fitness_expiry || null,
        puc_expiry: formData.puc_expiry || null,
      }

      let query
      if (editingId) {
        // Leave trip-controlled statuses untouched.
        const updateRecord = statusLocked ? baseRecord : { ...baseRecord, status: formData.status }
        query = (supabase.from('vehicles') as any).update(updateRecord).eq('id', editingId).select(VEHICLE_SELECT)
      } else {
        query = (supabase.from('vehicles') as any).insert([{ ...baseRecord, status: 'available' }]).select(VEHICLE_SELECT)
      }
      const { data, error } = await query
      if (error) throw error
      if (!data?.[0]) throw new Error('The vehicle was not saved. You may not have permission.')

      const saved = toRow(data[0])
      setVehicles(prev => (editingId ? prev.map(v => (v.id === editingId ? saved : v)) : [saved, ...prev]))
      toast({
        title: editingId ? 'Vehicle Updated' : 'Vehicle Added',
        description: editingId ? `${registration} updated.` : `${registration} added to fleet.`,
        variant: 'success',
      })
      setFormData(EMPTY_FORM)
      setEditingId(null)
      setIsOpen(false)
    } catch (err) {
      toast({
        title: editingId ? 'Error updating vehicle' : 'Error adding vehicle',
        description: saveErrorMessage(err),
        variant: 'error',
      })
    } finally {
      setSubmitting(false)
    }
  }

  const columns: ColumnDef<any>[] = [
    {
      accessorKey: 'registration_number',
      header: 'Registration No',
      cell: ({ row }) => (
        <div>
          <span className="font-bold text-navy-950 font-mono text-sm block">
            {row.original.registration_number}
          </span>
          <span className="text-[11px] text-gray-500">{row.original.make_model}</span>
        </div>
      ),
    },
    {
      accessorKey: 'vehicle_type',
      header: 'Type & Capacity',
      cell: ({ row }) => (
        <div>
          <span className="text-xs font-semibold uppercase tracking-wider text-gray-800 block">
            {row.original.vehicle_type}
          </span>
          <span className="text-[11px] text-gray-500">
            Max: {formatNumber(row.original.cargo_capacity_kg)} kg
          </span>
        </div>
      ),
    },
    {
      accessorKey: 'current_odometer',
      header: 'Odometer & Fuel',
      cell: ({ row }) => (
        <div>
          <span className="text-xs font-semibold text-gray-900 flex items-center gap-1">
            <Gauge className="w-3 h-3 text-gray-400" />
            {formatNumber(row.original.current_odometer)} km
          </span>
          <span className="text-[11px] text-gray-500 uppercase flex items-center gap-1 mt-0.5">
            <Fuel className="w-3 h-3 text-orange-500" />
            {row.original.fuel_type}
          </span>
        </div>
      ),
    },
    {
      accessorKey: 'puc_expiry',
      header: 'PUC / Fitness Expiry',
      cell: ({ row }) => (
        <div>
          <span className="text-xs text-gray-700 block">
            PUC: {formatDate(row.original.puc_expiry)}
          </span>
          <span className="text-[11px] text-gray-500">
            Fit: {formatDate(row.original.fitness_expiry)}
          </span>
        </div>
      ),
    },
    {
      accessorKey: 'assigned_driver',
      header: 'Assigned Driver',
      cell: ({ row }) => (
        <span className="text-xs font-medium text-gray-800">{row.original.assigned_driver}</span>
      ),
    },
    {
      accessorKey: 'status',
      header: 'Status',
      cell: ({ row }) => (
        <StatusBadge
          status={row.original.status}
          colors={{
            available: 'bg-emerald-50 text-emerald-800 border-emerald-200',
            under_maintenance: 'bg-amber-50 text-amber-800 border-amber-200',
            on_trip: 'bg-indigo-50 text-indigo-800 border-indigo-200',
            inactive: 'bg-gray-100 text-gray-800 border-gray-200',
          }}
        />
      ),
    },
    {
      id: 'actions',
      header: '',
      cell: ({ row }) => {
        if (!canManage) return null
        const v = row.original
        return v.status === 'inactive' ? (
          <div className="flex items-center gap-1 justify-end">
            <RowActions label={v.registration_number} onEdit={() => openEdit(v)} />
            <Button variant="outline" size="sm" className="h-7 text-xs" onClick={() => reactivate(v)}>Reactivate</Button>
          </div>
        ) : (
          <RowActions label={v.registration_number} onEdit={() => openEdit(v)} onDelete={() => askRemove(v)} deleteTitle="Remove" />
        )
      },
    },
  ]

  return (
    <div className="space-y-6">
      <PageHeader
        title="Fleet & Vehicle Register"
        description="Transport fleet records, cargo carrying capacities, fuel types, odometer tracking and certificate expiries"
        actions={
          <Button
            size="sm"
            className="bg-navy-900 hover:bg-navy-950 text-white font-semibold text-xs"
            onClick={openCreate}
            disabled={!canManage}
            title={canManage ? undefined : 'You do not have permission to add records here'}
          >
            <Plus className="w-4 h-4 mr-1.5" />
            Add Vehicle
          </Button>
        }
      />

      <DataTable
        columns={columns}
        data={vehicles}
        loading={loading}
        searchColumn="registration_number"
        searchPlaceholder="Search vehicle registration no..."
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
            <DialogTitle className="text-lg font-bold text-navy-950">{editingId ? 'Edit Vehicle' : 'Add Vehicle to Fleet'}</DialogTitle>
            <DialogDescription className="text-xs text-gray-500">
              {editingId
                ? 'Update vehicle details, certificate expiries or status.'
                : 'Register commercial transport truck, tempo or mini-truck.'}
            </DialogDescription>
          </DialogHeader>
          <form onSubmit={handleCreate} className="space-y-3 pt-2">
            <div className="space-y-1">
              <Label className="text-xs font-semibold">Registration Number *</Label>
              <Input
                required
                placeholder="MH-04-AB-1234"
                value={formData.registration_number}
                onChange={(e) => setFormData({ ...formData, registration_number: e.target.value })}
              />
            </div>
            <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
              <div className="space-y-1">
                <Label className="text-xs font-semibold">Vehicle Type</Label>
                <Select
                  value={formData.vehicle_type}
                  onValueChange={(val) => setFormData({ ...formData, vehicle_type: val })}
                >
                  <SelectTrigger>
                    <SelectValue />
                  </SelectTrigger>
                  <SelectContent>
                    <SelectItem value="truck">Heavy Truck</SelectItem>
                    <SelectItem value="tempo">Tempo</SelectItem>
                    <SelectItem value="mini_truck">Mini Truck</SelectItem>
                    <SelectItem value="pickup">Pickup</SelectItem>
                  </SelectContent>
                </Select>
              </div>
              <div className="space-y-1">
                <Label className="text-xs font-semibold">Fuel Type</Label>
                <Select
                  value={formData.fuel_type}
                  onValueChange={(val) => setFormData({ ...formData, fuel_type: val })}
                >
                  <SelectTrigger>
                    <SelectValue />
                  </SelectTrigger>
                  <SelectContent>
                    <SelectItem value="diesel">Diesel</SelectItem>
                    <SelectItem value="cng">CNG</SelectItem>
                    <SelectItem value="petrol">Petrol</SelectItem>
                    <SelectItem value="electric">Electric</SelectItem>
                  </SelectContent>
                </Select>
              </div>
            </div>
            <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
              <div className="space-y-1">
                <Label className="text-xs font-semibold">Make & Model</Label>
                <Input
                  placeholder="Tata Motors LPT 1613"
                  value={formData.make_model}
                  onChange={(e) => setFormData({ ...formData, make_model: e.target.value })}
                />
              </div>
              <div className="space-y-1">
                <Label className="text-xs font-semibold">Payload Capacity (KG)</Label>
                <Input
                  type="number"
                  placeholder="9500"
                  value={formData.cargo_capacity_kg}
                  onChange={(e) => setFormData({ ...formData, cargo_capacity_kg: e.target.value })}
                />
              </div>
            </div>
            <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
              <div className="space-y-1">
                <Label className="text-xs font-semibold">Current Odometer (KM)</Label>
                <Input
                  type="number"
                  placeholder="75000"
                  value={formData.current_odometer}
                  onChange={(e) => setFormData({ ...formData, current_odometer: e.target.value })}
                />
              </div>
              <div className="space-y-1">
                <Label className="text-xs font-semibold">PUC Expiry</Label>
                <Input
                  type="date"
                  value={formData.puc_expiry}
                  onChange={(e) => setFormData({ ...formData, puc_expiry: e.target.value })}
                />
              </div>
            </div>
            {editingId && (
              <div className="space-y-1">
                <Label className="text-xs font-semibold">Status</Label>
                {statusLocked ? (
                  <p className="text-sm font-semibold text-navy-950 py-1.5">
                    {STATUS_LABELS[formData.status] || formData.status}
                    <span className="block text-[11px] font-normal text-gray-500">Set by the current trip / assignment.</span>
                  </p>
                ) : (
                  <Select
                    value={formData.status}
                    onValueChange={(val) => setFormData({ ...formData, status: val })}
                  >
                    <SelectTrigger>
                      <SelectValue />
                    </SelectTrigger>
                    <SelectContent>
                      {EDITABLE_STATUSES.map(s => (
                        <SelectItem key={s} value={s}>{STATUS_LABELS[s]}</SelectItem>
                      ))}
                    </SelectContent>
                  </Select>
                )}
              </div>
            )}
            <DialogFooter className="pt-2">
              <Button type="button" variant="outline" disabled={submitting} onClick={() => { setIsOpen(false); setEditingId(null) }}>
                Cancel
              </Button>
              <Button type="submit" disabled={submitting} className="bg-navy-900 hover:bg-navy-950 text-white font-semibold">
                {editingId ? 'Save Changes' : 'Register Vehicle'}
              </Button>
            </DialogFooter>
          </form>
        </DialogContent>
      </Dialog>

      <ConfirmDialog
        open={Boolean(removeTarget)}
        onOpenChange={(o) => !o && !removing && setRemoveTarget(null)}
        title={removeTarget?.mode === 'delete' ? 'Delete vehicle?' : 'Set vehicle inactive?'}
        description={
          removeTarget?.mode === 'delete'
            ? 'This vehicle has no trips, fuel, expenses or maintenance on record and will be deleted permanently.'
            : 'This vehicle has trips, fuel, expenses or maintenance on record, so it will be marked inactive instead of deleted. You can reactivate it later.'
        }
        confirmLabel={removeTarget?.mode === 'delete' ? 'Delete' : 'Set inactive'}
        variant="destructive"
        loading={removing}
        onConfirm={handleRemove}
      />
    </div>
  )
}
