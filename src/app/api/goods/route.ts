import { NextResponse } from 'next/server'
import { z } from 'zod'
import { requireAuth } from '@/lib/auth/server'
import { createAdminClient, hasServiceRoleKey } from '@/lib/supabase/admin'
import { getErrorMessage } from '@/lib/utils/errors'
import { isValidMobile, normalizeMobile } from '@/lib/utils/phone'
import { escapeLike } from '@/lib/utils/search'
import { fetchAll } from '@/lib/supabase/fetch-all'

export const dynamic = 'force-dynamic'

const text = (max: number, msg: string) => z.string().trim().min(1, msg).max(max)

/** SALES: bulk order for a receiver company. */
const salesSchema = z.object({
  entry_type: z.literal('sales'),
  party_name: text(200, 'Party name is required'),
  location: text(100, 'Location is required'),
  model_number: text(200, 'Model number is required'),
  // goods_receipts.quantity is NUMERIC(10,3)
  quantity: z.coerce.number().positive('Quantity must be greater than 0').max(9_999_999, 'Quantity is too large'),
  invoice_number: text(100, 'Invoice number is required'),
  warehouse_id: z.guid().nullish(),
})

/** ARA: exchange / return from an individual person. */
const araSchema = z.object({
  entry_type: z.literal('ara'),
  party_name: text(200, 'Party name is required'),
  mobile_number: z.string().trim()
    .refine(isValidMobile, 'Enter a valid mobile number')
    .transform(normalizeMobile),
  model_number: text(200, 'Model number is required'),
  location: text(100, 'Location is required'),
  warehouse_id: z.guid().nullish(),
})

const goodsSchema = z.discriminatedUnion('entry_type', [salesSchema, araSchema])
type GoodsInput = z.infer<typeof goodsSchema>

/** Entries that have not left the godown yet can still be edited or deleted. */
const EDITABLE_STATUSES = ['expected', 'received', 'verification_pending', 'available']

const SELECT = '*, companies(name), customers(name)'

function withNames(row: any) {
  const party = row.party_name || row.customers?.name || row.companies?.name || '-'
  return {
    ...row,
    entry_type: row.entry_type || 'sales',
    party_name: party,
    model_number: row.model_number || row.product_name || null,
    // Legacy fields kept for existing consumers (CSV, dashboard).
    consignor_name: row.companies?.name || '-',
    consignee_name: row.customers?.name || '-',
  }
}

function badRequest(error: z.ZodError) {
  const first = error.issues[0]
  return NextResponse.json(
    { success: false, error: first ? `${first.path.join('.') || 'entry_type'}: ${first.message}` : 'Invalid input' },
    { status: 400 }
  )
}

function failure(err: unknown, where: string, input?: GoodsInput) {
  const e = err as { code?: string; message?: string }
  console.error(`${where} failed:`, e?.code, e?.message)
  const status = e?.code === '23505' ? 409 : e?.code === '42501' ? 403 : e?.code === '23503' ? 409 : 500
  const message = e?.code === '23505' && input && input.entry_type === 'sales'
    ? `Invoice ${input.invoice_number} is already registered for ${input.party_name}.`
    : getErrorMessage(err)
  return NextResponse.json({ success: false, error: message }, { status })
}

/**
 * Find or create the party as a customer labelled SALES or ARA.
 * SALES matches on name (receiver company); ARA on name + mobile (two people
 * can share a name). Customers may only be created by admins under RLS, so
 * once the caller is authorized for MANAGE_GOODS the service role is used
 * when configured (00013 also lets goods roles insert customers).
 */
async function resolveParty(userClient: any, input: GoodsInput): Promise<string | null> {
  const directory = hasServiceRoleKey() ? createAdminClient() : userClient
  const isAra = input.entry_type === 'ara'
  let q = (directory.from('customers') as any)
    .select('id')
    .ilike('name', escapeLike(input.party_name))
    .eq('customer_type', input.entry_type)
  if (isAra) q = q.eq('phone', input.mobile_number)
  const { data: existing, error } = await q.limit(1)
  if (error) throw error
  if (existing?.length) return existing[0].id

  const { data: created, error: createErr } = await (directory.from('customers') as any)
    .insert([{
      name: input.party_name,
      customer_type: input.entry_type,
      phone: isAra ? input.mobile_number : null,
      model_number: isAra ? input.model_number : null,
      city: input.location,
      is_active: true,
    }])
    .select('id')
  if (createErr) throw createErr
  return created?.[0]?.id ?? null
}

/** Column values for an entry. product_name mirrors the model so dispatch / warehouse / delivery keep showing a product; an ARA entry is one unit. */
function entryFields(input: GoodsInput, customerId: string | null) {
  const isAra = input.entry_type === 'ara'
  return {
    entry_type: input.entry_type,
    party_name: input.party_name,
    model_number: input.model_number,
    product_name: input.model_number,
    product_category: isAra ? 'ARA (Exchange / Return)' : 'Sales',
    invoice_number: isAra ? null : input.invoice_number,
    quantity: isAra ? 1 : input.quantity,
    contact_number: isAra ? input.mobile_number : null,
    consignee_customer_id: customerId,
    delivery_city: input.location,
  }
}

async function readJson(req: Request): Promise<unknown | Response> {
  try {
    return await req.json()
  } catch {
    return NextResponse.json({ success: false, error: 'Invalid JSON body' }, { status: 400 })
  }
}

