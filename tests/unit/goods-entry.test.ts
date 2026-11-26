import { describe, it, expect, vi, beforeEach } from 'vitest'

// SALES / ARA goods entry: validation and what gets written.

interface Call { table: string; op: string; args: unknown[] }
const calls: Call[] = []
let existingCustomers: Array<{ id: string }> = []
let goodsInsertError: { code: string; message: string } | null = null
/** Rows the next goods update/delete "matches" (0 = status filter excluded it). */
let goodsRowsMatched = 1
/** Count returned for reference checks (dispatch_items / loading items / deliveries). */
let referenceCount = 0

/** Minimal chainable, awaitable Supabase query builder that records calls. */
function builder(table: string) {
  let op = 'select'
  const self: any = new Proxy({}, {
    get(_t, prop: string) {
      if (prop === 'then') {
        const result = resolve(table, op)
        return (ok: any, fail: any) => Promise.resolve(result).then(ok, fail)
      }
      if (prop === 'maybeSingle') {
        return async () => resolve(table, 'maybeSingle')
      }
      return (...args: unknown[]) => {
        if (prop === 'insert' || prop === 'update' || prop === 'delete') op = prop
        calls.push({ table, op: prop, args })
        return self
      }
    },
  })
  return self
}

function resolve(table: string, op: string) {
  if (table === 'profiles') return { data: { id: 'u1', role: 'warehouse_staff', is_active: true, full_name: 'WH' }, error: null }
  if (table === 'warehouses') return { data: [{ id: 'wh-1' }], error: null }
  if (table === 'customers') {
    if (op === 'insert') return { data: [{ id: 'cust-new' }], error: null }
    return { data: existingCustomers, error: null }
  }
  if (table === 'goods_receipts' && op === 'insert') {
    if (goodsInsertError) return { data: null, error: goodsInsertError }
    const row = (calls.filter(c => c.table === 'goods_receipts' && c.op === 'insert').pop()!.args[0] as any[])[0]
    return { data: [{ id: 'g1', ...row, customers: { name: row.party_name }, companies: null }], error: null }
  }
  if (table === 'goods_receipts' && op === 'update') {
    const row = calls.filter(c => c.table === 'goods_receipts' && c.op === 'update').pop()!.args[0] as any
    return { data: goodsRowsMatched ? [{ id: 'g1', ...row, customers: { name: row.party_name }, companies: null }] : [], error: null }
  }
  if (table === 'goods_receipts' && op === 'delete') {
    return { data: goodsRowsMatched ? [{ id: 'g1' }] : [], error: null }
  }
  if (['dispatch_items', 'loading_unloading_items', 'deliveries'].includes(table)) {
    return { data: null, count: referenceCount, error: null }
  }
  return { data: [], error: null }
}

const client = {
  auth: { getUser: async () => ({ data: { user: { id: 'u1' } }, error: null }) },
  from: (table: string) => builder(table),
}

vi.mock("@/lib/supabase/server", () => ({ createClient: async () => client }))
vi.mock('@/lib/supabase/admin', () => ({
  createAdminClient: () => client,
  hasServiceRoleKey: () => true,
}))

import { POST, PATCH, DELETE } from '@/app/api/goods/route'

const post = (body: unknown) =>
  POST(new Request('https://tms.example.com/api/goods', { method: 'POST', body: JSON.stringify(body) }))

const insertedGoods = () =>
  (calls.find(c => c.table === 'goods_receipts' && c.op === 'insert')?.args[0] as any[] | undefined)?.[0]
const insertedCustomer = () =>
  (calls.find(c => c.table === 'customers' && c.op === 'insert')?.args[0] as any[] | undefined)?.[0]

const sales = { entry_type: 'sales', party_name: 'Reliance Retail', location: 'Bhiwandi', model_number: 'WM-7KG', quantity: 40, invoice_number: 'INV-77' }
const ara = { entry_type: 'ara', party_name: 'Ramesh Patil', mobile_number: '98201 12345', model_number: 'WM-7KG', location: 'Thane' }

