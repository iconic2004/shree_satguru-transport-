'use client'

import { useEffect, useRef, useState } from 'react'
import { useRouter } from 'next/navigation'
import { Search, Loader2, Package, Users, UserCheck, Truck, MapPin } from 'lucide-react'
import { createClient } from '@/lib/supabase/client'
import { Input } from '@/components/ui/input'
import { useUser } from '@/lib/hooks/use-user'
import type { Permission } from '@/lib/constants/roles'
import { sanitizeSearch } from '@/lib/utils/search'

interface Result {
  key: string
  group: string
  title: string
  sub: string
  href: string
  icon: React.ElementType
}

const withQ = (path: string, q: string) => `${path}?q=${encodeURIComponent(q)}`

interface Source {
  group: string
  permission: Permission
  icon: React.ElementType
  run: (supabase: any, term: string) => Promise<Result[]>
}

const SOURCES: Source[] = [
  {
    group: 'Goods',
    permission: 'VIEW_GOODS',
    icon: Package,
    run: async (supabase, t) => {
      const { data } = await supabase.from('goods_receipts')
        .select('id, entry_type, party_name, invoice_number, model_number, delivery_city')
        .or(`party_name.ilike.*${t}*,invoice_number.ilike.*${t}*,model_number.ilike.*${t}*,contact_number.ilike.*${t}*`)
        .order('created_at', { ascending: false }).limit(5)
      return (data || []).map((g: any) => ({
        key: `g-${g.id}`, group: 'Goods', icon: Package,
        title: `${g.party_name || g.invoice_number || 'Goods'} ${g.entry_type === 'ara' ? '(ARA)' : '(SALES)'}`,
        sub: [g.invoice_number, g.model_number, g.delivery_city].filter(Boolean).join(' • '),
        href: withQ('/goods', g.invoice_number || g.party_name || t),
      }))
    },
  },
  {
    group: 'Customers',
    permission: 'VIEW_CUSTOMERS',
    icon: Users,
    run: async (supabase, t) => {
      const { data } = await supabase.from('customers')
        .select('id, name, phone, city, customer_type')
        .or(`name.ilike.*${t}*,phone.ilike.*${t}*`)
        .order('name').limit(5)
      return (data || []).map((c: any) => ({
        key: `c-${c.id}`, group: 'Customers', icon: Users,
        title: c.name, sub: [c.customer_type === 'ara' ? 'ARA' : 'SALES', c.phone, c.city].filter(Boolean).join(' • '),
        href: withQ('/customers', c.name),
      }))
    },
  },
  {
    group: 'Drivers',
    permission: 'VIEW_DRIVERS',
    icon: UserCheck,
    run: async (supabase, t) => {
      const { data } = await supabase.from('drivers')
        .select('id, full_name, phone, licence_number')
        .or(`full_name.ilike.*${t}*,phone.ilike.*${t}*,licence_number.ilike.*${t}*`)
        .order('full_name').limit(5)
      return (data || []).map((d: any) => ({
        key: `d-${d.id}`, group: 'Drivers', icon: UserCheck,
        title: d.full_name, sub: [d.phone, d.licence_number].filter(Boolean).join(' • '),
        href: withQ('/drivers', d.full_name),
      }))
    },
  },
  {
    group: 'Vehicles',
    permission: 'VIEW_VEHICLES',
    icon: Truck,
    run: async (supabase, t) => {
      const { data } = await supabase.from('vehicles')
        .select('id, registration_number, make, model, status')
        .ilike('registration_number', `%${t}%`)
        .order('registration_number').limit(5)
      return (data || []).map((v: any) => ({
        key: `v-${v.id}`, group: 'Vehicles', icon: Truck,
        title: v.registration_number, sub: [`${v.make || ''} ${v.model || ''}`.trim(), String(v.status || '').replace(/_/g, ' ')].filter(Boolean).join(' • '),
        href: withQ('/vehicles', v.registration_number),
      }))
    },
  },
  {
    group: 'Dispatches',
    permission: 'VIEW_DISPATCH',
    icon: MapPin,
    run: async (supabase, t) => {
      const { data } = await supabase.from('dispatches')
        .select('id, dispatch_number, dispatch_date, status')
        .ilike('dispatch_number', `%${t}%`)
        .order('created_at', { ascending: false }).limit(5)
      return (data || []).map((d: any) => ({
        key: `p-${d.id}`, group: 'Dispatches', icon: MapPin,
        title: d.dispatch_number, sub: [d.dispatch_date, String(d.status || '').replace(/_/g, ' ')].filter(Boolean).join(' • '),
        href: withQ('/dispatch', d.dispatch_number),
      }))
    },
  },
]

