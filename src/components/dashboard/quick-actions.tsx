'use client'

import Link from 'next/link'
import {
  Package,
  CheckSquare,
  MapPin,
  ClipboardCheck,
  CalendarDays,
  Fuel,
  CreditCard,
  Receipt,
  type LucideIcon,
} from 'lucide-react'
import { useUser } from '@/lib/hooks/use-user'
import type { Permission } from '@/lib/constants/roles'

interface QuickAction {
  label: string
  hint: string
  href: string
  icon: LucideIcon
  permission: Permission
  tone: string
}

/** Everyday tasks, in the order they usually happen during a working day. */
const ACTIONS: QuickAction[] = [
  { label: 'Record goods arrival', hint: 'A new SALES or ARA entry', href: '/goods', icon: Package, permission: 'MANAGE_GOODS', tone: 'bg-blue-50 text-blue-700' },
  { label: 'Check new stock', hint: 'Count goods in the godown', href: '/warehouse', icon: CheckSquare, permission: 'VERIFY_GOODS', tone: 'bg-amber-50 text-amber-700' },
  { label: 'Plan a trip', hint: 'Pick truck, driver and stops', href: '/dispatch', icon: MapPin, permission: 'MANAGE_DISPATCH', tone: 'bg-indigo-50 text-indigo-700' },
  { label: 'Confirm a delivery', hint: 'Record who received it', href: '/deliveries', icon: ClipboardCheck, permission: 'UPDATE_DELIVERY', tone: 'bg-emerald-50 text-emerald-700' },
  { label: 'Mark attendance', hint: "Today's present / absent", href: '/staff/attendance', icon: CalendarDays, permission: 'MANAGE_ATTENDANCE', tone: 'bg-purple-50 text-purple-700' },
  { label: 'Log fuel & KM', hint: 'Odometer and diesel', href: '/fuel-tracking', icon: Fuel, permission: 'MANAGE_FUEL', tone: 'bg-orange-50 text-orange-700' },
  { label: 'Record a payment', hint: 'Money from a customer', href: '/payments', icon: CreditCard, permission: 'MANAGE_PAYMENTS', tone: 'bg-teal-50 text-teal-700' },
  { label: 'Add an expense', hint: 'Diesel, toll, repair…', href: '/expenses', icon: Receipt, permission: 'MANAGE_EXPENSES', tone: 'bg-rose-50 text-rose-700' },
]

export function QuickActions() {
  const { can, loading } = useUser()
  const actions = ACTIONS.filter(a => can(a.permission))

  if (loading || actions.length === 0) return null

  return (
    <section aria-labelledby="quick-actions-heading" className="space-y-3">
      <h2 id="quick-actions-heading" className="text-base font-semibold text-navy-950 dark:text-white">
        What do you want to do?
      </h2>
      <div className="grid grid-cols-2 sm:grid-cols-3 lg:grid-cols-4 gap-3">
        {actions.map(action => {
          const Icon = action.icon
          return (
            <Link
              key={action.href + action.label}
              href={action.href}
              className="group flex items-center gap-3 rounded-xl border border-gray-200/80 bg-white p-3 sm:p-4 shadow-sm transition hover:border-orange-300 hover:shadow-md focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-orange-500 dark:border-gray-800 dark:bg-gray-950"
            >
              <span className={`flex h-10 w-10 flex-shrink-0 items-center justify-center rounded-lg ${action.tone}`}>
                <Icon className="h-5 w-5" aria-hidden="true" />
              </span>
              <span className="min-w-0">
                <span className="block text-sm font-semibold text-gray-900 group-hover:text-orange-700 dark:text-white">
                  {action.label}
                </span>
                <span className="block text-xs text-gray-500 dark:text-gray-400">{action.hint}</span>
              </span>
            </Link>
          )
        })}
      </div>
    </section>
  )
}
