'use client'

/*
 * Dashboard charts. Loaded lazily (next/dynamic) so the charting library
 * (~100 KB) does not delay the rest of the dashboard.
 */
import {
  BarChart,
  Bar,
  XAxis,
  YAxis,
  CartesianGrid,
  Tooltip,
  ResponsiveContainer,
  LineChart,
  Line,
  Legend,
} from 'recharts'
import { formatCurrency } from '@/lib/utils/formatting'

const tooltipStyle = { backgroundColor: '#0F294A', color: '#fff', borderRadius: '8px', fontSize: '12px' }

export function DeliveriesChart({ data }: { data: Array<{ day: string; scheduled: number; delivered: number; failed: number }> }) {
  return (
    <ResponsiveContainer width="100%" height="100%">
      <BarChart data={data}>
        <CartesianGrid strokeDasharray="3 3" vertical={false} stroke="#E2E8F0" />
        <XAxis dataKey="day" stroke="#64748B" fontSize={12} />
        <YAxis stroke="#64748B" fontSize={12} allowDecimals={false} />
        <Tooltip contentStyle={tooltipStyle} />
        <Legend wrapperStyle={{ fontSize: '12px', paddingTop: '10px' }} />
        <Bar dataKey="scheduled" name="Attempted" fill="#94A3B8" radius={[4, 4, 0, 0]} />
        <Bar dataKey="delivered" name="Delivered" fill="#0F294A" radius={[4, 4, 0, 0]} />
        <Bar dataKey="failed" name="Failed or moved" fill="#F43F5E" radius={[4, 4, 0, 0]} />
      </BarChart>
    </ResponsiveContainer>
  )
}

export function ProfitChart({ data }: { data: Array<{ month: string; income: number; expenses: number; profit: number }> }) {
  return (
    <ResponsiveContainer width="100%" height="100%">
      <LineChart data={data}>
        <CartesianGrid strokeDasharray="3 3" vertical={false} stroke="#E2E8F0" />
        <XAxis dataKey="month" stroke="#64748B" fontSize={12} />
        <YAxis stroke="#64748B" fontSize={12} tickFormatter={(val) => `₹${val / 1000}k`} />
        <Tooltip formatter={(val: unknown) => formatCurrency(Number(val))} contentStyle={tooltipStyle} />
        <Legend wrapperStyle={{ fontSize: '12px', paddingTop: '10px' }} />
        <Line type="monotone" dataKey="income" name="Income" stroke="#10B981" strokeWidth={2.5} dot={{ r: 4 }} />
        <Line type="monotone" dataKey="expenses" name="Spent" stroke="#F43F5E" strokeWidth={2.5} dot={{ r: 4 }} />
        <Line type="monotone" dataKey="profit" name="Profit" stroke="#F97316" strokeWidth={3} dot={{ r: 5 }} />
      </LineChart>
    </ResponsiveContainer>
  )
}