beforeEach(() => {
  process.env.NEXT_PUBLIC_SUPABASE_URL = 'https://unit-test.supabase.co'
  process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY = 'test-anon-key'
  calls.length = 0
  existingCustomers = []
  goodsInsertError = null
  goodsRowsMatched = 1
  referenceCount = 0
})

describe('PATCH /api/goods — edit an entry', () => {
  const GID = '11111111-2222-3333-4444-555555555555'
  const patch = (body: unknown) =>
    PATCH(new Request('https://tms.example.com/api/goods', { method: 'PATCH', body: JSON.stringify(body) }))

  it('updates only entries still in the godown and re-resolves the party', async () => {
    const res = await patch({ ...ara, id: GID, location: 'Kalyan' })
    expect(res.status).toBe(200)
    const update = calls.find(c => c.table === 'goods_receipts' && c.op === 'update')!.args[0] as any
    expect(update).toMatchObject({ entry_type: 'ara', delivery_city: 'Kalyan', contact_number: '9820112345', invoice_number: null, consignee_customer_id: 'cust-new' })
    // Status guard is part of the query, so a dispatched entry is never changed
    const statusFilter = calls.find(c => c.table === 'goods_receipts' && c.op === 'in')!.args
    expect(statusFilter[0]).toBe('status')
    expect(statusFilter[1]).not.toContain('dispatched')
    expect(statusFilter[1]).not.toContain('reserved')
  })

  it('reports 409 when the entry has already left the godown', async () => {
    goodsRowsMatched = 0
    const res = await patch({ ...sales, id: GID })
    expect(res.status).toBe(409)
    expect((await res.json()).error).toMatch(/already on a trip|permission/)
  })

  it('rejects a missing / invalid id and invalid data with 400', async () => {
    expect((await patch({ ...sales })).status).toBe(400)
    expect((await patch({ ...sales, id: 'not-a-uuid' })).status).toBe(400)
    expect((await patch({ ...sales, id: GID, quantity: -1 })).status).toBe(400)
    expect(calls.some(c => c.op === 'update')).toBe(false)
  })
})

describe('DELETE /api/goods', () => {
  const GID = '11111111-2222-3333-4444-555555555555'
  const del = (id: string) => DELETE(new Request(`https://tms.example.com/api/goods?id=${id}`, { method: 'DELETE' }))

  it('deletes an entry with no trip or loading history', async () => {
    const res = await del(GID)
    expect(res.status).toBe(200)
    expect(calls.some(c => c.table === 'goods_receipts' && c.op === 'delete')).toBe(true)
  })

  it('refuses entries that are on a trip or loading operation', async () => {
    referenceCount = 1
    const res = await del(GID)
    expect(res.status).toBe(409)
    expect(calls.some(c => c.table === 'goods_receipts' && c.op === 'delete')).toBe(false)
  })

  it('reports 409 when the status guard excluded the row', async () => {
    goodsRowsMatched = 0
    expect((await del(GID)).status).toBe(409)
  })

  it('rejects an invalid id', async () => {
    expect((await del('x')).status).toBe(400)
  })
})

describe('POST /api/goods — validation', () => {
  it.each([
    ['missing entry type', { ...sales, entry_type: undefined }],
    ['unknown entry type', { ...sales, entry_type: 'bulk' }],
    ['SALES without invoice number', { ...sales, invoice_number: '' }],
    ['SALES without quantity', { ...sales, quantity: undefined }],
    ['SALES with zero quantity', { ...sales, quantity: 0 }],
    ['SALES without location', { ...sales, location: ' ' }],
    ['ARA without mobile number', { ...ara, mobile_number: '' }],
    ['ARA with invalid mobile number', { ...ara, mobile_number: 'call me' }],
    ['ARA without model number', { ...ara, model_number: '' }],
    ['ARA without party name', { ...ara, party_name: '' }],
  ])('rejects %s with 400 before writing anything', async (_label, body) => {
    const res = await post(body)
    expect(res.status).toBe(400)
    expect(calls.some(c => c.op === 'insert')).toBe(false)
  })
})

