'use client'

import { useState, useEffect } from 'react'
import { createClient } from '@/lib/supabase/client'
import { PageHeader } from '@/components/shared/page-header'
import { DataTable } from '@/components/shared/data-table'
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
import { ColumnDef } from '@tanstack/react-table'
import { Plus, Phone, MapPin } from 'lucide-react'
import { toast } from '@/lib/hooks/use-toast'
import { getErrorMessage } from '@/lib/utils/errors'
import { useUser } from '@/lib/hooks/use-user'
import { RowActions } from '@/components/shared/row-actions'
import { ConfirmDialog } from '@/components/shared/confirm-dialog'
import { isValidMobile, normalizeMobile } from '@/lib/utils/phone'

type CustomerType = 'sales' | 'ara'

const TYPE_LABELS: Record<CustomerType, string> = {
  sales: 'SALES',
  ara: 'ARA',
}


const EMPTY_FORM = {
  name: '',
  phone: '',
  model_number: '',
  city: '',
  customer_type: 'ara' as CustomerType,
}

function TypeBadge({ type }: { type: string | null | undefined }) {
  const t: CustomerType = type === 'ara' ? 'ara' : 'sales'
  return (
    <span
      className={`px-2 py-0.5 rounded-full text-[10px] font-bold uppercase tracking-wider ${
        t === 'ara' ? 'bg-purple-100 text-purple-800' : 'bg-blue-100 text-blue-800'
      }`}
    >
      {TYPE_LABELS[t]}
    </span>
  )
}

