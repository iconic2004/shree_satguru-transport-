'use client'

import React from 'react'
import { usePathname } from 'next/navigation'
import { ChevronRight } from 'lucide-react'
import { findNavItem } from '@/lib/navigation'

interface PageHeaderProps {
  /** Defaults to the page's menu label, so the title always matches the menu. */
  title?: string
  /** Defaults to the page's plain-language menu description. */
  description?: string
  actions?: React.ReactNode
}

export function PageHeader({ title, description, actions }: PageHeaderProps) {
  const pathname = usePathname()
  const nav = findNavItem(pathname)
  const heading = title ?? nav?.item.label ?? ''
  const subheading = description ?? nav?.item.description

  return (
    <div className="flex flex-col sm:flex-row sm:items-end sm:justify-between gap-4 mb-6 pb-4 border-b border-gray-200/70 dark:border-gray-800">
      <div className="min-w-0">
        {nav && nav.section !== 'Overview' && (
          <p className="flex items-center gap-1 text-xs font-medium text-gray-500 dark:text-gray-400 mb-1">
            <span>{nav.section}</span>
            <ChevronRight className="w-3 h-3" aria-hidden="true" />
            <span className="text-gray-700 dark:text-gray-300">{nav.item.label}</span>
          </p>
        )}
        <h1 className="text-2xl font-bold tracking-tight text-navy-950 dark:text-white">{heading}</h1>
        {subheading && (
          <p className="text-sm text-gray-600 dark:text-gray-400 mt-1 max-w-2xl">{subheading}</p>
        )}
      </div>
      {actions && <div className="flex items-center gap-2.5 flex-wrap">{actions}</div>}
    </div>
  )
}
