/**
 * Supabase's API returns at most 1000 rows per request (the project's
 * "max rows" setting), silently truncating larger results. fetchAll pages
 * through a query with .range() until every row has been read.
 *
 * `build` must return a fresh query each call (filters + optional ordering);
 * `id` is appended as a tie-breaker so pages are stable.
 */
export async function fetchAll<T = any>(
  build: () => any,
  { pageSize = 1000, maxRows = 200_000 }: { pageSize?: number; maxRows?: number } = {}
): Promise<T[]> {
  const rows: T[] = []
  for (let from = 0; from < maxRows; from += pageSize) {
    const { data, error } = await build().order('id', { ascending: true }).range(from, from + pageSize - 1)
    if (error) throw error
    const page = (data as T[] | null) || []
    rows.push(...page)
    if (page.length < pageSize) break
  }
  return rows
}

/** Exact row count for a filtered query without downloading the rows. */
export async function countRows(build: () => any): Promise<number> {
  const { count, error } = await build()
  if (error) throw error
  return count ?? 0
}

/** Start of an IST calendar day as an ISO timestamp, for timestamptz filters. */
export function istDayStart(isoDate: string): string {
  return `${isoDate}T00:00:00+05:30`
}
