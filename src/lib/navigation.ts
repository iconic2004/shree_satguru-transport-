import {
  LayoutDashboard,
  Bell,
  Package,
  Warehouse,
  ArrowUpDown,
  MapPin,
  ClipboardCheck,
  Users,
  Truck,
  UserCheck,
  Fuel,
  UserCog,
  CalendarDays,
  Wallet,
  IndianRupee,
  CreditCard,
  Receipt,
  BarChart3,
  Settings,
  ShieldCheck,
  History,
  type LucideIcon,
} from 'lucide-react'
import type { Permission } from '@/lib/constants/roles'

/**
 * Single source of truth for the app's menu, page titles and page descriptions.
 * Labels are plain, everyday words; descriptions say in one short sentence what
 * the page is for. Sections follow the order in which the work happens.
 * Access rules themselves live in `@/lib/auth/route-access` (enforced server-side).
 */
export interface NavItem {
  label: string
  href: string
  icon: LucideIcon
  /** One short, plain sentence: what you do on this page. */
  description: string
  permission?: Permission
}

export interface NavSection {
  title: string
  items: NavItem[]
}

export const NAV_SECTIONS: NavSection[] = [
  {
    title: 'Overview',
    items: [
      { label: 'Dashboard', href: '/dashboard', icon: LayoutDashboard, description: "Today's summary and quick shortcuts to everyday work." },
      { label: 'Alerts', href: '/notifications', icon: Bell, description: 'Messages that need your attention.' },
    ],
  },
  {
    title: 'Goods & Trips',
    items: [
      { label: 'Goods Entry', href: '/goods', icon: Package, permission: 'VIEW_GOODS', description: 'Record goods that arrive — SALES orders or ARA (exchange / return).' },
      { label: 'Godown Stock', href: '/warehouse', icon: Warehouse, permission: 'VIEW_GOODS', description: 'See what is in the godown, check new arrivals and release them for sending.' },
      { label: 'Loading & Unloading', href: '/loading-unloading', icon: ArrowUpDown, permission: 'VIEW_LOADING', description: 'Record goods loaded onto a truck or unloaded from one.' },
      { label: 'Trips', href: '/dispatch', icon: MapPin, permission: 'VIEW_DISPATCH', description: 'Plan a trip: choose the truck, driver and delivery stops.' },
      { label: 'Deliveries', href: '/deliveries', icon: ClipboardCheck, permission: 'VIEW_DELIVERY', description: 'Follow each delivery and record who received the goods.' },
      { label: 'Customers', href: '/customers', icon: Users, permission: 'VIEW_CUSTOMERS', description: 'Your list of customers and receiver companies.' },
    ],
  },
  {
    title: 'Vehicles & Drivers',
    items: [
      { label: 'Vehicles', href: '/vehicles', icon: Truck, permission: 'VIEW_VEHICLES', description: 'Your trucks, their capacity and document expiry dates.' },
      { label: 'Drivers', href: '/drivers', icon: UserCheck, permission: 'VIEW_DRIVERS', description: 'Your drivers, their licences, pay and assigned truck.' },
      { label: 'Fuel & KM', href: '/fuel-tracking', icon: Fuel, permission: 'VIEW_FUEL', description: 'Daily kilometre readings and diesel filled for each truck.' },
    ],
  },
  {
    title: 'Staff',
    items: [
      { label: 'Staff List', href: '/staff', icon: UserCog, permission: 'VIEW_STAFF', description: 'Labourers and helpers, and their daily wage.' },
      { label: 'Attendance', href: '/staff/attendance', icon: CalendarDays, permission: 'VIEW_ATTENDANCE', description: 'Mark who is present, absent or on leave each day.' },
      { label: 'Advances', href: '/staff/advances', icon: Wallet, permission: 'VIEW_ADVANCES', description: 'Money given to staff in advance, to be cut from their salary.' },
      { label: 'Salary', href: '/staff/payroll', icon: IndianRupee, permission: 'VIEW_PAYROLL', description: 'Monthly salary for each person and what is still to be paid.' },
    ],
  },
  {
    title: 'Money',
    items: [
      { label: 'Payments Received', href: '/payments', icon: CreditCard, permission: 'VIEW_PAYMENTS', description: 'Money received from customers.' },
      { label: 'Expenses', href: '/expenses', icon: Receipt, permission: 'VIEW_EXPENSES', description: 'Money spent — diesel, tolls, repairs, rent and more.' },
      { label: 'Reports', href: '/reports', icon: BarChart3, permission: 'VIEW_REPORTS', description: 'Download registers and summaries as spreadsheet (CSV) files.' },
    ],
  },
  {
    title: 'Settings',
    items: [
      { label: 'Settings', href: '/settings', icon: Settings, description: 'Company details and your password.' },
      { label: 'Users & Roles', href: '/admin/users', icon: ShieldCheck, permission: 'VIEW_USERS', description: 'Who can log in, and what each person is allowed to do.' },
      { label: 'Activity Log', href: '/admin/audit-logs', icon: History, permission: 'VIEW_AUDIT_LOGS', description: 'A record of important changes made in the system.' },
    ],
  },
]

/** The menu item for a path (most specific match), plus its section title. */
export function findNavItem(pathname: string): { item: NavItem; section: string } | null {
  let best: { item: NavItem; section: string } | null = null
  for (const section of NAV_SECTIONS) {
    for (const item of section.items) {
      const matches = pathname === item.href || pathname.startsWith(item.href + '/')
      if (matches && (!best || item.href.length > best.item.href.length)) best = { item, section: section.title }
    }
  }
  return best
}
