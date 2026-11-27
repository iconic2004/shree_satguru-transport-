'use client'

import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase/client'
import { KPICard } from '@/components/shared/kpi-card'
import { PageHeader } from '@/components/shared/page-header'
import { QuickActions } from '@/components/dashboard/quick-actions'
import { StatusBadge } from '@/components/shared/status-badge'
import { formatCurrency, formatDate, formatNumber } from '@/lib/utils/formatting'
import {
  Package,
  Clock,
  CheckCircle2,
  Warehouse,
  Truck,
  MapPin,
  AlertTriangle,
  Users,
  CalendarCheck,
  TrendingUp,
  Receipt,
  DollarSign,
  AlertCircle,
  FileText,
  RotateCcw,
  ShieldAlert,
  ArrowUpRight,
  ArrowDownRight,
} from 'lucide-react'
import dynamic from 'next/dynamic'

// Charts load separately so the charting library does not delay the dashboard.
const chartPlaceholder = () => <div className="h-full w-full animate-pulse rounded-lg bg-slate-100" aria-hidden="true" />
const DeliveriesChart = dynamic(() => import('@/components/dashboard/charts').then(m => m.DeliveriesChart), {
  ssr: false,
  loading: chartPlaceholder,
})
const ProfitChart = dynamic(() => import('@/components/dashboard/charts').then(m => m.ProfitChart), {
  ssr: false,
  loading: chartPlaceholder,
})
import { Card, CardContent, CardHeader, CardTitle, CardDescription } from '@/components/ui/card'
import { Button } from '@/components/ui/button'
import Link from 'next/link'
import { useSearchParams } from 'next/navigation'
import { Suspense } from 'react'
import { useUser } from '@/lib/hooks/use-user'
import { toast } from '@/lib/hooks/use-toast'
import { getErrorMessage } from '@/lib/utils/errors'
import { todayIST, addDays } from '@/lib/utils/validation'
import { roundMoney, sumBy } from '@/lib/utils/finance'
import { countRows, fetchAll, istDayStart } from '@/lib/supabase/fetch-all'
import { istDate, weeklyDeliveryPerformance, successRate, monthlyProfitability, expiringDocuments, type ExpiringDoc } from '@/lib/dashboard-metrics'

const IN_GODOWN = ['received', 'verification_pending', 'available', 'reserved', 'partially_dispatched', 'damaged', 'on_hold']
const OPEN_DELIVERY = ['pending', 'assigned', 'loaded', 'in_transit', 'rescheduled', 'on_hold']

function DeniedNotice() {
  const searchParams = useSearchParams()
  const denied = searchParams.get('denied')
  if (!denied) return null
  return (
    <div role="alert" className="flex items-start gap-2 rounded-lg border border-amber-200 bg-amber-50 p-3 text-xs text-amber-900">
      <ShieldAlert className="w-4 h-4 flex-shrink-0 mt-0.5" />
      <span>You do not have permission to open <span className="font-mono font-semibold">{denied}</span>. Contact an administrator if you need access.</span>
    </div>
  )
}

