'use client'

import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase/client'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from '@/components/ui/dialog'
import { Loader2 } from 'lucide-react'
import { toast } from '@/lib/hooks/use-toast'
import { getErrorMessage } from '@/lib/utils/errors'
import { parseAmount } from '@/lib/utils/validation'
import { formatNumber } from '@/lib/utils/formatting'

export interface OperationItem {
  id: string
  label: string
  expected_quantity: number
}

/** Records the counted (actual / damaged) quantity of each line and completes the operation. */
export function CompleteOperationDialog({
  operation,
  onOpenChange,
  onCompleted,
}: {
  operation: { id: string; vehicle_reg: string; items: OperationItem[] } | null
  onOpenChange: (open: boolean) => void
  onCompleted: () => void
}) {
  const [counts, setCounts] = useState<Record<string, { actual: string; damaged: string }>>({})
  const [saving, setSaving] = useState(false)

  useEffect(() => {
    if (!operation) return
    setCounts(Object.fromEntries(operation.items.map(i => [i.id, { actual: String(i.expected_quantity), damaged: '0' }])))
  }, [operation])

  const set = (id: string, key: 'actual' | 'damaged', value: string) =>
    setCounts(c => ({ ...c, [id]: { ...c[id], [key]: value } }))

  const handleComplete = async () => {
    if (!operation || saving) return
    const actuals = []
    for (const item of operation.items) {
      const actual = parseAmount(counts[item.id]?.actual ?? '')
      const damaged = counts[item.id]?.damaged?.trim() ? parseAmount(counts[item.id].damaged) : 0
      if (Number.isNaN(actual) || actual < 0 || Number.isNaN(damaged) || damaged < 0) {
        return toast({ title: `Check the counts for ${item.label}`, description: 'Enter 0 or more.', variant: 'error' })
      }
      if (damaged > actual) {
        return toast({ title: `Damaged is more than counted for ${item.label}`, variant: 'error' })
      }
      actuals.push({ item_id: item.id, actual_quantity: actual, damaged_quantity: damaged })
    }

    setSaving(true)
    try {
      const { error } = await (createClient() as any).rpc('complete_loading_operation', {
        p_operation_id: operation.id,
        p_actuals: actuals,
      })
      if (error) throw error
      const short = operation.items.filter(i => parseAmount(counts[i.id]?.actual ?? '') !== i.expected_quantity).length
      toast({
        title: 'Operation completed',
        description: short ? `${short} line(s) differ from the expected count and are flagged.` : 'All counts match.',
        variant: short ? 'warning' : 'success',
      })
      onOpenChange(false)
      onCompleted()
    } catch (err) {
      toast({ title: 'Could not complete operation', description: getErrorMessage(err), variant: 'error' })
    } finally {
      setSaving(false)
    }
  }

  return (
    <Dialog open={Boolean(operation)} onOpenChange={(o) => !saving && onOpenChange(o)}>
      <DialogContent className="max-w-lg max-h-[90vh] overflow-y-auto">
        <DialogHeader>
          <DialogTitle className="text-lg font-bold text-navy-950">Complete Operation — {operation?.vehicle_reg}</DialogTitle>
          <DialogDescription className="text-xs text-gray-500">
            Enter what was actually counted. Shortages and excess are flagged automatically.
          </DialogDescription>
        </DialogHeader>
        {operation && operation.items.length === 0 ? (
          <p className="text-xs text-gray-500">No consignment lines on this operation — it will simply be marked completed.</p>
        ) : (
          <div className="space-y-2">
            <div className="grid grid-cols-[1fr_5rem_5rem] gap-2 text-[11px] font-semibold uppercase text-gray-500">
              <span>Consignment (expected)</span><span>Counted</span><span>Damaged</span>
            </div>
            {operation?.items.map(item => (
              <div key={item.id} className="grid grid-cols-[1fr_5rem_5rem] gap-2 items-center">
                <span className="text-xs text-navy-950 truncate">
                  <span className="font-semibold">{item.label}</span> ({formatNumber(item.expected_quantity)})
                </span>
                <Input aria-label={`Counted quantity for ${item.label}`} type="number" min="0" step="any" className="h-8 text-xs"
                  value={counts[item.id]?.actual ?? ''} onChange={(e) => set(item.id, 'actual', e.target.value)} />
                <Input aria-label={`Damaged quantity for ${item.label}`} type="number" min="0" step="any" className="h-8 text-xs"
                  value={counts[item.id]?.damaged ?? ''} onChange={(e) => set(item.id, 'damaged', e.target.value)} />
              </div>
            ))}
          </div>
        )}
        <DialogFooter className="pt-2">
          <Button type="button" variant="outline" onClick={() => onOpenChange(false)} disabled={saving}>Cancel</Button>
          <Button type="button" onClick={handleComplete} disabled={saving} className="bg-navy-900 hover:bg-navy-950 text-white font-semibold flex items-center gap-1.5">
            {saving ? (<><Loader2 className="w-4 h-4 animate-spin" /><span>Saving...</span></>) : <span>Mark Completed</span>}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  )
}
