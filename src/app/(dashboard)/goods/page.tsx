'use client'

import { useState, useEffect } from 'react'
import { PageHeader } from '@/components/shared/page-header'
import { StatusBadge } from '@/components/shared/status-badge'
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
import { toast } from '@/lib/hooks/use-toast'
import { getErrorMessage } from '@/lib/utils/errors'
import { parseAmount, todayIST } from '@/lib/utils/validation'
import { toCsv, downloadCsv } from '@/lib/utils/csv'
import { useUser } from '@/lib/hooks/use-user'
import { isValidMobile } from '@/lib/utils/phone'
import { formatDate, formatNumber } from '@/lib/utils/formatting'
import { ColumnDef } from '@tanstack/react-table'
import { Plus, Download, Loader2, Pencil, Trash2 } from 'lucide-react'
import { ConfirmDialog } from '@/components/shared/confirm-dialog'

type EntryType = 'sales' | 'ara'

/** Entries still in the godown can be edited or deleted (the API enforces the same rule). */
const EDITABLE_STATUSES = ['expected', 'received', 'verification_pending', 'available']

const ENTRY_LABELS: Record<EntryType, string> = {
  sales: 'SALES',
  ara: 'ARA',
}


const EMPTY_FORM = {
  party_name: '',
  location: '',
  model_number: '',
  quantity: '',
  invoice_number: '',
  mobile_number: '',
}

function EntryTypeBadge({ type }: { type: string | null | undefined }) {
  const t: EntryType = type === 'ara' ? 'ara' : 'sales'
  return (
    <span
      className={`px-2 py-0.5 rounded-full text-[10px] font-bold uppercase tracking-wider ${
        t === 'ara' ? 'bg-purple-100 text-purple-800' : 'bg-blue-100 text-blue-800'
      }`}
    >
      {ENTRY_LABELS[t]}
    </span>
  )
}

