'use client'

import { useState } from 'react'
import { createClient } from '@/lib/supabase/client'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from '@/components/ui/card'
import { StatusBadge } from '@/components/shared/status-badge'
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from '@/components/ui/dialog'
import { CalendarPlus, Loader2 } from 'lucide-react'
import { toast } from '@/lib/hooks/use-toast'
import { getErrorMessage } from '@/lib/utils/errors'
import { todayIST } from '@/lib/utils/validation'
import { formatDate } from '@/lib/utils/formatting'
import { monthPeriod } from '@/lib/payroll'

export interface PayrollPeriod {
  id: string
  period_name: string
  start_date: string
  end_date: string
  status: 'draft' | 'review' | 'approved' | 'finalized' | 'cancelled'
}


const STATUS_HELP: Record<PayrollPeriod['status'], string> = {
  draft: 'Not generated yet',
  review: 'Generated — check and adjust, then approve',
  approved: 'Approved — salaries can be settled',
  finalized: 'Finalized',
  cancelled: 'Cancelled',
}

export function PayrollPeriods({
  periods,
  selectedId,
  onSelect,
  onChanged,
  canManage,
}: {
  periods: PayrollPeriod[]
  selectedId: string | null
  onSelect: (id: string) => void
  onChanged: (selectId?: string) => void
  canManage: boolean
}) {
  const [busy, setBusy] = useState<string | null>(null)
  const [isNewOpen, setIsNewOpen] = useState(false)
  const [month, setMonth] = useState(todayIST().slice(0, 7))
  const [creating, setCreating] = useState(false)

  const run = async (period: PayrollPeriod, action: 'generate' | 'approve' | 'cancel') => {
    const confirmText = {
      generate: period.status === 'review'
        ? `Regenerate ${period.period_name}? Any adjustments you made will be replaced.`
        : null,
      approve: `Approve ${period.period_name}? Advances will be recovered and the payroll can no longer be changed.`,
      cancel: `Cancel ${period.period_name}? Its calculated entries will be removed.`,
    }[action]
    if (confirmText && !window.confirm(confirmText)) return

    setBusy(period.id)
    try {
      const fn = { generate: 'generate_payroll', approve: 'approve_payroll', cancel: 'cancel_payroll_period' }[action]
      const { data, error } = await (createClient() as any).rpc(fn, { p_period_id: period.id })
      if (error) throw error
      toast({
        title: action === 'generate' ? 'Payroll generated' : action === 'approve' ? 'Payroll approved' : 'Payroll cancelled',
        description: action === 'generate'
          ? `${Number(data) || 0} salary entr${Number(data) === 1 ? 'y' : 'ies'} calculated from attendance, wages and trips.`
          : action === 'approve' ? 'Advances recovered. You can now settle each salary.' : undefined,
        variant: 'success',
      })
      onChanged(period.id)
    } catch (err) {
      toast({ title: 'Payroll action failed', description: getErrorMessage(err), variant: 'error' })
    } finally {
      setBusy(null)
    }
  }

  const createPeriod = async (e: React.FormEvent) => {
    e.preventDefault()
    if (creating || !/^\d{4}-\d{2}$/.test(month)) return
    const { name, start, end } = monthPeriod(month)
    setCreating(true)
    try {
      const supabase = createClient()
      const { data: auth } = await supabase.auth.getUser()
      if (!auth.user) throw new Error('Session expired. Please sign in again.')
      const { data, error } = await (supabase.from('payroll_periods') as any)
        .insert([{ period_name: name, start_date: start, end_date: end, created_by: auth.user.id }])
        .select('id')
      if (error) throw error
      toast({ title: 'Payroll period created', description: `${name} — now click Generate.`, variant: 'success' })
      setIsNewOpen(false)
      onChanged(data?.[0]?.id)
    } catch (err) {
      toast({ title: 'Could not create period', description: getErrorMessage(err), variant: 'error' })
    } finally {
      setCreating(false)
    }
  }

  return (
    <Card className="border-gray-200/80 shadow-sm">
      <CardHeader className="pb-3 flex flex-row items-start justify-between gap-2 space-y-0">
        <div>
          <CardTitle className="text-sm font-bold text-navy-950">Payroll Periods</CardTitle>
          <CardDescription className="text-xs">Create a month, generate salaries, review, approve, then settle.</CardDescription>
        </div>
        <Button size="sm" className="text-xs" onClick={() => setIsNewOpen(true)} disabled={!canManage}>
          <CalendarPlus className="w-3.5 h-3.5 mr-1.5" /> New Period
        </Button>
      </CardHeader>
      <CardContent className="p-0 divide-y divide-gray-100">
        {periods.length === 0 && <p className="p-4 text-xs text-gray-500">No payroll periods yet. Create one to calculate salaries.</p>}
        {periods.map(p => {
          const selected = p.id === selectedId
          const working = busy === p.id
          return (
            <div key={p.id} className={`p-3 flex flex-wrap items-center gap-2 ${selected ? 'bg-navy-50' : ''}`}>
              <button
                type="button"
                className="flex-1 min-w-[12rem] text-left"
                onClick={() => onSelect(p.id)}
                aria-pressed={selected}
              >
                <span className="text-xs font-bold text-navy-950 block">{p.period_name}</span>
                <span className="text-[11px] text-gray-500">{formatDate(p.start_date)} – {formatDate(p.end_date)} • {STATUS_HELP[p.status]}</span>
              </button>
              <StatusBadge status={p.status} colors={{
                draft: 'bg-gray-100 text-gray-700 border-gray-200',
                review: 'bg-amber-50 text-amber-800 border-amber-200',
                approved: 'bg-emerald-50 text-emerald-800 border-emerald-200',
                finalized: 'bg-emerald-50 text-emerald-800 border-emerald-200',
                cancelled: 'bg-rose-50 text-rose-800 border-rose-200',
              }} />
              {canManage && (p.status === 'draft' || p.status === 'review') && (
                <>
                  <Button size="sm" variant="outline" className="h-7 text-xs" disabled={working} onClick={() => run(p, 'generate')}>
                    {working ? <Loader2 className="w-3.5 h-3.5 animate-spin" /> : p.status === 'review' ? 'Regenerate' : 'Generate'}
                  </Button>
                  {p.status === 'review' && (
                    <Button size="sm" className="h-7 text-xs" disabled={working} onClick={() => run(p, 'approve')}>Approve</Button>
                  )}
                  <Button size="sm" variant="outline" className="h-7 text-xs text-rose-700" disabled={working} onClick={() => run(p, 'cancel')}>
                    Cancel
                  </Button>
                </>
              )}
            </div>
          )
        })}
      </CardContent>

      <Dialog open={isNewOpen} onOpenChange={(o) => !creating && setIsNewOpen(o)}>
        <DialogContent className="max-w-sm">
          <DialogHeader>
            <DialogTitle className="text-lg font-bold text-navy-950">New Payroll Period</DialogTitle>
            <DialogDescription className="text-xs text-gray-500">Payroll runs per calendar month.</DialogDescription>
          </DialogHeader>
          <form onSubmit={createPeriod} className="space-y-3 pt-2">
            <div className="space-y-1">
              <Label htmlFor="pp-month" className="text-xs font-semibold">Month *</Label>
              <Input id="pp-month" type="month" required value={month} max={todayIST().slice(0, 7)} onChange={(e) => setMonth(e.target.value)} />
              {/^\d{4}-\d{2}$/.test(month) && (
                <p className="text-[11px] text-gray-500">
                  {monthPeriod(month).name}: {formatDate(monthPeriod(month).start)} – {formatDate(monthPeriod(month).end)}
                </p>
              )}
            </div>
            <DialogFooter className="pt-2">
              <Button type="button" variant="outline" onClick={() => setIsNewOpen(false)} disabled={creating}>Cancel</Button>
              <Button type="submit" disabled={creating}>{creating ? 'Creating…' : 'Create Period'}</Button>
            </DialogFooter>
          </form>
        </DialogContent>
      </Dialog>
    </Card>
  )
}
