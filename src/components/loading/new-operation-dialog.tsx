'use client'

import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase/client'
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
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from '@/components/ui/select'
import { Loader2 } from 'lucide-react'
import { toast } from '@/lib/hooks/use-toast'
import { getErrorMessage } from '@/lib/utils/errors'
import { todayIST } from '@/lib/utils/validation'

const NONE = '__none__'

interface Option { id: string; label: string; sub?: string }

const emptyForm = () => ({
  operation_type: 'loading' as 'loading' | 'unloading',
  operation_date: todayIST(),
  vehicle_id: '',
  driver_id: NONE,
  warehouse_id: NONE,
  dispatch_id: NONE,
  remarks: '',
  goods: [] as string[],
  crew: [] as string[],
})

/** Goods that can be put on a truck vs. goods arriving at the godown. */
const GOODS_STATUS = {
  loading: ['available', 'reserved'],
  unloading: ['expected', 'received', 'verification_pending'],
}

export function NewOperationDialog({
  open,
  onOpenChange,
  onCreated,
}: {
  open: boolean
  onOpenChange: (open: boolean) => void
  onCreated: () => void
}) {
  const [form, setForm] = useState(emptyForm())
  const [saving, setSaving] = useState(false)
  const [vehicles, setVehicles] = useState<Option[]>([])
  const [drivers, setDrivers] = useState<Option[]>([])
  const [warehouses, setWarehouses] = useState<Option[]>([])
  const [dispatches, setDispatches] = useState<Option[]>([])
  const [staff, setStaff] = useState<Option[]>([])
  const [goods, setGoods] = useState<Option[]>([])

  // Lists for the pickers (reloaded each time the dialog opens)
  useEffect(() => {
    if (!open) return
    const supabase = createClient()
    Promise.all([
      supabase.from('vehicles').select('id, registration_number').neq('status', 'inactive').order('registration_number'),
      supabase.from('drivers').select('id, full_name').eq('employment_status', 'active').order('full_name'),
      supabase.from('warehouses').select('id, name').eq('is_active', true).order('name'),
      supabase.from('dispatches').select('id, dispatch_number').in('status', ['planned', 'loading', 'in_transit']).order('created_at', { ascending: false }),
      supabase.from('staff_members').select('id, full_name, staff_type').eq('employment_status', 'active').order('full_name'),
    ]).then(([v, d, w, dp, s]) => {
      const err = [v, d, w, dp, s].find(r => r.error)?.error
      if (err) toast({ title: 'Could not load all lists', description: getErrorMessage(err), variant: 'error' })
      setVehicles(((v.data as any[]) || []).map(x => ({ id: x.id, label: x.registration_number })))
      setDrivers(((d.data as any[]) || []).map(x => ({ id: x.id, label: x.full_name })))
      setWarehouses(((w.data as any[]) || []).map(x => ({ id: x.id, label: x.name })))
      setDispatches(((dp.data as any[]) || []).map(x => ({ id: x.id, label: x.dispatch_number })))
      setStaff(((s.data as any[]) || []).map(x => ({ id: x.id, label: x.full_name, sub: String(x.staff_type || '').replace(/_/g, ' ') })))
    })
  }, [open])

  // Goods list depends on loading vs unloading
  useEffect(() => {
    if (!open) return
    ;(createClient().from('goods_receipts') as any)
      .select('id, party_name, invoice_number, model_number, product_name, quantity, unit, delivery_city')
      .in('status', GOODS_STATUS[form.operation_type])
      .order('created_at', { ascending: false })
      .limit(200)
      .then(({ data, error }: any) => {
        if (error) toast({ title: 'Could not load goods', description: getErrorMessage(error), variant: 'error' })
        setGoods(((data as any[]) || []).map(g => ({
          id: g.id,
          label: g.party_name || g.invoice_number || 'Goods',
          sub: `${g.model_number || g.product_name || '-'} • ${Number(g.quantity) || 0} ${g.unit || ''} • ${g.delivery_city || '-'}`,
        })))
      })
    // Selected goods from the other list no longer apply
    setForm(f => ({ ...f, goods: [] }))
  }, [open, form.operation_type])

  const toggle = (key: 'goods' | 'crew', id: string) =>
    setForm(f => ({ ...f, [key]: f[key].includes(id) ? f[key].filter(x => x !== id) : [...f[key], id] }))

  const close = (o: boolean) => {
    if (saving) return
    onOpenChange(o)
    if (!o) setForm(emptyForm())
  }

  const handleSave = async (e: React.FormEvent) => {
    e.preventDefault()
    if (saving) return
    if (!form.vehicle_id) return toast({ title: 'Select the vehicle', variant: 'error' })
    if (!form.operation_date) return toast({ title: 'Select the date', variant: 'error' })

    setSaving(true)
    try {
      const pick = (v: string) => (v === NONE ? null : v)
      const { error } = await (createClient() as any).rpc('create_loading_operation', {
        p_operation_type: form.operation_type,
        p_operation_date: form.operation_date,
        p_vehicle_id: form.vehicle_id,
        p_driver_id: pick(form.driver_id),
        p_warehouse_id: pick(form.warehouse_id),
        p_dispatch_id: pick(form.dispatch_id),
        p_remarks: form.remarks.trim() || null,
        p_goods: form.goods,
        p_staff: form.crew,
      })
      if (error) throw error
      toast({
        title: 'Operation scheduled',
        description: `${form.operation_type === 'loading' ? 'Loading' : 'Unloading'} with ${form.goods.length} consignment(s) and ${form.crew.length} crew.`,
        variant: 'success',
      })
      setForm(emptyForm())
      onOpenChange(false)
      onCreated()
    } catch (err) {
      toast({ title: 'Operation NOT saved', description: getErrorMessage(err), variant: 'error' })
    } finally {
      setSaving(false)
    }
  }

  const picker = (label: string, value: string, onChange: (v: string) => void, options: Option[], optional = true) => (
    <div className="space-y-1">
      <Label className="text-xs font-semibold">{label}{optional ? '' : ' *'}</Label>
      <Select value={value} onValueChange={onChange}>
        <SelectTrigger><SelectValue placeholder={options.length ? `Select ${label.toLowerCase()}` : 'None available'} /></SelectTrigger>
        <SelectContent>
          {optional && <SelectItem value={NONE}>None</SelectItem>}
          {options.map(o => <SelectItem key={o.id} value={o.id}>{o.label}</SelectItem>)}
        </SelectContent>
      </Select>
    </div>
  )

  const checklist = (key: 'goods' | 'crew', options: Option[], empty: string) =>
    options.length === 0 ? (
      <p className="text-[11px] text-gray-500">{empty}</p>
    ) : (
      <div className="max-h-36 overflow-y-auto rounded border border-gray-200 divide-y divide-gray-100">
        {options.map(o => (
          <label key={o.id} className="flex items-center gap-2 px-2 py-1.5 text-xs cursor-pointer hover:bg-slate-50">
            <input type="checkbox" className="h-3.5 w-3.5" checked={form[key].includes(o.id)} onChange={() => toggle(key, o.id)} />
            <span className="font-semibold text-navy-950 truncate">{o.label}</span>
            {o.sub && <span className="text-gray-500 truncate capitalize">{o.sub}</span>}
          </label>
        ))}
      </div>
    )

  return (
    <Dialog open={open} onOpenChange={close}>
      <DialogContent className="max-w-2xl max-h-[90vh] overflow-y-auto">
        <DialogHeader>
          <DialogTitle className="text-lg font-bold text-navy-950">New Loading / Unloading Operation</DialogTitle>
          <DialogDescription className="text-xs text-gray-500">
            Schedule the operation; start it from the list when the crew begins, and record actual counts when it is done.
          </DialogDescription>
        </DialogHeader>
        <form onSubmit={handleSave} className="space-y-4 pt-2">
          <div className="grid grid-cols-1 sm:grid-cols-3 gap-3">
            <div className="space-y-1">
              <Label className="text-xs font-semibold">Type *</Label>
              <Select value={form.operation_type} onValueChange={(v) => setForm(f => ({ ...f, operation_type: v as 'loading' | 'unloading' }))}>
                <SelectTrigger><SelectValue /></SelectTrigger>
                <SelectContent>
                  <SelectItem value="loading">Loading (godown → truck)</SelectItem>
                  <SelectItem value="unloading">Unloading (truck → godown)</SelectItem>
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-1">
              <Label htmlFor="op-date" className="text-xs font-semibold">Date *</Label>
              <Input id="op-date" type="date" required value={form.operation_date} onChange={(e) => setForm(f => ({ ...f, operation_date: e.target.value }))} />
            </div>
            {picker('Vehicle', form.vehicle_id, (v) => setForm(f => ({ ...f, vehicle_id: v })), vehicles, false)}
          </div>
          <div className="grid grid-cols-1 sm:grid-cols-3 gap-3">
            {picker('Driver', form.driver_id, (v) => setForm(f => ({ ...f, driver_id: v })), drivers)}
            {picker('Warehouse', form.warehouse_id, (v) => setForm(f => ({ ...f, warehouse_id: v })), warehouses)}
            {picker('Dispatch', form.dispatch_id, (v) => setForm(f => ({ ...f, dispatch_id: v })), dispatches)}
          </div>
          <div className="space-y-1">
            <Label className="text-xs font-semibold">Consignments ({form.goods.length} selected)</Label>
            {checklist('goods', goods, form.operation_type === 'loading' ? 'No goods are available in the godown.' : 'No incoming goods are expected.')}
          </div>
          <div className="space-y-1">
            <Label className="text-xs font-semibold">Labour crew ({form.crew.length} selected)</Label>
            {checklist('crew', staff, 'No active staff registered.')}
          </div>
          <div className="space-y-1">
            <Label htmlFor="op-remarks" className="text-xs font-semibold">Remarks</Label>
            <Input id="op-remarks" placeholder="e.g. Dock 2, fragile cartons on top" value={form.remarks} onChange={(e) => setForm(f => ({ ...f, remarks: e.target.value }))} />
          </div>
          <DialogFooter className="pt-2">
            <Button type="button" variant="outline" onClick={() => close(false)} disabled={saving}>Cancel</Button>
            <Button type="submit" disabled={saving} className="bg-navy-900 hover:bg-navy-950 text-white font-semibold flex items-center gap-1.5">
              {saving ? (<><Loader2 className="w-4 h-4 animate-spin" /><span>Saving...</span></>) : <span>Schedule Operation</span>}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  )
}