export function GlobalSearch() {
  const router = useRouter()
  const { can } = useUser()
  const [query, setQuery] = useState('')
  const [results, setResults] = useState<Result[]>([])
  const [searching, setSearching] = useState(false)
  const [open, setOpen] = useState(false)
  const [active, setActive] = useState(0)
  const boxRef = useRef<HTMLDivElement>(null)
  const requestId = useRef(0)

  // Debounced search across the modules this role may open
  useEffect(() => {
    const term = sanitizeSearch(query)
    if (term.length < 2) {
      setResults([])
      setSearching(false)
      return
    }
    const id = ++requestId.current
    setSearching(true)
    const timer = setTimeout(async () => {
      const supabase = createClient()
      const sources = SOURCES.filter(s => can(s.permission))
      const settled = await Promise.allSettled(sources.map(s => s.run(supabase, term)))
      if (id !== requestId.current) return // a newer search superseded this one
      setResults(settled.flatMap(r => (r.status === 'fulfilled' ? r.value : [])))
      setActive(0)
      setSearching(false)
    }, 300)
    return () => clearTimeout(timer)
  }, [query, can])

  // Close when clicking outside
  useEffect(() => {
    const onDown = (e: MouseEvent) => {
      if (boxRef.current && !boxRef.current.contains(e.target as Node)) setOpen(false)
    }
    document.addEventListener('mousedown', onDown)
    return () => document.removeEventListener('mousedown', onDown)
  }, [])

  const go = (r: Result | undefined) => {
    if (!r) return
    setOpen(false)
    setQuery('')
    router.push(r.href)
    // If that page is already open its table won't remount — tell it directly.
    const target = new URL(r.href, window.location.origin)
    if (target.pathname === window.location.pathname) {
      window.dispatchEvent(new CustomEvent('app:table-search', { detail: target.searchParams.get('q') ?? '' }))
    }
  }

  const onKeyDown = (e: React.KeyboardEvent<HTMLInputElement>) => {
    if (e.key === 'Escape') return setOpen(false)
    if (e.key === 'ArrowDown') { e.preventDefault(); setActive(a => Math.min(a + 1, results.length - 1)) }
    if (e.key === 'ArrowUp') { e.preventDefault(); setActive(a => Math.max(a - 1, 0)) }
    if (e.key === 'Enter') { e.preventDefault(); go(results[active]) }
  }

  const showPanel = open && sanitizeSearch(query).length >= 2

  return (
    <div ref={boxRef} className="relative w-full">
      <Search className="absolute left-3 top-1/2 -translate-y-1/2 w-4 h-4 text-gray-400" />
      <Input
        role="combobox"
        aria-expanded={showPanel}
        aria-controls="global-search-results"
        aria-label="Search goods, customers, drivers, vehicles and dispatches"
        placeholder="Search goods, invoice no, vehicle, driver..."
        className="pl-9 h-9 bg-gray-50 border-gray-200 text-xs dark:bg-gray-900 dark:border-gray-800 focus:bg-white"
        value={query}
        onChange={(e) => { setQuery(e.target.value); setOpen(true) }}
        onFocus={() => setOpen(true)}
        onKeyDown={onKeyDown}
      />
      {showPanel && (
        <div
          id="global-search-results"
          role="listbox"
          className="absolute left-0 right-0 top-11 z-50 max-h-96 overflow-y-auto rounded-lg border border-gray-200 bg-white shadow-xl dark:bg-gray-950 dark:border-gray-800"
        >
          {searching && results.length === 0 ? (
            <p className="p-3 text-xs text-gray-500 flex items-center gap-2"><Loader2 className="w-3.5 h-3.5 animate-spin" /> Searching…</p>
          ) : results.length === 0 ? (
            <p className="p-3 text-xs text-gray-500">No matches.</p>
          ) : (
            results.map((r, i) => {
              const Icon = r.icon
              const firstOfGroup = i === 0 || results[i - 1].group !== r.group
              return (
                <div key={r.key}>
                  {firstOfGroup && (
                    <p className="px-3 pt-2 pb-1 text-[10px] font-bold uppercase tracking-wider text-gray-400">{r.group}</p>
                  )}
                  <button
                    type="button"
                    role="option"
                    aria-selected={i === active}
                    onMouseEnter={() => setActive(i)}
                    onClick={() => go(r)}
                    className={`w-full flex items-start gap-2 px-3 py-2 text-left ${i === active ? 'bg-navy-50 dark:bg-gray-900' : ''}`}
                  >
                    <Icon className="w-4 h-4 mt-0.5 text-gray-400 flex-shrink-0" />
                    <span className="min-w-0">
                      <span className="block text-xs font-semibold text-navy-950 dark:text-gray-100 truncate">{r.title}</span>
                      {r.sub && <span className="block text-[11px] text-gray-500 truncate">{r.sub}</span>}
                    </span>
                  </button>
                </div>
              )
            })
          )}
        </div>
      )}
    </div>
  )
}
