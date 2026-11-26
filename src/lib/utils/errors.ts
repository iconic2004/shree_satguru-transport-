/** Columns, tables and storage added by migration 00012. */
const MIGRATION_00012_NAMES = /entry_type|party_name|model_number|customer_type|vehicle_km_logs|odometer-photos|plan_dispatch|start_dispatch|complete_dispatch|cancel_dispatch/

function isMissingMigration(code: string | undefined, message: string): boolean {
  if (/bucket not found/i.test(message)) return true
  // Old NOT NULL rules that 00012 relaxes for ARA / SALES entries
  if (code === '23502' && /"(consignor_company_id|invoice_number)"/.test(message)) return true
  const schemaError =
    code === 'PGRST202' || code === 'PGRST204' || code === 'PGRST205' || code === '42703' || code === '42P01' || code === '42883' ||
    /could not find the .* (column|table)|schema cache|does not exist/i.test(message)
  return schemaError && MIGRATION_00012_NAMES.test(message)
}

interface ErrorLike {
  message?: unknown
  code?: unknown
  details?: unknown
}

/**
 * Turn a Supabase/PostgREST/Postgres error (or anything thrown) into a message
 * that is safe and useful to show to an end user.
 */
export function getErrorMessage(err: unknown, fallback = 'Something went wrong. Please try again.'): string {
  if (!err) return fallback
  if (typeof err === 'string') return err

  const e = err as ErrorLike
  const code = typeof e.code === 'string' ? e.code : undefined
  const message = typeof e.message === 'string' ? e.message : undefined

  // The database is missing columns / tables / storage that this version of
  // the app needs: the SQL migration has not been run (or the API schema
  // cache has not reloaded yet). Say so instead of a vague error.
  if (message && isMissingMigration(code, message)) {
    return `Database update missing: run supabase/APPLY_PENDING_UPDATES.sql in the Supabase SQL Editor, then reload this page. (${message})`
  }

  switch (code) {
    case '22003':
      return 'A number is too large. Please check the values you entered.'
    case '23505':
      return 'A record with these details already exists (duplicate number or name).'
    case '23503':
      return 'This record references data that does not exist or is still in use.'
    case '23502':
      return 'A required field is missing.'
    case '23514':
      return message && !message.startsWith('new row') ? message : 'One of the values is outside the allowed range.'
    case '22P02':
      return 'One of the values has an invalid format.'
    case '42501':
    case 'PGRST301':
      return 'You do not have permission to perform this action.'
    case 'PGRST116':
      return 'The requested record was not found.'
  }

  if (message) {
    if (/row-level security/i.test(message)) return 'You do not have permission to perform this action.'
    if (/failed to fetch|fetch failed|network/i.test(message)) {
      return 'Unable to reach the server. Check your internet connection and try again.'
    }
    return message
  }
  return fallback
}