export default function GoodsPage() {
  const [goods, setGoods] = useState<any[]>([])
  const [loading, setLoading] = useState(true)
  const [isSubmitting, setIsSubmitting] = useState(false)
  const [isCreateOpen, setIsCreateOpen] = useState(false)
  const [entryType, setEntryType] = useState<EntryType>('sales')
  const [typeFilter, setTypeFilter] = useState<'all' | EntryType>('all')
  const [formData, setFormData] = useState(EMPTY_FORM)

  const loadGoods = async () => {
    try {
      setLoading(true)
      const res = await fetch('/api/goods', { cache: 'no-store' })
      const json = await res.json().catch(() => null)
      if (!res.ok || !json?.success || !Array.isArray(json.data)) {
        throw new Error(json?.error || `Request failed (${res.status})`)
      }
      setGoods(json.data)
    } catch (err) {
      console.warn('loadGoods error:', err)
      setGoods([])
      toast({ title: 'Could not load goods register', description: getErrorMessage(err), variant: 'error' })
    } finally {
      setLoading(false)
    }
  }

  useEffect(() => {
    loadGoods()
  }, [])

  const handleCreateGoods = async (e?: React.FormEvent) => {
    if (e && e.preventDefault) e.preventDefault()

    const party = formData.party_name.trim()
    const location = formData.location.trim()
    const model = formData.model_number.trim()
    if (!party || !location || !model) {
      toast({
        title: 'Validation Missing',
        description: 'Party name, location and model number are required.',
        variant: 'error',
      })
      return
    }

    let payload: Record<string, unknown>
    if (entryType === 'sales') {
      const quantity = parseAmount(formData.quantity)
      if (!formData.invoice_number.trim()) {
        toast({ title: 'Invoice number is required', variant: 'error' })
        return
      }
      if (Number.isNaN(quantity) || quantity <= 0) {
        toast({ title: 'Invalid quantity', description: 'Quantity must be greater than 0.', variant: 'error' })
        return
      }
      payload = {
        entry_type: 'sales',
        party_name: party,
        location,
        model_number: model,
        quantity,
        invoice_number: formData.invoice_number.trim(),
      }
    } else {
      const mobile = formData.mobile_number.trim()
      if (!isValidMobile(mobile)) {
        toast({ title: 'Invalid mobile number', description: 'Enter a valid mobile number.', variant: 'error' })
        return
      }
      payload = {
        entry_type: 'ara',
        party_name: party,
        mobile_number: mobile,
        model_number: model,
        location,
      }
    }

    setIsSubmitting(true)
    try {
      const res = await fetch('/api/goods', {
        method: editingId ? 'PATCH' : 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(editingId ? { ...payload, id: editingId } : payload),
      })
      const json = await res.json().catch(() => null)
      if (!res.ok || !json?.success || !json.data) {
        throw new Error(json?.error || `Request failed (${res.status})`)
      }

      setGoods((prev) => (editingId ? prev.map(g => (g.id === editingId ? json.data : g)) : [json.data, ...prev]))

      toast({
        title: editingId ? 'Goods Entry Updated' : `${ENTRY_LABELS[entryType]} Entry Saved`,
        description: `${party} — ${model} ${editingId ? 'updated' : 'registered'} successfully.`,
        variant: 'success',
      })

      setFormData(EMPTY_FORM)
      setEditingId(null)
      setIsCreateOpen(false)
    } catch (err) {
      console.warn('handleCreateGoods error:', err)
      // Keep the dialog open so the user can correct and retry without retyping.
      toast({
        title: 'Goods entry NOT saved',
        description: getErrorMessage(err, 'Failed to save goods entry'),
        variant: 'error',
      })
    } finally {
      setIsSubmitting(false)
    }
  }

  const { can } = useUser()
  const canManage = can('MANAGE_GOODS')
  const [editingId, setEditingId] = useState<string | null>(null)
  const [deleteTarget, setDeleteTarget] = useState<any | null>(null)
  const [deleting, setDeleting] = useState(false)

  const openCreate = () => {
    setEditingId(null)
    setFormData(EMPTY_FORM)
    setEntryType('sales')
    setIsCreateOpen(true)
  }

  const openEdit = (g: any) => {
    setEditingId(g.id)
    setEntryType(g.entry_type === 'ara' ? 'ara' : 'sales')
    setFormData({
      party_name: g.party_name && g.party_name !== '-' ? g.party_name : '',
      location: g.delivery_city || '',
      model_number: g.model_number || '',
      quantity: g.quantity != null ? String(g.quantity) : '',
      invoice_number: g.invoice_number || '',
      mobile_number: g.contact_number || '',
    })
    setIsCreateOpen(true)
  }

  const handleDelete = async () => {
    if (!deleteTarget || deleting) return
    setDeleting(true)
    try {
      const res = await fetch(`/api/goods?id=${encodeURIComponent(deleteTarget.id)}`, { method: 'DELETE' })
      const json = await res.json().catch(() => null)
      if (!res.ok || !json?.success) throw new Error(json?.error || `Request failed (${res.status})`)
      setGoods(prev => prev.filter(g => g.id !== deleteTarget.id))
      toast({ title: 'Goods entry deleted', variant: 'success' })
      setDeleteTarget(null)
    } catch (err) {
      toast({ title: 'Could not delete entry', description: getErrorMessage(err), variant: 'error' })
    } finally {
      setDeleting(false)
    }
  }

  const visibleGoods = goods
    .filter(g => typeFilter === 'all' || (g.entry_type || 'sales') === typeFilter)
    .map(g => ({
      ...g,
      // One searchable text across party, mobile, model and invoice.
      search_text: [g.party_name, g.contact_number, g.model_number, g.invoice_number].filter(Boolean).join(' '),
    }))

  const columns: ColumnDef<any>[] = [
    {
      accessorKey: 'search_text',
      header: 'Party Name',
      cell: ({ row }) => (
        <div>
          <span className="font-bold text-navy-950 block">{row.original.party_name || '-'}</span>
          {row.original.entry_type === 'ara' && (
            <span className="text-[11px] text-gray-500">Mobile: {row.original.contact_number || '-'}</span>
          )}
        </div>
      ),
    },
    {
      accessorKey: 'entry_type',
      header: 'Type',
      cell: ({ row }) => <EntryTypeBadge type={row.original.entry_type} />,
    },
    {
      accessorKey: 'model_number',
      header: 'Model Number',
      cell: ({ row }) => (
        <span className="font-semibold text-gray-900">{row.original.model_number || '-'}</span>
      ),
    },
    {
      accessorKey: 'quantity',
      header: 'Quantity',
      cell: ({ row }) => (
        <span className="text-xs font-medium text-gray-700">
          {row.original.entry_type === 'ara' ? '-' : `${formatNumber(row.original.quantity)} ${row.original.unit || ''}`}
        </span>
      ),
    },
    {
      accessorKey: 'invoice_number',
      header: 'Invoice Number',
      cell: ({ row }) => (
        <span className="text-xs font-medium text-gray-700">{row.original.invoice_number || '-'}</span>
      ),
    },
    {
      accessorKey: 'delivery_city',
      header: 'Location',
      cell: ({ row }) => (
        <span className="text-xs font-semibold text-navy-900">
          {row.original.delivery_city || '-'}
        </span>
      ),
    },
    {
      accessorKey: 'status',
      header: 'Status',
      cell: ({ row }) => (
        <StatusBadge
          status={row.original.status || 'expected'}
          colors={{
            available: 'bg-emerald-50 text-emerald-700 border-emerald-200',
            verification_pending: 'bg-amber-50 text-amber-700 border-amber-200',
            received: 'bg-blue-50 text-blue-700 border-blue-200',
            dispatched: 'bg-indigo-50 text-indigo-700 border-indigo-200',
            delivered: 'bg-teal-50 text-teal-700 border-teal-200',
          }}
        />
      ),
    },
    {
      accessorKey: 'created_at',
      header: 'Received Date',
      cell: ({ row }) => (
        <span className="text-xs text-gray-500">{formatDate(row.original.created_at)}</span>
      ),
    },
    {
      id: 'actions',
      header: '',
      cell: ({ row }) =>
        canManage && EDITABLE_STATUSES.includes(row.original.status) ? (
          <div className="flex items-center gap-1 justify-end">
            <Button variant="ghost" size="sm" className="h-7 px-2" onClick={() => openEdit(row.original)} aria-label={`Edit ${row.original.party_name}`}>
              <Pencil className="w-3.5 h-3.5" />
            </Button>
            <Button variant="ghost" size="sm" className="h-7 px-2 text-red-600" onClick={() => setDeleteTarget(row.original)} aria-label={`Delete ${row.original.party_name}`}>
              <Trash2 className="w-3.5 h-3.5" />
            </Button>
          </div>
        ) : null,
    },
  ]

  const field = (key: keyof typeof EMPTY_FORM) => ({
    value: formData[key],
    onChange: (e: React.ChangeEvent<HTMLInputElement>) => setFormData({ ...formData, [key]: e.target.value }),
  })

  return (
    <div className="space-y-6">
      <PageHeader
        title="Goods & Invoices Register"
        description="Record SALES (bulk orders for receiver companies) and ARA (exchange / return from individuals) goods entries"
        actions={
          <div className="flex items-center gap-2">
            <Button
              variant="outline"
              size="sm"
              className="border-gray-300 text-xs"
              disabled={goods.length === 0}
              onClick={() => {
                const csv = toCsv(
                  ['Type', 'Party Name', 'Mobile Number', 'Model Number', 'Quantity', 'Invoice Number', 'Location', 'Status', 'Received'],
                  visibleGoods.map(g => [
                    g.entry_type === 'ara' ? 'ARA' : 'SALES',
                    g.party_name, g.contact_number, g.model_number,
                    g.entry_type === 'ara' ? null : Number(g.quantity),
                    g.invoice_number, g.delivery_city, g.status, formatDate(g.created_at),
                  ])
                )
                downloadCsv(`goods_register_${todayIST()}.csv`, csv)
              }}
            >
              <Download className="w-3.5 h-3.5 mr-1.5" />
              Export CSV
            </Button>
            <Button
              size="sm"
              className="bg-navy-900 hover:bg-navy-950 text-white font-semibold text-xs"
              onClick={openCreate}
              disabled={!canManage}
              title={canManage ? undefined : 'You do not have permission to add goods entries'}
            >
              <Plus className="w-4 h-4 mr-1.5" />
              New Goods Entry
            </Button>
          </div>
        }
      />

      <div className="flex items-center gap-2" role="group" aria-label="Filter by entry type">
        {(['all', 'sales', 'ara'] as const).map(t => (
          <Button
            key={t}
            type="button"
            size="sm"
            variant={typeFilter === t ? 'default' : 'outline'}
            className={`text-xs ${typeFilter === t ? '' : 'border-gray-300'}`}
            aria-pressed={typeFilter === t}
            onClick={() => setTypeFilter(t)}
          >
            {t === 'all' ? 'All Entries' : ENTRY_LABELS[t]}
          </Button>
        ))}
      </div>

      <DataTable
        columns={columns}
        data={visibleGoods}
        loading={loading}
        searchColumn="search_text"
        searchPlaceholder="Search party, mobile, model or invoice..."
        emptyTitle="No goods entries recorded"
        emptyDescription="SALES and ARA goods entries will show up here."
      />

      {/* New Goods Entry Modal */}
      <Dialog
        open={isCreateOpen}
        onOpenChange={(open) => {
          if (isSubmitting) return
          setIsCreateOpen(open)
          if (!open) setEditingId(null)
        }}
      >
        <DialogContent className="max-w-2xl max-h-[90vh] overflow-y-auto">
          <DialogHeader>
            <DialogTitle className="text-lg font-bold text-navy-950">{editingId ? 'Edit Goods Entry' : 'Record New Goods Entry'}</DialogTitle>
            <DialogDescription className="text-xs text-gray-500">
              SALES: bulk order for a receiver company. ARA: exchange / return from an individual person.
            </DialogDescription>
          </DialogHeader>
          <form onSubmit={handleCreateGoods} className="space-y-4 pt-2">
            <div className="space-y-1">
              <Label className="text-xs font-semibold">Entry Type *</Label>
              <div className="grid grid-cols-2 gap-2" role="radiogroup" aria-label="Entry type">
                {(['sales', 'ara'] as const).map(t => (
                  <button
                    key={t}
                    type="button"
                    role="radio"
                    aria-checked={entryType === t}
                    onClick={() => setEntryType(t)}
                    className={`rounded-lg border px-3 py-2 text-left transition-colors ${
                      entryType === t ? 'border-navy-900 bg-navy-50 ring-1 ring-navy-900' : 'border-gray-200 hover:bg-gray-50'
                    }`}
                  >
                    <span className="block text-sm font-bold text-navy-950">{ENTRY_LABELS[t]}</span>
                    <span className="block text-[11px] text-gray-500">
                      {t === 'sales' ? 'Bulk order — receiver company' : 'Exchange / return — individual person'}
                    </span>
                  </button>
                ))}
              </div>
            </div>

            {entryType === 'sales' ? (
              <>
                <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
                  <div className="space-y-1">
                    <Label htmlFor="g-party" className="text-xs font-semibold">Party Name (Receiver Company) *</Label>
                    <Input id="g-party" required placeholder="e.g. Reliance Retail" {...field('party_name')} />
                  </div>
                  <div className="space-y-1">
                    <Label htmlFor="g-location" className="text-xs font-semibold">Location *</Label>
                    <Input id="g-location" required placeholder="e.g. Bhiwandi" {...field('location')} />
                  </div>
                </div>
                <div className="grid grid-cols-1 sm:grid-cols-3 gap-3">
                  <div className="space-y-1">
                    <Label htmlFor="g-model" className="text-xs font-semibold">Model Number *</Label>
                    <Input id="g-model" required placeholder="e.g. WM-7KG-FL200" {...field('model_number')} />
                  </div>
                  <div className="space-y-1">
                    <Label htmlFor="g-qty" className="text-xs font-semibold">Quantity *</Label>
                    <Input id="g-qty" required type="number" min="0" step="any" placeholder="450" {...field('quantity')} />
                  </div>
                  <div className="space-y-1">
                    <Label htmlFor="g-invoice" className="text-xs font-semibold">Invoice Number *</Label>
                    <Input id="g-invoice" required placeholder="e.g. INV-2026-0901" {...field('invoice_number')} />
                  </div>
                </div>
              </>
            ) : (
              <>
                <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
                  <div className="space-y-1">
                    <Label htmlFor="g-party" className="text-xs font-semibold">Party Name (Person) *</Label>
                    <Input id="g-party" required placeholder="e.g. Ramesh Patil" {...field('party_name')} />
                  </div>
                  <div className="space-y-1">
                    <Label htmlFor="g-mobile" className="text-xs font-semibold">Mobile Number *</Label>
                    <Input id="g-mobile" required type="tel" inputMode="tel" placeholder="e.g. 98201 12345" {...field('mobile_number')} />
                  </div>
                </div>
                <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
                  <div className="space-y-1">
                    <Label htmlFor="g-model" className="text-xs font-semibold">Model Number *</Label>
                    <Input id="g-model" required placeholder="e.g. WM-7KG-FL200" {...field('model_number')} />
                  </div>
                  <div className="space-y-1">
                    <Label htmlFor="g-location" className="text-xs font-semibold">Location *</Label>
                    <Input id="g-location" required placeholder="e.g. Thane West" {...field('location')} />
                  </div>
                </div>
              </>
            )}

            <DialogFooter className="pt-3">
              <Button type="button" variant="outline" onClick={() => setIsCreateOpen(false)} disabled={isSubmitting}>
                Cancel
              </Button>
              <Button
                type="submit"
                disabled={isSubmitting}
                className="bg-navy-900 hover:bg-navy-950 text-white font-semibold flex items-center gap-1.5"
              >
                {isSubmitting ? (
                  <>
                    <Loader2 className="w-4 h-4 animate-spin" />
                    <span>Saving...</span>
                  </>
                ) : (
                  <span>Save {ENTRY_LABELS[entryType]} Entry</span>
                )}
              </Button>
            </DialogFooter>
          </form>
        </DialogContent>
      </Dialog>
      <ConfirmDialog
        open={Boolean(deleteTarget)}
        onOpenChange={(o) => !o && !deleting && setDeleteTarget(null)}
        title="Delete goods entry?"
        description={deleteTarget ? `${deleteTarget.party_name} — ${deleteTarget.model_number || ''} will be removed. This cannot be undone.` : ''}
        confirmLabel="Delete"
        variant="destructive"
        loading={deleting}
        onConfirm={handleDelete}
      />
    </div>
  )
}