describe('POST /api/goods — SALES entry', () => {
  it('saves party, location, model, quantity and invoice; creates a SALES customer', async () => {
    const res = await post(sales)
    expect(res.status).toBe(201)
    const g = insertedGoods()
    expect(g).toMatchObject({
      entry_type: 'sales',
      party_name: 'Reliance Retail',
      delivery_city: 'Bhiwandi',
      model_number: 'WM-7KG',
      product_name: 'WM-7KG',
      quantity: 40,
      invoice_number: 'INV-77',
      contact_number: null,
      consignee_customer_id: 'cust-new',
      warehouse_id: 'wh-1',
      status: 'verification_pending',
      created_by: 'u1',
    })
    expect(g).not.toHaveProperty('consignor_company_id')
    expect(insertedCustomer()).toMatchObject({ name: 'Reliance Retail', customer_type: 'sales', city: 'Bhiwandi' })
    // Companies module is gone: the goods form no longer creates companies.
    expect(calls.some(c => c.table === 'companies')).toBe(false)
    const json = await res.json()
    expect(json.data.party_name).toBe('Reliance Retail')
  })

  it('reuses an existing SALES customer with the same name', async () => {
    existingCustomers = [{ id: 'cust-old' }]
    await post(sales)
    expect(insertedCustomer()).toBeUndefined()
    expect(insertedGoods().consignee_customer_id).toBe('cust-old')
    const lookup = calls.filter(c => c.table === 'customers' && c.op === 'eq').map(c => c.args)
    expect(lookup).toContainEqual(['customer_type', 'sales'])
  })

  it('maps a duplicate invoice to 409 with a clear message', async () => {
    goodsInsertError = { code: '23505', message: 'duplicate key' }
    const res = await post(sales)
    expect(res.status).toBe(409)
    expect((await res.json()).error).toContain('INV-77')
  })
})

describe('POST /api/goods — ARA entry', () => {
  it('saves party, mobile, model and location without invoice; creates an ARA customer', async () => {
    const res = await post(ara)
    expect(res.status).toBe(201)
    expect(insertedGoods()).toMatchObject({
      entry_type: 'ara',
      party_name: 'Ramesh Patil',
      contact_number: '9820112345', // normalised
      model_number: 'WM-7KG',
      delivery_city: 'Thane',
      invoice_number: null,
      quantity: 1,
      consignee_customer_id: 'cust-new',
    })
    expect(insertedCustomer()).toMatchObject({
      name: 'Ramesh Patil',
      customer_type: 'ara',
      phone: '9820112345',
      model_number: 'WM-7KG',
      city: 'Thane',
    })
  })

  it('matches existing ARA customers on name AND mobile number', async () => {
    existingCustomers = [{ id: 'cust-ara' }]
    await post(ara)
    const eqs = calls.filter(c => c.table === 'customers' && c.op === 'eq').map(c => c.args)
    expect(eqs).toContainEqual(['customer_type', 'ara'])
    expect(eqs).toContainEqual(['phone', '9820112345'])
    expect(insertedGoods().consignee_customer_id).toBe('cust-ara')
  })

  it('treats different spellings of the same mobile number as one person', async () => {
    for (const mobile of ['+91 98201-12345', '098201 12345', '9820112345']) {
      calls.length = 0
      await post({ ...ara, mobile_number: mobile })
      const eqs = calls.filter(c => c.table === 'customers' && c.op === 'eq').map(c => c.args)
      expect(eqs).toContainEqual(['phone', '9820112345'])
    }
  })

  it('matches party names containing % or _ literally', async () => {
    await post({ ...sales, party_name: '100% Pure_Foods' })
    const ilike = calls.find(c => c.table === 'customers' && c.op === 'ilike')
    // LIKE wildcards are escaped with a backslash so they match literally
    expect(ilike?.args).toEqual(['name', '100\\% Pure\\_Foods'])
  })

  it('ignores an invoice number sent with an ARA entry', async () => {
    await post({ ...ara, invoice_number: 'SHOULD-NOT-SAVE', quantity: 99 })
    expect(insertedGoods()).toMatchObject({ invoice_number: null, quantity: 1 })
  })
})
