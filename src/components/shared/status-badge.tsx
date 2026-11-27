import { cn } from '@/lib/utils/cn'

/**
 * Everyday wording for status values stored in the database.
 * Pages can still override a label via the `labels` prop.
 */
export const STATUS_LABELS: Record<string, string> = {
  // goods
  expected: 'Expected',
  received: 'Received',
  verification_pending: 'Waiting for check',
  available: 'Ready to send',
  reserved: 'Reserved for a trip',
  partially_dispatched: 'Partly sent',
  dispatched: 'Sent',
  delivered: 'Delivered',
  damaged: 'Damaged',
  on_hold: 'On hold',
  returned: 'Returned',
  // trips / dispatches
  draft: 'Draft',
  planned: 'Planned',
  loading: 'Loading',
  in_transit: 'On the way',
  completed: 'Completed',
  cancelled: 'Cancelled',
  // deliveries
  pending: 'Pending',
  assigned: 'Truck assigned',
  loaded: 'Loaded',
  failed: 'Failed',
  rescheduled: 'Rescheduled',
  // loading / unloading
  scheduled: 'Scheduled',
  in_progress: 'In progress',
  verified: 'Checked',
  // invoices & payments
  review: 'In review',
  approved: 'Approved',
  issued: 'Sent to customer',
  partially_paid: 'Part paid',
  paid: 'Paid',
  unpaid: 'Not paid',
  overdue: 'Overdue',
  credited: 'Credited',
  bounced: 'Bounced',
  // advances & payroll
  unapplied: 'Not yet deducted',
  partially_applied: 'Partly deducted',
  fully_applied: 'Fully deducted',
  finalized: 'Finalised',
  // vehicles & people
  on_trip: 'On a trip',
  under_maintenance: 'In repair',
  inactive: 'Inactive',
  active: 'Active',
  on_leave: 'On leave',
  terminated: 'Left',
}

/** Friendly label for a raw status value. */
export function statusLabel(status: string | null | undefined): string {
  if (!status) return '-'
  return STATUS_LABELS[status] ?? status.replace(/_/g, ' ').replace(/^\w/, c => c.toUpperCase())
}

interface StatusBadgeProps {
  status: string
  labels?: Record<string, string>
  colors?: Record<string, string>
  className?: string
}

export function StatusBadge({ status, labels = {}, colors = {}, className }: StatusBadgeProps) {
  const label = labels[status] || statusLabel(status)
  const colorClass = colors[status] || 'bg-gray-100 text-gray-800 border-gray-200'

  return (
    <span
      className={cn(
        'inline-flex items-center px-2.5 py-0.5 rounded-full text-xs font-semibold border whitespace-nowrap',
        colorClass,
        className
      )}
    >
      {label}
    </span>
  )
}
