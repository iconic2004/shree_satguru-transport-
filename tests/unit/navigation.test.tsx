import { describe, it, expect, vi, beforeEach } from 'vitest'
import { renderToStaticMarkup } from 'react-dom/server'
import { NAV_SECTIONS, findNavItem } from '@/lib/navigation'
import { getRequiredPermission } from '@/lib/auth/route-access'
import { statusLabel } from '@/components/shared/status-badge'
import type { UserRole } from '@/lib/constants/roles'
import { hasPermission } from '@/lib/constants/roles'

// ---- mocks for rendering the sidebar outside Next.js --------------------------
let currentPath = '/dashboard'
let currentRole: UserRole | null = 'super_admin'
vi.mock('next/navigation', () => ({ usePathname: () => currentPath }))
vi.mock('next/link', () => ({
  default: ({ href, children, ...rest }: { href: string; children: React.ReactNode }) => (
    <a href={href} {...rest}>{children}</a>
  ),
}))
vi.mock('@/lib/hooks/use-user', () => ({
  useUser: () => ({
    profile: currentRole ? { role: currentRole, is_active: true } : null,
    loading: false,
    can: (p: Parameters<typeof hasPermission>[1]) => Boolean(currentRole && hasPermission(currentRole, p)),
  }),
}))

import { Sidebar } from '@/components/layout/sidebar'

const allItems = NAV_SECTIONS.flatMap(s => s.items)

beforeEach(() => {
  currentPath = '/dashboard'
  currentRole = 'super_admin'
})

describe('navigation definition', () => {
  it('every menu item uses the same permission the server enforces for its route', () => {
    for (const item of allItems) {
      expect(item.permission ?? null, item.href).toBe(getRequiredPermission(item.href))
    }
  })

  it('has unique links and a plain description for every page', () => {
    const hrefs = allItems.map(i => i.href)
    expect(new Set(hrefs).size).toBe(hrefs.length)
    for (const item of allItems) {
      expect(item.description.length, item.href).toBeGreaterThan(10)
      expect(item.description.length, item.href).toBeLessThan(110)
    }
  })

  it('finds the most specific page for nested routes', () => {
    expect(findNavItem('/staff/payroll')?.item.label).toBe('Salary')
    expect(findNavItem('/staff')?.item.label).toBe('Staff List')
    expect(findNavItem('/admin/audit-logs')?.section).toBe('Settings')
    expect(findNavItem('/nope')).toBeNull()
  })
})

describe('sidebar per role', () => {
  const labelsFor = (role: UserRole | null) => {
    currentRole = role
    return renderToStaticMarkup(<Sidebar />)
  }

  it('shows section headings and plain labels', () => {
    const html = labelsFor('super_admin')
    for (const text of ['Goods &amp; Trips', 'Vehicles &amp; Drivers', 'Money', 'Goods Entry', 'Godown Stock', 'Trips', 'Salary']) {
      expect(html).toContain(text)
    }
  })

  it('warehouse staff see only their work and no money pages', () => {
    const html = labelsFor('warehouse_staff')
    expect(html).toContain('Goods Entry')
    expect(html).toContain('Godown Stock')
    expect(html).not.toContain('Payments Received')
    expect(html).not.toContain('Salary')
    expect(html).not.toContain('Users &amp; Roles')
    expect(html).not.toContain('>Money<') // empty sections are hidden
  })

  it('accountants see money pages but not trip planning', () => {
    const html = labelsFor('accountant')
    expect(html).toContain('Payments Received')
    expect(html).toContain('Salary')
    expect(html).not.toContain('href="/dispatch"')
  })

  it('shows only unrestricted items before the profile loads (deny by default)', () => {
    const html = labelsFor(null)
    expect(html).toContain('href="/dashboard"')
    expect(html).not.toContain('href="/goods"')
  })

  it('marks the current page', () => {
    currentPath = '/staff/payroll'
    const html = labelsFor('super_admin')
    expect(html).toMatch(/href="\/staff\/payroll"[^>]*aria-current="page"|aria-current="page"[^>]*href="\/staff\/payroll"/)
  })
})

describe('status wording', () => {
  it('uses everyday words for database statuses', () => {
    expect(statusLabel('verification_pending')).toBe('Waiting for check')
    expect(statusLabel('in_transit')).toBe('On the way')
    expect(statusLabel('unapplied')).toBe('Not yet deducted')
    expect(statusLabel('some_new_status')).toBe('Some new status')
    expect(statusLabel(null)).toBe('-')
  })
})
