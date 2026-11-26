'use client'

import { Pencil, Trash2 } from 'lucide-react'
import { Button } from '@/components/ui/button'

/** Compact Edit / Delete buttons for a table row. */
export function RowActions({
  label,
  onEdit,
  onDelete,
  deleteTitle = 'Delete',
}: {
  label: string
  onEdit?: () => void
  onDelete?: () => void
  deleteTitle?: string
}) {
  return (
    <div className="flex items-center gap-1 justify-end">
      {onEdit && (
        <Button variant="ghost" size="sm" className="h-7 px-2" onClick={onEdit} aria-label={`Edit ${label}`} title="Edit">
          <Pencil className="w-3.5 h-3.5" />
        </Button>
      )}
      {onDelete && (
        <Button variant="ghost" size="sm" className="h-7 px-2 text-red-600" onClick={onDelete} aria-label={`${deleteTitle} ${label}`} title={deleteTitle}>
          <Trash2 className="w-3.5 h-3.5" />
        </Button>
      )}
    </div>
  )
}

/** True for a Postgres foreign-key violation (record still referenced elsewhere). */
export function isInUseError(err: unknown): boolean {
  return (err as { code?: string } | null)?.code === '23503'
}