export default function CustomersPage() {
  const [customers, setCustomers] = useState<any[]>([])
  const [loading, setLoading] = useState(true)
  const [typeFilter, setTypeFilter] = useState<'all' | CustomerType>('all')

  const loadCustomers = async () => {
    try {
      const supabase = createClient()
      const { data, error } = await supabase
        .from('customers')
        .select('*')
        .order('name', { ascending: true })

      if (error) throw error
      setCustomers(data || [])
    } catch (err) {
      console.warn('Failed to load customers:', err)
      setCustomers([])
      toast({ title: 'Could not load customers', description: getErrorMessage(err), variant: 'error' })
    } finally {
      setLoading(false)
    }
  }

  useEffect(() => {
    loadCustomers()
  }, [])

  const [isOpen, setIsOpen] = useState(false)
  const [formData, setFormData] = useState(EMPTY_FORM)

  const [submitting, setSubmitting] = useState(false)
  const { can } = useUser()
  const canManage = can('MANAGE_CUSTOMERS')
  const [editingId, setEditingId] = useState<string | null>(null)
  // mode 'delete' = no history; 'deactivate' = has goods/deliveries/payments
  const [removeTarget, setRemoveTarget] = useState<{ row: any; mode: 'delete' | 'deactivate' } | null>(null)
  const [removing, setRemoving] = useState(false)

  const openCreate = () => {
    setEditingId(null)
    setFormData(EMPTY_FORM)
    setIsOpen(true)
  }

  const openEdit = (c: any) => {
    setEditingId(c.id)
    setFormData({
      name: c.name || '',
      phone: c.phone || '',
      model_number: c.model_number || '',
      city: c.city || '',
      customer_type: c.customer_type === 'ara' ? 'ara' : 'sales',
    })
    setIsOpen(true)
  }

  // Deleting a customer with history would silently unlink it, so such
  // customers are deactivated instead.
  const askRemove = async (c: any) => {
    try {
      const supabase = createClient()
      const counts = await Promise.all(
        (['goods_receipts', 'deliveries', 'payments', 'invoices', 'dispatch_stops'] as const).map(async table => {
          const column = table === 'goods_receipts' ? 'consignee_customer_id' : 'customer_id'
          const { count, error } = await (supabase.from(table) as any).select('id', { count: 'exact', head: true }).eq(column, c.id)
          // A table this role cannot read counts as "may have history".
          return error ? 1 : count ?? 0
        })
      )
      setRemoveTarget({ row: c, mode: counts.some(n => n > 0) ? 'deactivate' : 'delete' })
    } catch (err) {
      toast({ title: 'Could not check customer history', description: getErrorMessage(err), variant: 'error' })
    }
  }

  const handleRemove = async () => {
    if (!removeTarget || removing) return
    setRemoving(true)
    const { row, mode } = removeTarget
    try {
      const supabase = createClient()
      const { data, error } = mode === 'delete'
        ? await (supabase.from('customers') as any).delete().eq('id', row.id).select('id')
        : await (supabase.from('customers') as any).update({ is_active: false }).eq('id', row.id).select('id')
      if (error) throw error
      if (!data?.length) throw new Error('You do not have permission to change this customer.')
      setCustomers(prev => (mode === 'delete' ? prev.filter(c => c.id !== row.id) : prev.map(c => (c.id === row.id ? { ...c, is_active: false } : c))))
      toast({ title: mode === 'delete' ? 'Customer deleted' : 'Customer deactivated', variant: 'success' })
      setRemoveTarget(null)
    } catch (err) {
      toast({ title: 'Could not remove customer', description: getErrorMessage(err), variant: 'error' })
    } finally {
      setRemoving(false)
    }
  }

  const reactivate = async (c: any) => {
    const { data, error } = await (createClient().from('customers') as any).update({ is_active: true }).eq('id', c.id).select('id')
    if (error || !data?.length) {
      toast({ title: 'Could not reactivate customer', description: getErrorMessage(error, 'Permission denied'), variant: 'error' })
      return
    }
    setCustomers(prev => prev.map(x => (x.id === c.id ? { ...x, is_active: true } : x)))
    toast({ title: 'Customer reactivated', variant: 'success' })
  }

  const handleCreate = async (e: React.FormEvent) => {
    e.preventDefault()
    if (submitting) return

    const name = formData.name.trim()
    const phone = formData.phone.trim()
    if (!name) {
      toast({ title: 'Party / customer name is required', variant: 'error' })
      return
    }
    const isAra = formData.customer_type === 'ara'
    if ((isAra || phone) && !isValidMobile(phone)) {
      toast({ title: 'Invalid mobile number', description: 'Enter a valid mobile number.', variant: 'error' })
      return
    }
    if (!formData.city.trim()) {
      toast({ title: 'Location is required', variant: 'error' })
      return
    }
    const mobile = phone ? normalizeMobile(phone) : null

    // Same person / company already registered? (matches the goods-entry rules)
    const duplicate = customers.find(c =>
      c.id !== editingId &&
      (c.customer_type || 'sales') === formData.customer_type &&
      String(c.name || '').trim().toLowerCase() === name.toLowerCase() &&
      (!isAra || normalizeMobile(c.phone) === mobile)
    )
    if (duplicate) {
      toast({ title: 'Customer already exists', description: `${duplicate.name} is already in the list.`, variant: 'error' })
      return
    }

    setSubmitting(true)
    try {
      const supabase = createClient()
      const newRecord = {
        name,
        phone: mobile,
        model_number: formData.model_number.trim() || null,
        city: formData.city.trim(),
        customer_type: formData.customer_type,
        is_active: true,
      }

      const query = editingId
        ? (supabase.from('customers') as any).update(newRecord).eq('id', editingId).select()
        : (supabase.from('customers') as any).insert([newRecord]).select()
      const { data, error } = await query
      if (error) throw error
      if (!data?.[0]) throw new Error('The customer was not saved. You may not have permission.')

      setCustomers(prev => (editingId ? prev.map(c => (c.id === editingId ? data[0] : c)) : [data[0], ...prev]))
      toast({
        title: editingId ? 'Customer Updated' : 'Customer Added',
        description: `${newRecord.name} ${editingId ? 'updated' : `added as ${TYPE_LABELS[newRecord.customer_type]} customer`}.`,
        variant: 'success',
      })
      setFormData(EMPTY_FORM)
      setEditingId(null)
      setIsOpen(false)
    } catch (err) {
      toast({
        title: 'Error adding customer',
        description: getErrorMessage(err, 'Failed to save to database'),
        variant: 'error',
      })
    } finally {
      setSubmitting(false)
    }
  }

  const visible = customers.filter(c => typeFilter === 'all' || (c.customer_type || 'sales') === typeFilter)

  const columns: ColumnDef<any>[] = [
    {
      accessorKey: 'name',
      header: 'Party / Customer Name',
      cell: ({ row }) => (
        <div>
          <span className="font-bold text-navy-950">{row.original.name}</span>
          {row.original.is_active === false && (
            <span className="ml-2 px-1.5 py-0.5 rounded text-[10px] font-bold uppercase bg-gray-200 text-gray-600">Inactive</span>
          )}
        </div>
      ),
    },
    {
      accessorKey: 'customer_type',
      header: 'Type',
      cell: ({ row }) => <TypeBadge type={row.original.customer_type} />,
    },
    {
      accessorKey: 'phone',
      header: 'Mobile Number',
      cell: ({ row }) => (
        <span className="text-xs text-gray-700 flex items-center gap-1">
          <Phone className="w-3 h-3 text-gray-400" /> {row.original.phone || '-'}
        </span>
      ),
    },
    {
      accessorKey: 'model_number',
      header: 'Model Number',
      cell: ({ row }) => (
        <span className="text-xs font-semibold text-gray-900">{row.original.model_number || '-'}</span>
      ),
    },
    {
      accessorKey: 'city',
      header: 'Location',
      cell: ({ row }) => (
        <span className="text-xs font-semibold text-navy-900 flex items-center gap-1">
          <MapPin className="w-3 h-3 text-gray-400" />
          {[row.original.area, row.original.city].filter(Boolean).join(', ') || '-'}
        </span>
      ),
    },
    {
      id: 'actions',
      header: '',
      cell: ({ row }) =>
        !canManage ? null : row.original.is_active === false ? (
          <div className="flex justify-end">
            <Button variant="outline" size="sm" className="h-7 text-xs" onClick={() => reactivate(row.original)}>Reactivate</Button>
          </div>
        ) : (
          <RowActions label={row.original.name} onEdit={() => openEdit(row.original)} onDelete={() => askRemove(row.original)} deleteTitle="Remove" />
        ),
    },
  ]

  return (
    <div className="space-y-6">
      <PageHeader
        title="Customers"
        description="ARA (exchange / return) customers and SALES receiver companies, kept together and labelled by type"
        actions={
          <Button
            size="sm"
            className="bg-navy-900 hover:bg-navy-950 text-white font-semibold text-xs"
            onClick={openCreate}
            disabled={!canManage}
            title={canManage ? undefined : 'You do not have permission to add records here'}
          >
            <Plus className="w-4 h-4 mr-1.5" />
            Add Customer
          </Button>
        }
      />

      <div className="flex items-center gap-2" role="group" aria-label="Filter by customer type">
        {(['all', 'ara', 'sales'] as const).map(t => (
          <Button
            key={t}
            type="button"
            size="sm"
            variant={typeFilter === t ? 'default' : 'outline'}
            className={`text-xs ${typeFilter === t ? '' : 'border-gray-300'}`}
            aria-pressed={typeFilter === t}
            onClick={() => setTypeFilter(t)}
          >
            {t === 'all' ? 'All Customers' : TYPE_LABELS[t]}
          </Button>
        ))}
      </div>

      <DataTable
        columns={columns}
        data={visible}
        loading={loading}
        searchColumn="name"
        searchPlaceholder="Search party / customer name..."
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
            <DialogTitle className="text-lg font-bold text-navy-950">{editingId ? 'Edit Customer' : 'Add Customer'}</DialogTitle>
            <DialogDescription className="text-xs text-gray-500">
              ARA customers are individuals with an exchange / return. SALES customers are receiver companies.
            </DialogDescription>
          </DialogHeader>
          <form onSubmit={handleCreate} className="space-y-3 pt-2">
            <div className="space-y-1">
              <Label className="text-xs font-semibold">Type *</Label>
              <div className="grid grid-cols-2 gap-2" role="radiogroup" aria-label="Customer type">
                {(['ara', 'sales'] as const).map(t => (
                  <button
                    key={t}
                    type="button"
                    role="radio"
                    aria-checked={formData.customer_type === t}
                    onClick={() => setFormData({ ...formData, customer_type: t })}
                    className={`rounded-lg border px-3 py-1.5 text-sm font-bold text-navy-950 transition-colors ${
                      formData.customer_type === t ? 'border-navy-900 bg-navy-50 ring-1 ring-navy-900' : 'border-gray-200 hover:bg-gray-50'
                    }`}
                  >
                    {TYPE_LABELS[t]}
                  </button>
                ))}
              </div>
            </div>
            <div className="space-y-1">
              <Label htmlFor="c-name" className="text-xs font-semibold">Party / Customer Name *</Label>
              <Input
                id="c-name"
                required
                placeholder="e.g. Ramesh Patil"
                value={formData.name}
                onChange={(e) => setFormData({ ...formData, name: e.target.value })}
              />
            </div>
            <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
              <div className="space-y-1">
                <Label htmlFor="c-phone" className="text-xs font-semibold">
                  Mobile Number {formData.customer_type === 'ara' ? '*' : ''}
                </Label>
                <Input
                  id="c-phone"
                  required={formData.customer_type === 'ara'}
                  type="tel"
                  inputMode="tel"
                  placeholder="+91 98700 33445"
                  value={formData.phone}
                  onChange={(e) => setFormData({ ...formData, phone: e.target.value })}
                />
              </div>
              <div className="space-y-1">
                <Label htmlFor="c-model" className="text-xs font-semibold">Model Number</Label>
                <Input
                  id="c-model"
                  placeholder="e.g. WM-7KG-FL200"
                  value={formData.model_number}
                  onChange={(e) => setFormData({ ...formData, model_number: e.target.value })}
                />
              </div>
            </div>
            <div className="space-y-1">
              <Label htmlFor="c-city" className="text-xs font-semibold">Location *</Label>
              <Input
                id="c-city"
                required
                placeholder="e.g. Thane West"
                value={formData.city}
                onChange={(e) => setFormData({ ...formData, city: e.target.value })}
              />
            </div>
            <DialogFooter className="pt-2">
              <Button type="button" variant="outline" onClick={() => setIsOpen(false)}>
                Cancel
              </Button>
              <Button type="submit" disabled={submitting} className="bg-navy-900 hover:bg-navy-950 text-white font-semibold">
                Save Customer
              </Button>
            </DialogFooter>
          </form>
        </DialogContent>
      </Dialog>

      <ConfirmDialog
        open={Boolean(removeTarget)}
        onOpenChange={(o) => !o && !removing && setRemoveTarget(null)}
        title={removeTarget?.mode === 'delete' ? 'Delete customer?' : 'Deactivate customer?'}
        description={
          removeTarget?.mode === 'delete'
            ? 'This customer has no goods, deliveries or payments and will be deleted permanently.'
            : 'This customer has goods, deliveries or payments on record, so it will be marked inactive instead of deleted. You can reactivate it later.'
        }
        confirmLabel={removeTarget?.mode === 'delete' ? 'Delete' : 'Deactivate'}
        variant="destructive"
        loading={removing}
        onConfirm={handleRemove}
      />
    </div>
  )
}