export default function DashboardPage() {
  const [loading, setLoading] = useState(true)
  const { can, profile, loading: userLoading } = useUser()
  const showFinance = can('VIEW_FINANCIAL_REPORTS')
  const canSeeGoods = can('VIEW_GOODS')
  const canSeeDispatch = can('VIEW_DISPATCH')

  const [metrics, setMetrics] = useState({
    goodsReceivedToday: 0,
    goodsAwaitingVerification: 0,
    goodsAvailableDispatch: 0,
    goodsInWarehouse: 0,
    deliveriesScheduled: 0,
    completedDeliveries: 0,
    pendingDeliveries: 0,
    failedDeliveries: 0,
    trucksOnRoad: 0,
    fleetSize: 0,
    staffPresentToday: 0,
    staffMarkedToday: 0,
    totalRevenueMonth: 0,
    totalExpensesMonth: 0,
    estimatedProfit: 0,
    customerOutstanding: 0,
    advancesThisMonth: 0,
  })

  const [recentArrivals, setRecentArrivals] = useState<any[]>([])
  const [recentDispatches, setRecentDispatches] = useState<any[]>([])
  const [expiringDocs, setExpiringDocs] = useState<ExpiringDoc[]>([])
  const [performanceData, setPerformanceData] = useState<ReturnType<typeof weeklyDeliveryPerformance>>([])
  const [revenueExpenseData, setRevenueExpenseData] = useState<ReturnType<typeof monthlyProfitability>>([])

  useEffect(() => {
    // Wait for the profile so role-dependent queries are only issued when permitted.
    if (!profile) {
      // Profile could not be loaded: stop the spinner instead of waiting forever.
      if (!userLoading) setLoading(false)
      return
    }
    let cancelled = false

    async function loadDashboardData() {
      try {
        const supabase = createClient()
        const today = todayIST()
        const monthStart = `${today.slice(0, 7)}-01`
        const sixMonthsAgo = addDays(monthStart, -186)

        const weekAgo = addDays(today, -7)
        // Counts are exact server-side counts and lists are paged, so nothing
        // is silently cut off at the API's 1000-row limit.
        const count = (table: string, filter: (q: any) => any) =>
          countRows(() => filter((supabase.from(table as any) as any).select('id', { count: 'exact', head: true })))
        const [
          goodsReceivedToday,
          goodsAwaitingVerification,
          goodsAvailableDispatch,
          goodsInWarehouse,
          openDeliveries,
          recentGoodsRes,
          dispatchesRes,
          vehiclesRes,
          driversRes,
          deliveries,
          staffAttRes,
          driverAttRes,
          invoices,
          expenses,
          advances,
        ] = await Promise.all([
          count('goods_receipts', q => q.gte('created_at', istDayStart(today))),
          count('goods_receipts', q => q.eq('status', 'verification_pending')),
          count('goods_receipts', q => q.eq('status', 'available')),
          count('goods_receipts', q => q.in('status', IN_GODOWN)),
          count('deliveries', q => q.in('status', OPEN_DELIVERY)),
          supabase.from('goods_receipts').select('id, invoice_number, product_name, status, delivery_city, created_at, entry_type, party_name, companies(name)').order('created_at', { ascending: false }).limit(5),
          // Today's trips plus any still on the road, however old
          supabase.from('dispatches').select('id, dispatch_number, dispatch_date, status, planned_distance_km, vehicles(registration_number), drivers(full_name), dispatch_stops(id)')
            .or(`dispatch_date.eq.${today},status.in.(in_transit,loading)`)
            .order('created_at', { ascending: false }).limit(5),
          supabase.from('vehicles').select('registration_number, status, insurance_expiry, fitness_expiry, permit_expiry, puc_expiry'),
          supabase.from('drivers').select('full_name, licence_expiry').eq('employment_status', 'active'),
          fetchAll(() => supabase.from('deliveries').select('id, status, updated_at').gte('updated_at', istDayStart(weekAgo))),
          supabase.from('staff_attendance').select('status').eq('attendance_date', today),
          supabase.from('driver_attendance').select('status').eq('attendance_date', today),
          showFinance ? fetchAll(() => supabase.from('invoices').select('id, invoice_date, subtotal, outstanding_amount, status').gte('invoice_date', sixMonthsAgo)) : Promise.resolve([]),
          showFinance ? fetchAll(() => supabase.from('expenses').select('id, expense_date, amount').gte('expense_date', sixMonthsAgo)) : Promise.resolve([]),
          showFinance ? fetchAll(() => supabase.from('staff_advances').select('id, amount').gte('advance_date', monthStart).eq('approval_status', 'approved')) : Promise.resolve([]),
        ])

        const firstError = [dispatchesRes, vehiclesRes].find(r => r.error)?.error
        if (firstError) throw firstError

        const vehicles = (vehiclesRes.data as any[]) || []
        const dispatches = (dispatchesRes.data as any[]) || []
        const attendance = [...((staffAttRes.data as any[]) || []), ...((driverAttRes.data as any[]) || [])]

        // Finance KPIs: this month only; revenue excludes GST.
        const monthInvoices = invoices.filter(i => i.invoice_date >= monthStart && i.status !== 'cancelled' && i.status !== 'credited')
        const revenueMonth = sumBy(monthInvoices, i => i.subtotal)
        const expensesMonth = sumBy(expenses.filter(e => e.expense_date >= monthStart), e => e.amount)
        const outstanding = sumBy(invoices.filter(i => i.status !== 'cancelled' && i.status !== 'credited'), i => i.outstanding_amount)

        const deliveriesToday = deliveries.filter(d => istDate(d.updated_at) === today)

        if (cancelled) return
        setMetrics({
          goodsReceivedToday,
          goodsAwaitingVerification,
          goodsAvailableDispatch,
          goodsInWarehouse,
          deliveriesScheduled: deliveriesToday.length,
          completedDeliveries: deliveriesToday.filter(d => d.status === 'delivered').length,
          pendingDeliveries: openDeliveries,
          failedDeliveries: deliveriesToday.filter(d => d.status === 'failed').length,
          trucksOnRoad: vehicles.filter(v => v.status === 'on_trip').length,
          fleetSize: vehicles.filter(v => v.status !== 'inactive').length,
          staffPresentToday: attendance.filter(a => a.status === 'present' || a.status === 'half_day').length,
          staffMarkedToday: attendance.length,
          totalRevenueMonth: revenueMonth,
          totalExpensesMonth: expensesMonth,
          estimatedProfit: roundMoney(revenueMonth - expensesMonth),
          customerOutstanding: outstanding,
          advancesThisMonth: sumBy(advances as any[], a => a.amount),
        })

        setRecentArrivals(((recentGoodsRes.data as any[]) || []).map(g => ({ ...g, consignor: g.party_name || g.companies?.name })))
        setRecentDispatches(dispatches
          .map(d => ({
            ...d,
            vehicle_reg: d.vehicles?.registration_number,
            driver_name: d.drivers?.full_name,
            stops: (d.dispatch_stops || []).length,
            planned_distance: `${Number(d.planned_distance_km) || 0} km`,
          })))
        setExpiringDocs(expiringDocuments(vehicles, (driversRes.data as any[]) || [], today).slice(0, 6))
        setPerformanceData(weeklyDeliveryPerformance(deliveries, today))
        setRevenueExpenseData(monthlyProfitability(invoices, expenses, today))
      } catch (err) {
        console.warn('Failed to load dashboard metrics:', err)
        if (!cancelled) toast({ title: 'Could not load dashboard', description: getErrorMessage(err), variant: 'error' })
      } finally {
        if (!cancelled) setLoading(false)
      }
    }

    loadDashboardData()
    return () => { cancelled = true }
  }, [profile, userLoading, showFinance])

  const weeklySuccess = successRate(performanceData)
  return (
    <div className="space-y-6">
      <PageHeader />

      <Suspense fallback={null}>
        <DeniedNotice />
      </Suspense>

      {/* Big, plain-language shortcuts to everyday tasks (shown per role) */}
      <QuickActions />

      {loading && (
        <p className="text-sm text-gray-500" role="status">Loading today&apos;s figures…</p>
      )}

      {/* Goods & trips */}
      <section aria-labelledby="today-heading" className="space-y-3">
        <h2 id="today-heading" className="text-base font-semibold text-navy-950 dark:text-white">
          Goods &amp; trucks today
        </h2>
        <div className="grid grid-cols-2 md:grid-cols-3 xl:grid-cols-6 gap-3.5">
          {canSeeGoods && (
            <>
              <KPICard
                title="Goods received today"
                value={metrics.goodsReceivedToday}
                subtitle="New entries made today"
                icon={Package}
                iconClassName="bg-blue-50 text-blue-700"
              />
              <KPICard
                title="Waiting to be checked"
                value={metrics.goodsAwaitingVerification}
                subtitle="Not yet counted in the godown"
                icon={Clock}
                iconClassName="bg-amber-50 text-amber-700"
              />
              <KPICard
                title="Ready to send"
                value={metrics.goodsAvailableDispatch}
                subtitle="Checked and waiting for a truck"
                icon={CheckCircle2}
                iconClassName="bg-emerald-50 text-emerald-700"
              />
              <KPICard
                title="In the godown"
                value={metrics.goodsInWarehouse}
                subtitle="All entries still in storage"
                icon={Warehouse}
                iconClassName="bg-purple-50 text-purple-700"
              />
            </>
          )}
          <KPICard
            title="Trucks on the road"
            value={metrics.trucksOnRoad}
            subtitle={`Out of ${metrics.fleetSize} trucks in use`}
            icon={Truck}
            iconClassName="bg-indigo-50 text-indigo-700"
          />
          <KPICard
            title="Delivered today"
            value={`${metrics.completedDeliveries} / ${metrics.deliveriesScheduled}`}
            subtitle={`${metrics.failedDeliveries} failed • ${metrics.pendingDeliveries} still open`}
            icon={MapPin}
            iconClassName="bg-teal-50 text-teal-700"
          />
        </div>
      </section>

      {/* Money & staff */}
      <section aria-labelledby="month-heading" className="space-y-3">
        <h2 id="month-heading" className="text-base font-semibold text-navy-950 dark:text-white">
          {showFinance ? 'Money & staff this month' : 'Staff today'}
        </h2>
        <div className="grid grid-cols-2 md:grid-cols-3 xl:grid-cols-6 gap-3.5">
          {showFinance && (
            <>
              <KPICard
                title="Income this month"
                value={formatCurrency(metrics.totalRevenueMonth)}
                subtitle="Billed to customers, before GST"
                icon={TrendingUp}
                iconClassName="bg-emerald-50 text-emerald-700"
              />
              <KPICard
                title="Spent this month"
                value={formatCurrency(metrics.totalExpensesMonth)}
                subtitle="Diesel, tolls, wages, repairs"
                icon={DollarSign}
                iconClassName="bg-rose-50 text-rose-700"
              />
              <KPICard
                title="Profit (estimate)"
                value={formatCurrency(metrics.estimatedProfit)}
                subtitle="Income minus money spent"
                icon={ArrowUpRight}
                iconClassName="bg-emerald-100 text-emerald-800"
              />
              <KPICard
                title="Customers still owe"
                value={formatCurrency(metrics.customerOutstanding)}
                subtitle="Unpaid bills, last 6 months"
                icon={Receipt}
                iconClassName="bg-amber-50 text-amber-700"
              />
            </>
          )}
          <KPICard
            title="Staff present today"
            value={`${metrics.staffPresentToday} / ${metrics.staffMarkedToday}`}
            subtitle={metrics.staffMarkedToday ? 'Present or half day, of those marked' : 'Attendance not marked yet'}
            icon={Users}
            iconClassName="bg-blue-50 text-blue-700"
          />
          {showFinance && (
            <KPICard
              title="Advances given"
              value={formatCurrency(metrics.advancesThisMonth)}
              subtitle="To drivers & labourers this month"
              icon={Receipt}
              iconClassName="bg-orange-50 text-orange-700"
            />
          )}
        </div>
      </section>

      {/* Charts Section */}
      <div className="grid grid-cols-1 lg:grid-cols-2 gap-6">
        {/* Daily Delivery Success Performance */}
        <Card className="border-gray-200/80 shadow-sm">
          <CardHeader className="pb-2">
            <CardTitle className="text-base font-bold text-navy-950 flex items-center justify-between">
              <span>Deliveries in the last 7 days</span>
              <span className="text-xs font-semibold text-emerald-600 bg-emerald-50 px-2 py-0.5 rounded-full">
                {weeklySuccess === null ? 'No deliveries yet' : `${weeklySuccess}% delivered`}
              </span>
            </CardTitle>
            <CardDescription className="text-xs">
              How many deliveries succeeded or failed each day
            </CardDescription>
          </CardHeader>
          <CardContent className="h-72 pt-4">
            <DeliveriesChart data={performanceData} />
          </CardContent>
        </Card>

        {/* Monthly Revenue vs Expenses & Net Margin (finance roles only) */}
        {showFinance && (
        <Card className="border-gray-200/80 shadow-sm">
          <CardHeader className="pb-2">
            <CardTitle className="text-base font-bold text-navy-950 flex items-center justify-between">
              <span>Income vs spending (₹)</span>
              <span className="text-xs font-semibold text-navy-800 bg-navy-50 px-2 py-0.5 rounded-full">
                Financial Health
              </span>
            </CardTitle>
            <CardDescription className="text-xs">
              Last 6 months — income before GST, money spent, and what was left
            </CardDescription>
          </CardHeader>
          <CardContent className="h-72 pt-4">
            <ProfitChart data={revenueExpenseData} />
          </CardContent>
        </Card>
        )}
      </div>

      {/* Operational Widgets Row */}
      <div className="grid grid-cols-1 md:grid-cols-3 gap-6">
        {/* Recent Goods Arrivals */}
        <Card className="border-gray-200/80 shadow-sm">
          <CardHeader className="pb-3 border-b border-gray-100 flex flex-row items-center justify-between space-y-0">
            <div>
              <CardTitle className="text-sm font-bold text-navy-950">Latest goods received</CardTitle>
              <CardDescription className="text-xs">The most recent goods entries</CardDescription>
            </div>
            <Button asChild variant="ghost" size="sm" className="text-xs text-orange-600 hover:text-orange-700 h-7 px-2">
              <Link href="/goods">See all</Link>
            </Button>
          </CardHeader>
          <CardContent className="p-0 divide-y divide-gray-100">
            {!loading && recentArrivals.length === 0 && (
              <p className="p-4 text-xs text-gray-500">No goods receipts recorded yet.</p>
            )}
            {recentArrivals.map((item) => (
              <div key={item.id} className="p-3.5 hover:bg-slate-50 transition-colors">
                <div className="flex items-center justify-between mb-1">
                  <span className="text-xs font-bold text-navy-900">{item.invoice_number || (item.entry_type === 'ara' ? 'ARA entry' : '-')}</span>
                  <StatusBadge
                    status={item.status}
                    colors={{
                      available: 'bg-emerald-50 text-emerald-700 border-emerald-200',
                      verification_pending: 'bg-amber-50 text-amber-700 border-amber-200',
                    }}
                  />
                </div>
                <p className="text-xs text-gray-700 font-medium line-clamp-1">{item.product_name}</p>
                <div className="flex items-center justify-between mt-1 text-xs text-gray-500">
                  <span>{item.consignor || item.delivery_city}</span>
                  <span>{formatDate(item.created_at)}</span>
                </div>
              </div>
            ))}
          </CardContent>
        </Card>

        {/* Active Dispatches */}
        <Card className="border-gray-200/80 shadow-sm">
          <CardHeader className="pb-3 border-b border-gray-100 flex flex-row items-center justify-between space-y-0">
            <div>
              <CardTitle className="text-sm font-bold text-navy-950">Trips today</CardTitle>
              <CardDescription className="text-xs">Trucks out today and on the road</CardDescription>
            </div>
            <Button asChild variant="ghost" size="sm" className="text-xs text-orange-600 hover:text-orange-700 h-7 px-2">
              <Link href="/dispatch">See all trips</Link>
            </Button>
          </CardHeader>
          <CardContent className="p-0 divide-y divide-gray-100">
            {!loading && recentDispatches.length === 0 && (
              <p className="p-4 text-xs text-gray-500">No dispatches planned for today or on the road.</p>
            )}
            {recentDispatches.map((dsp) => (
              <div key={dsp.id} className="p-3.5 hover:bg-slate-50 transition-colors">
                <div className="flex items-center justify-between mb-1">
                  <span className="text-xs font-bold text-navy-900">
                    {dsp.dispatch_number} • {dsp.vehicle_reg || '-'}
                  </span>
                  <StatusBadge
                    status={dsp.status}
                    colors={{
                      in_transit: 'bg-indigo-50 text-indigo-700 border-indigo-200',
                      planned: 'bg-blue-50 text-blue-700 border-blue-200',
                      completed: 'bg-emerald-50 text-emerald-700 border-emerald-200',
                    }}
                  />
                </div>
                <p className="text-xs text-gray-600">
                  Driver: <span className="font-semibold text-gray-800">{dsp.driver_name || '-'}</span>
                </p>
                <div className="flex items-center justify-between mt-1 text-xs text-gray-500">
                  <span>{dsp.stops} delivery stop(s)</span>
                  <span>Est: {dsp.planned_distance}</span>
                </div>
              </div>
            ))}
          </CardContent>
        </Card>

        {/* Document Expiry Warnings */}
        <Card className="border-gray-200/80 shadow-sm">
          <CardHeader className="pb-3 border-b border-gray-100 flex flex-row items-center justify-between space-y-0">
            <div>
              <CardTitle className="text-sm font-bold text-navy-950 flex items-center gap-1.5">
                <AlertTriangle className="w-4 h-4 text-amber-500" />
                <span>Documents to renew</span>
              </CardTitle>
              <CardDescription className="text-xs">Insurance, fitness, permit, PUC and licences due in 30 days</CardDescription>
            </div>
            <Button asChild variant="ghost" size="sm" className="text-xs text-orange-600 hover:text-orange-700 h-7 px-2">
              <Link href="/vehicles">Vehicles</Link>
            </Button>
          </CardHeader>
          <CardContent className="p-0 divide-y divide-gray-100">
            {!loading && expiringDocs.length === 0 && (
              <p className="p-4 text-xs text-gray-500">No documents expiring in the next 30 days.</p>
            )}
            {expiringDocs.map((doc, idx) => (
              <div key={idx} className="p-3.5 hover:bg-slate-50 transition-colors">
                <div className="flex items-center justify-between mb-0.5">
                  <span className="text-xs font-bold text-navy-900">{doc.entity}</span>
                  <span className={`text-xs font-semibold px-2 py-0.5 rounded-full ${
                    doc.severity === 'expired'
                      ? 'bg-rose-100 text-rose-800'
                      : doc.severity === 'warning'
                      ? 'bg-amber-100 text-amber-800'
                      : 'bg-blue-100 text-blue-800'
                  }`}>
                    {doc.days < 0 ? `Expired ${Math.abs(doc.days)} day(s) ago` : doc.days === 0 ? 'Expires today' : `Expires in ${doc.days} day(s)`}
                  </span>
                </div>
                <p className="text-xs text-gray-600 font-medium">{doc.type}</p>
                <p className="text-xs text-gray-400 mt-0.5">Due date: {formatDate(doc.expiry)}</p>
              </div>
            ))}
          </CardContent>
        </Card>
      </div>
    </div>
  )
}
