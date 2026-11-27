/**
 * Shown instantly while the next page loads, so a click in the menu always gets
 * immediate visual feedback instead of the old page appearing to freeze.
 */
export default function DashboardLoading() {
  return (
    <div className="space-y-6 animate-pulse" role="status" aria-live="polite">
      <span className="sr-only">Loading page…</span>
      <div className="space-y-2 pb-4 border-b border-gray-200/70">
        <div className="h-3 w-32 rounded bg-slate-200" />
        <div className="h-7 w-56 rounded bg-slate-200" />
        <div className="h-4 w-80 max-w-full rounded bg-slate-100" />
      </div>
      <div className="grid grid-cols-2 md:grid-cols-4 gap-3.5">
        {Array.from({ length: 4 }).map((_, i) => (
          <div key={i} className="h-24 rounded-xl border border-gray-200/80 bg-white" />
        ))}
      </div>
      <div className="rounded-xl border border-gray-200/80 bg-white p-4 space-y-3">
        <div className="h-9 w-64 max-w-full rounded bg-slate-100" />
        {Array.from({ length: 6 }).map((_, i) => (
          <div key={i} className="h-10 rounded bg-slate-50" />
        ))}
      </div>
    </div>
  )
}
