import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type, x-kiosk-device-id, x-kiosk-secret',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Content-Type': 'application/json',
}

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: corsHeaders })

const sha256 = async (value: string) => {
  const bytes = new TextEncoder().encode(value)
  const digest = await crypto.subtle.digest('SHA-256', bytes)
  return Array.from(new Uint8Array(digest))
    .map((b) => b.toString(16).padStart(2, '0'))
    .join('')
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders })
  if (req.method !== 'POST') return json({ error: 'POST required.' }, 405)

  try {
    const body = await req.json()
    const action = String(body.action ?? 'sync_events').trim().toLowerCase()
    const deviceId = String(body.device_id ?? req.headers.get('x-kiosk-device-id') ?? '').trim()
    const deviceSecret = String(body.device_secret ?? req.headers.get('x-kiosk-secret') ?? '').trim()

    if (!deviceId || !deviceSecret) {
      return json({ error: 'Kiosk device_id and device_secret are required.', code: 'KIOSK_AUTH_REQUIRED' }, 401)
    }

    const url = Deno.env.get('SUPABASE_URL')!
    const serviceKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!
    const admin = createClient(url, serviceKey, { auth: { persistSession: false } })
    const secretHash = await sha256(deviceSecret)

    if (action === 'heartbeat' || action === 'authenticate') {
      const { data, error } = await admin.rpc('attendance_kiosk_authenticate_v840', {
        p_device_id: deviceId,
        p_secret_hash: secretHash,
      })
      if (error) return json({ error: error.message }, 403)
      if (!data?.valid) return json({ error: 'Kiosk revoked or invalid.', code: data?.reason ?? 'KIOSK_INVALID' }, 403)
      return json(data)
    }

    if (action === 'directory') {
      const { data, error } = await admin.rpc('attendance_kiosk_directory_v840', {
        p_device_id: deviceId,
        p_secret_hash: secretHash,
      })
      if (error) return json({ error: error.message }, 403)
      return json(data)
    }

    if (action === 'sync_events') {
      const syncBatchId = String(body.sync_batch_id ?? crypto.randomUUID())
      const deviceNow = body.device_now ? String(body.device_now) : new Date().toISOString()
      const events = Array.isArray(body.events) ? body.events : []

      const { data, error } = await admin.rpc('attendance_kiosk_ingest_events_v840', {
        p_device_id: deviceId,
        p_secret_hash: secretHash,
        p_sync_batch_id: syncBatchId,
        p_device_now: deviceNow,
        p_events: events,
      })
      if (error) return json({ error: error.message }, 403)
      return json(data)
    }

    return json({ error: `Unknown kiosk action: ${action}` }, 400)
  } catch (error) {
    return json({ error: String(error) }, 500)
  }
})
