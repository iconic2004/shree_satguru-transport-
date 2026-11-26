/**
 * Escape LIKE / ILIKE wildcards (%, _) and the escape character itself so a
 * user-entered name is matched literally.
 */
export function escapeLike(value: string): string {
  return value.replace(/[\\%_]/g, ch => '\\' + ch)
}

/**
 * Text that is safe inside a PostgREST or()/ilike filter: removes the
 * characters that have meaning in the filter syntax or as LIKE wildcards.
 */
export function sanitizeSearch(raw: string): string {
  return raw.replace(/[,()*%_\\:"'.]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, 60)
}