export async function GET() {
  const auth = await requireAuth('VIEW_GOODS')
  if (!auth.ok) return auth.response

  try {
    // User-scoped client: RLS applies. Paged past the API's 1000-row limit.
    const data = await fetchAll(() => (auth.ctx.supabase.from('goods_receipts') as any)
      .select(SELECT)
      .order('created_at', { ascending: false }))
    return NextResponse.json({ success: true, data: data.map(withNames) })
  } catch (err) {
    console.error('GET /api/goods failed:', (err as any)?.code, (err as any)?.message)
    return NextResponse.json({ success: false, error: getErrorMessage(err) }, { status: 500 })
  }
}

export async function POST(req: Request) {
  const auth = await requireAuth('MANAGE_GOODS')
  if (!auth.ok) return auth.response
  const { supabase, user } = auth.ctx

  const body = await readJson(req)
  if (body instanceof Response) return body
  const parsed = goodsSchema.safeParse(body)
  if (!parsed.success) return badRequest(parsed.error)
  const input = parsed.data

  try {
    const customerId = await resolveParty(supabase, input)

    // Default warehouse: first active one
    let warehouseId = input.warehouse_id ?? null
    if (!warehouseId) {
      const { data: wh, error } = await (supabase.from('warehouses') as any)
        .select('id')
        .eq('is_active', true)
        .order('created_at', { ascending: true })
        .limit(1)
      if (error) throw error
      warehouseId = wh?.[0]?.id ?? null
    }

    // Insert AS THE USER (RLS enforced)
    const { data, error } = await (supabase.from('goods_receipts') as any)
      .insert([{
        ...entryFields(input, customerId),
        unit: 'pcs',
        weight_kg: 0,
        priority: 'normal',
        status: 'verification_pending',
        warehouse_id: warehouseId,
        created_by: user.id,
      }])
      .select(SELECT)
    if (error) throw error
    if (!data?.[0]) {
      return NextResponse.json({ success: false, error: 'Goods entry was not saved' }, { status: 500 })
    }
    return NextResponse.json({ success: true, data: withNames(data[0]) }, { status: 201 })
  } catch (err) {
    return failure(err, 'POST /api/goods', input)
  }
}

const idSchema = z.guid('Invalid goods entry id')

/** Edit an entry that has not left the godown yet. Body: { id, ...entry }. */
export async function PATCH(req: Request) {
  const auth = await requireAuth('MANAGE_GOODS')
  if (!auth.ok) return auth.response
  const { supabase } = auth.ctx

  const body = await readJson(req)
  if (body instanceof Response) return body
  const id = idSchema.safeParse((body as any)?.id)
  if (!id.success) return badRequest(id.error)
  const parsed = goodsSchema.safeParse(body)
  if (!parsed.success) return badRequest(parsed.error)
  const input = parsed.data

  try {
    const customerId = await resolveParty(supabase, input)
    const { data, error } = await (supabase.from('goods_receipts') as any)
      .update(entryFields(input, customerId))
      .eq('id', id.data)
      .in('status', EDITABLE_STATUSES)
      .select(SELECT)
    if (error) throw error
    if (!data?.[0]) {
      return NextResponse.json(
        { success: false, error: 'This entry is already on a trip or delivered, or you do not have permission to change it.' },
        { status: 409 }
      )
    }
    return NextResponse.json({ success: true, data: withNames(data[0]) })
  } catch (err) {
    return failure(err, 'PATCH /api/goods', input)
  }
}

/** Delete an entry that has not been planned, loaded or dispatched. ?id=<uuid> */
export async function DELETE(req: Request) {
  const auth = await requireAuth('MANAGE_GOODS')
  if (!auth.ok) return auth.response
  const { supabase } = auth.ctx

  const id = idSchema.safeParse(new URL(req.url).searchParams.get('id'))
  if (!id.success) return badRequest(id.error)

  try {
    // Never delete goods that are part of a trip or a loading operation
    const [items, loads, deliveries] = await Promise.all([
      (supabase.from('dispatch_items') as any).select('id', { count: 'exact', head: true }).eq('goods_receipt_id', id.data),
      (supabase.from('loading_unloading_items') as any).select('id', { count: 'exact', head: true }).eq('goods_receipt_id', id.data),
      (supabase.from('deliveries') as any).select('id', { count: 'exact', head: true }).eq('goods_receipt_id', id.data),
    ])
    for (const r of [items, loads, deliveries]) if (r.error) throw r.error
    if ((items.count ?? 0) + (loads.count ?? 0) + (deliveries.count ?? 0) > 0) {
      return NextResponse.json(
        { success: false, error: 'This entry is already on a trip or a loading operation and cannot be deleted.' },
        { status: 409 }
      )
    }

    const { data, error } = await (supabase.from('goods_receipts') as any)
      .delete()
      .eq('id', id.data)
      .in('status', EDITABLE_STATUSES)
      .select('id')
    if (error) throw error
    if (!data?.length) {
      return NextResponse.json(
        { success: false, error: 'This entry has already left the godown, or you do not have permission to delete it.' },
        { status: 409 }
      )
    }
    return NextResponse.json({ success: true })
  } catch (err) {
    return failure(err, 'DELETE /api/goods')
  }
}
