'use client'

import { useState } from 'react'
import Link from 'next/link'
import { usePathname } from 'next/navigation'
import { cn } from '@/lib/utils/cn'
import { useUser } from '@/lib/hooks/use-user'
import { hasPermission, type Permission } from '@/lib/constants/roles'
import { NAV_SECTIONS, findNavItem } from '@/lib/navigation'
import { ChevronLeft, ChevronRight, X, Truck } from 'lucide-react'
import { Button } from '@/components/ui/button'
import {
  Tooltip,
  TooltipContent,
  TooltipProvider,
  TooltipTrigger,
} from '@/components/ui/tooltip'

interface SidebarProps {
  mobileOpen?: boolean
  onMobileClose?: () => void
}

export function Sidebar({ mobileOpen = false, onMobileClose }: SidebarProps) {
  const [collapsedPref, setCollapsed] = useState(false)
  // The icon-only mode is a desktop preference; the mobile drawer always
  // shows full labels (its collapse toggle is hidden on small screens).
  const collapsed = collapsedPref && !mobileOpen
  const pathname = usePathname()
  const { profile } = useUser()
  const activeHref = findNavItem(pathname)?.item.href

  // Deny by default: until the profile has loaded only unrestricted items are shown.
  const allowed = (permission?: Permission) =>
    !permission || Boolean(profile?.role && profile.is_active && hasPermission(profile.role, permission))

  const sections = NAV_SECTIONS
    .map(section => ({ ...section, items: section.items.filter(item => allowed(item.permission)) }))
    .filter(section => section.items.length > 0)

  return (
    <TooltipProvider delayDuration={200}>
      {mobileOpen && (
        <div
          className="fixed inset-0 z-30 bg-black/50 lg:hidden"
          aria-hidden="true"
          onClick={onMobileClose}
        />
      )}
      <aside
        aria-label="Main navigation"
        className={cn(
          'flex flex-col border-r bg-navy-950 text-white transition-all duration-300 z-40 select-none',
          // Mobile: off-canvas drawer. Desktop (lg+): static column.
          'fixed inset-y-0 left-0 w-64 lg:static lg:translate-x-0',
          mobileOpen ? 'translate-x-0' : '-translate-x-full',
          collapsed ? 'lg:w-16' : 'lg:w-64'
        )}
      >
        {/* Brand Header */}
        <div className="flex items-center justify-between h-16 px-4 border-b border-navy-800">
          <Link href="/dashboard" onClick={onMobileClose} className={cn('flex items-center gap-3', collapsed && 'mx-auto')}>
            <div className="w-9 h-9 rounded-lg bg-orange-500 flex items-center justify-center font-bold text-white shadow-md">
              <Truck className="w-5 h-5 text-white" />
            </div>
            {!collapsed && (
              <div className="flex flex-col">
                <span className="text-sm font-bold text-white tracking-wide">Shree Satguru</span>
                <span className="text-xs text-orange-400 font-semibold">Transport</span>
              </div>
            )}
          </Link>
          <button
            type="button"
            className="lg:hidden p-1.5 rounded-md text-gray-300 hover:bg-navy-800 hover:text-white"
            onClick={onMobileClose}
            aria-label="Close navigation"
          >
            <X className="w-5 h-5" />
          </button>
        </div>

        {/* Navigation, grouped into plain-language sections */}
        <nav className="flex-1 overflow-y-auto py-3 px-2 scrollbar-thin">
          {sections.map((section, sectionIndex) => (
            <div key={section.title} className={cn(sectionIndex > 0 && 'mt-4')}>
              {collapsed ? (
                sectionIndex > 0 && <div className="mx-3 mb-2 border-t border-navy-800" aria-hidden="true" />
              ) : (
                <p className="px-3 pb-1.5 text-xs font-semibold text-gray-400">{section.title}</p>
              )}
              <ul className="space-y-0.5">
                {section.items.map(item => {
                  const isActive = item.href === activeHref
                  const Icon = item.icon
                  const link = (
                    <Link
                      href={item.href}
                      onClick={onMobileClose}
                      aria-current={isActive ? 'page' : undefined}
                      className={cn(
                        'flex items-center gap-3 rounded-md text-sm transition-colors',
                        collapsed ? 'justify-center h-10' : 'px-3 py-2',
                        isActive
                          ? 'bg-orange-500 text-white font-semibold shadow-sm'
                          : 'text-gray-200 hover:bg-navy-800 hover:text-white'
                      )}
                    >
                      <Icon className="w-5 h-5 flex-shrink-0" aria-hidden="true" />
                      {collapsed ? <span className="sr-only">{item.label}</span> : <span>{item.label}</span>}
                    </Link>
                  )

                  return (
                    <li key={item.href}>
                      <Tooltip>
                        <TooltipTrigger asChild>{link}</TooltipTrigger>
                        <TooltipContent side="right" className="max-w-xs">
                          <p className="font-semibold">{item.label}</p>
                          <p className="text-xs opacity-80">{item.description}</p>
                        </TooltipContent>
                      </Tooltip>
                    </li>
                  )
                })}
              </ul>
            </div>
          ))}
        </nav>

        {/* Collapse Toggle Footer (desktop only) */}
        <div className="hidden lg:block border-t border-navy-800 p-2">
          <Button
            variant="ghost"
            size="sm"
            className="w-full text-gray-300 hover:bg-navy-800 hover:text-white justify-center"
            onClick={() => setCollapsed(!collapsedPref)}
            aria-label={collapsed ? 'Show menu labels' : 'Shrink menu to icons'}
          >
            {collapsed ? (
              <ChevronRight className="w-4 h-4" />
            ) : (
              <>
                <ChevronLeft className="w-4 h-4 mr-2" />
                <span>Shrink menu</span>
              </>
            )}
          </Button>
        </div>
      </aside>
    </TooltipProvider>
  )
}
