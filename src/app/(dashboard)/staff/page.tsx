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
import { Users, Plus, Phone, Wallet, CalendarDays } from 'lucide-react'
import { formatCurrency } from '@/lib/utils/formatting'
import { toast } from '@/lib/hooks/use-toast'
import { getErrorMessage } from '@/lib/utils/errors'
import { parseAmount, todayIST, addDays } from '@/lib/utils/validation'
import { useUser } from '@/lib/hooks/use-user'
import { RowActions, isInUseError } from '@/components/shared/row-actions'
import { ConfirmDialog } from '@/components/shared/confirm-dialog'
import Link from 'next/link'

const EMPTY_FORM = {
  full_name: '',
  staff_type: 'labourer',
  phone: '',
  daily_wage: '650',
  payment_method_preference: 'cash',
  employment_status: 'active',
}

export default function StaffPage() {
  const [staff, setStaff] = useState<any[]>([])
  const [loading, setLoading] = useState(true)

  const loadStaff = async () => {
    try {
      const supabase = createClient()
      const { data, error } = await supabase
        .from('staff_members')
        .select('*')
        .order('created_at', { ascending: false })

      if (error) throw error
      setStaff(data || [])
    } catch (err) {
      console.warn('Failed to load staff:', err)
      setStaff([])
      toast({ title: 'Could not load staff', description: getErrorMessage(err), variant: 'error' })
    } finally {
      setLoading(false)
    }
  }

  useEffect(() => {
    loadStaff()
  }, [])

  const [isOpen, setIsOpen] = useState(false)
  const [formData, setFormData] = useState(EMPTY_FORM)

  const [submitting, setSubmitting] = useState(false)
  const { can } = useUser()
  const canManage = can('MANAGE_STAFF')
  const [editingId, setEditingId] = useState<string | null>(null)
  // mode 'delete' = no history; 'deactivate' = has attendance/advances/payroll/etc.
  const [removeTarget, setRemoveTarget] = useState<{ row: any; mode: 'delete' | 'deactivate' } | null>(null)
  const [removing, setRemoving] = useState(false)

  const openCreate = () => {
    setEditingId(null)
    setFormData(EMPTY_FORM)
    setIsOpen(true)
  }

  const openEdit = (s: any) => {
    setEditingId(s.id)
    setFormData({
      full_name: s.full_name || '',
      staff_type: s.staff_type || 'labourer',
      phone: s.phone || '',
      daily_wage: s.daily_wage == null ? '0' : String(s.daily_wage),
      payment_method_preference: s.payment_method_preference || 'cash',
      employment_status: s.employment_status || 'active',
    })
    setIsOpen(true)
  }

  // Attendance rows cascade on delete, so staff with any history are set
  // inactive instead of deleted.
  const askRemove = async (s: any) => {
    try {
      const supabase = createClient()
      const counts = await Promise.all(
        (['staff_attendance', 'staff_advances', 'payroll_entries', 'loading_unloading_staff', 'expenses'] as const).map(async table => {
          const { count, error } = await (supabase.from(table) as any)
            .select('id', { count: 'exact', head: true })
            .eq('staff_member_id', s.id)
          // A table this role cannot read counts as "may have history".
          return error ? 1 : count ?? 0
        })
      )
      setRemoveTarget({ row: s, mode: counts.some(n => n > 0) ? 'deactivate' : 'delete' })
    } catch (err) {
      toast({ title: 'Could not check staff history', description: getErrorMessage(err), variant: 'error' })
    }
  }

  const handleRemove = async () => {
    if (!removeTarget || removing) return
    setRemoving(true)
    const { row, mode } = removeTarget
    try {
      const supabase = createClient()
      const { data, error } = mode === 'delete'
        ? await (supabase.from('staff_members') as any).delete().eq('id', row.id).select('id')
        : await (supabase.from('staff_members') as any).update({ employment_status: 'inactive' }).eq('id', row.id).select('id')
      if (error) {
        if (isInUseError(error)) {
          throw new Error('This staff member has records elsewhere and cannot be deleted. Set them inactive instead.')
        }
        throw error
      }
      if (!data?.length) throw new Error('You do not have permission to change this staff member.')
      setStaff(prev => (mode === 'delete' ? prev.filter(s => s.id !== row.id) : prev.map(s => (s.id === row.id ? { ...s, employment_status: 'inactive' } : s))))
      toast({ title: mode === 'delete' ? 'Staff member deleted' : 'Staff member set inactive', variant: 'success' })
      setRemoveTarget(null)
    } catch (err) {
      toast({ title: 'Could not remove staff member', description: getErrorMessage(err), variant: 'error' })
    } finally {
      setRemoving(false)
    }
  }

  const reactivate = async (s: any) => {
    const { data, error } = await (createClient().from('staff_members') as any)
      .update({ employment_status: 'active' })
      .eq('id', s.id)
      .select('id')
    if (error || !data?.length) {
      toast({ title: 'Could not reactivate staff member', description: getErrorMessage(error, 'Permission denied'), variant: 'error' })
      return
    }
    setStaff(prev => prev.map(x => (x.id === s.id ? { ...x, employment_status: 'active' } : x)))
    toast({ title: 'Staff member reactivated', variant: 'success' })
  }

  const handleCreate = async (e: React.FormEvent) => {
    e.preventDefault()
    if (submitting) return

    const wage = parseAmount(formData.daily_wage)
    if (!formData.full_name.trim()) {
      toast({ title: 'Full name is required', variant: 'error' })
      return
    }
    if (Number.isNaN(wage) || wage < 0) {
      toast({ title: 'Invalid daily wage', description: 'Enter a number of 0 or more.', variant: 'error' })
      return
    }

    setSubmitting(true)
    try {
      const supabase = createClient()
      const baseRecord = {
        full_name: formData.full_name.trim(),
        staff_type: formData.staff_type as any,
        phone: formData.phone.trim() || null,
        daily_wage: wage,
        payment_method_preference: formData.payment_method_preference as any,
      }

      // Edits keep the original joining date.
      const query = editingId
        ? (supabase.from('staff_members') as any)
            .update({ ...baseRecord, employment_status: formData.employment_status })
            .eq('id', editingId)
            .select()
        : (supabase.from('staff_members') as any)
            .insert([{ ...baseRecord, employment_status: 'active', joining_date: todayIST() }])
            .select()
      const { data, error } = await query
      if (error) throw error
      if (!data?.[0]) {
        throw new Error(editingId
          ? 'The staff member was not updated. You may not have permission.'
          : 'The staff member was not saved. Please try again.')
      }

      setStaff(prev => (editingId ? prev.map(s => (s.id === editingId ? data[0] : s)) : [data[0], ...prev]))
      toast({
        title: editingId ? 'Staff Member Updated' : 'Staff Member Enrolled',
        description: `${baseRecord.full_name} ${editingId ? 'updated' : 'added to staff roster'}.`,
        variant: 'success',
      })
      setFormData(EMPTY_FORM)
      setEditingId(null)
      setIsOpen(false)
    } catch (err) {
      toast({
        title: editingId ? 'Error updating staff' : 'Error enrolling staff',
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
      header: 'Staff Member & Phone',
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
      accessorKey: 'staff_type',
      header: 'Role / Designation',
      cell: ({ row }) => (
        <span className="px-2 py-0.5 rounded-full text-[10px] font-bold uppercase tracking-wider bg-orange-100 text-orange-800">
          {row.original.staff_type.replace('_', ' ')}
        </span>
      ),
    },
    {
      accessorKey: 'daily_wage',
      header: 'Agreed Daily Wage',
      cell: ({ row }) => (
        <span className="font-bold text-navy-900 text-xs">
          {formatCurrency(row.original.daily_wage)} / day
        </span>
      ),
    },
    {
      accessorKey: 'payment_method_preference',
      header: 'Payment Method',
      cell: ({ row }) => (
        <span className="text-xs uppercase text-gray-600 font-medium">
          {row.original.payment_method_preference}
        </span>
      ),
    },
    {
      accessorKey: 'employment_status',
      header: 'Status',
      cell: ({ row }) => (
        <StatusBadge
          status={row.original.employment_status}
          colors={{
            active: 'bg-emerald-50 text-emerald-800 border-emerald-200',
            inactive: 'bg-gray-100 text-gray-800 border-gray-200',
            on_leave: 'bg-amber-50 text-amber-800 border-amber-200',
            terminated: 'bg-rose-50 text-rose-800 border-rose-200',
          }}
        />
      ),
    },
    {
      id: 'actions',
      header: 'Quick Action',
      cell: ({ row }) => {
        const s = row.original
        const isOff = s.employment_status === 'inactive' || s.employment_status === 'terminated'
        return (
          <div className="flex items-center gap-1.5">
            <Button asChild variant="outline" size="sm" className="h-7 text-xs">
              <Link href="/staff/advances">Advance</Link>
            </Button>
            {canManage && (isOff ? (
              <>
                <Button variant="outline" size="sm" className="h-7 text-xs" onClick={() => reactivate(s)}>Reactivate</Button>
                <RowActions label={s.full_name} onEdit={() => openEdit(s)} />
              </>
            ) : (
              <RowActions label={s.full_name} onEdit={() => openEdit(s)} onDelete={() => askRemove(s)} deleteTitle="Remove" />
            ))}
          </div>
        )
      },
    },
  ]

  return (
    <div className="space-y-6">
      <PageHeader
        title="Labourers & Warehouse Helpers"
        description="Daily wage workers, godown loaders/unloaders, helpers and wage configurations"
        actions={
          <div className="flex items-center gap-2">
            <Button asChild variant="outline" size="sm" className="text-xs">
              <Link href="/staff/attendance">
                <CalendarDays className="w-3.5 h-3.5 mr-1.5" />
                Mark Today&apos;s Attendance
              </Link>
            </Button>
            <Button
              size="sm"
              className="bg-navy-900 hover:bg-navy-950 text-white font-semibold text-xs"
              onClick={openCreate}
              disabled={!canManage}
              title={canManage ? undefined : 'You do not have permission to add records here'}
            >
              <Plus className="w-4 h-4 mr-1.5" />
              Add Labourer / Helper
            </Button>
          </div>
        }
      />

      <DataTable
        columns={columns}
        data={staff}
        loading={loading}
        searchColumn="full_name"
        searchPlaceholder="Search staff member name..."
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
            <DialogTitle className="text-lg font-bold text-navy-950">
              {editingId ? 'Edit Labourer or Helper' : 'Enroll Labourer or Helper'}
            </DialogTitle>
            <DialogDescription className="text-xs text-gray-500">
              Set agreed daily wage rate and payout method preference.
            </DialogDescription>
          </DialogHeader>
          <form onSubmit={handleCreate} className="space-y-3 pt-2">
            <div className="space-y-1">
              <Label className="text-xs font-semibold">Full Name *</Label>
              <Input
                required
                placeholder="Baban Kamble"
                value={formData.full_name}
                onChange={(e) => setFormData({ ...formData, full_name: e.target.value })}
              />
            </div>
            <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
              <div className="space-y-1">
                <Label className="text-xs font-semibold">Staff Type</Label>
                <Select
                  value={formData.staff_type}
                  onValueChange={(val) => setFormData({ ...formData, staff_type: val })}
                >
                  <SelectTrigger>
                    <SelectValue />
                  </SelectTrigger>
                  <SelectContent>
                    <SelectItem value="labourer">Labourer (Loader/Unloader)</SelectItem>
                    <SelectItem value="helper">Trip Helper</SelectItem>
                    <SelectItem value="warehouse_staff">Warehouse Floor Staff</SelectItem>
                    {/* Keep a stored value that is not in the usual list (e.g. driver / other) selectable when editing. */}
                    {!['labourer', 'helper', 'warehouse_staff'].includes(formData.staff_type) && (
                      <SelectItem value={formData.staff_type} className="capitalize">{formData.staff_type.replace(/_/g, ' ')}</SelectItem>
                    )}
                  </SelectContent>
                </Select>
              </div>
              <div className="space-y-1">
                <Label className="text-xs font-semibold">Phone Number</Label>
                <Input
                  placeholder="+91 96190 22334"
                  value={formData.phone}
                  onChange={(e) => setFormData({ ...formData, phone: e.target.value })}
                />
              </div>
            </div>
            <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
              <div className="space-y-1">
                <Label className="text-xs font-semibold">Daily Wage (₹) *</Label>
                <Input
                  required
                  type="number"
                  placeholder="650"
                  value={formData.daily_wage}
                  onChange={(e) => setFormData({ ...formData, daily_wage: e.target.value })}
                />
              </div>
              <div className="space-y-1">
                <Label className="text-xs font-semibold">Payment Method</Label>
                <Select
                  value={formData.payment_method_preference}
                  onValueChange={(val) => setFormData({ ...formData, payment_method_preference: val })}
                >
                  <SelectTrigger>
                    <SelectValue />
                  </SelectTrigger>
                  <SelectContent>
                    <SelectItem value="cash">Cash</SelectItem>
                    <SelectItem value="upi">UPI</SelectItem>
                    <SelectItem value="bank_transfer">Bank Transfer</SelectItem>
                    {!['cash', 'upi', 'bank_transfer'].includes(formData.payment_method_preference) && (
                      <SelectItem value={formData.payment_method_preference} className="capitalize">{formData.payment_method_preference.replace(/_/g, ' ')}</SelectItem>
                    )}
                  </SelectContent>
                </Select>
              </div>
            </div>
            {editingId && (
              <div className="space-y-1">
                <Label className="text-xs font-semibold">Employment status</Label>
                <Select
                  value={formData.employment_status}
                  onValueChange={(val) => setFormData({ ...formData, employment_status: val })}
                >
                  <SelectTrigger>
                    <SelectValue />
                  </SelectTrigger>
                  <SelectContent>
                    <SelectItem value="active">Active</SelectItem>
                    <SelectItem value="on_leave">On Leave</SelectItem>
                    <SelectItem value="inactive">Inactive</SelectItem>
                    <SelectItem value="terminated">Terminated</SelectItem>
                  </SelectContent>
                </Select>
              </div>
            )}
            <DialogFooter className="pt-2">
              <Button type="button" variant="outline" disabled={submitting} onClick={() => { setIsOpen(false); setEditingId(null) }}>
                Cancel
              </Button>
              <Button type="submit" disabled={submitting} className="bg-navy-900 hover:bg-navy-950 text-white font-semibold">
                {editingId ? 'Save Changes' : 'Enroll Staff'}
              </Button>
            </DialogFooter>
          </form>
        </DialogContent>
      </Dialog>

      <ConfirmDialog
        open={Boolean(removeTarget)}
        onOpenChange={(o) => !o && !removing && setRemoveTarget(null)}
        title={removeTarget?.mode === 'delete' ? 'Delete staff member?' : 'Set staff member inactive?'}
        description={
          removeTarget?.mode === 'delete'
            ? 'This staff member has no attendance, advances, payroll, loading/unloading or expense records and will be deleted permanently.'
            : 'This staff member has attendance, advances, payroll or other records (or their history could not be checked), so they will be set inactive instead of deleted. You can reactivate them later.'
        }
        confirmLabel={removeTarget?.mode === 'delete' ? 'Delete' : 'Set inactive'}
        variant="destructive"
        loading={removing}
        onConfirm={handleRemove}
      />
    </div>
  )
}
