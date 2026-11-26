/** Loose input check for a mobile number as typed (digits, spaces, dashes, optional +). */
export const MOBILE_INPUT_PATTERN = /^\+?[0-9][0-9\s-]{7,15}$/

/**
 * Canonical form used for storing and matching mobile numbers, so
 * "98765 43210", "9876543210", "+91 98765-43210" and "098765 43210" are the
 * same person. Indian numbers become their 10 digits; anything else keeps
 * its digits.
 */
export function normalizeMobile(value: string | null | undefined): string {
  const digits = String(value ?? '').replace(/\D/g, '')
  if (digits.length === 12 && digits.startsWith('91')) return digits.slice(2)
  if (digits.length === 11 && digits.startsWith('0')) return digits.slice(1)
  return digits
}

/** True when the normalised number has a plausible length (8–15 digits). */
export function isValidMobile(value: string | null | undefined): boolean {
  const raw = String(value ?? '').trim()
  if (!MOBILE_INPUT_PATTERN.test(raw)) return false
  const n = normalizeMobile(raw)
  return n.length >= 8 && n.length <= 15
}
