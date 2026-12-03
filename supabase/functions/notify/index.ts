// Roadcase · envio de notificações push.
// Só admins e gestores da agência podem pedir o envio; só recebem as pessoas da formação indicada.
import { createClient } from 'npm:@supabase/supabase-js@2';
import webpush from 'npm:web-push@3.6.7';

const cors = {
  'Access-Control-Allow-Origin': 'https://roadcaseapp.github.io',
  'Vary': 'Origin',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (o: unknown, s = 200) => new Response(JSON.stringify(o), { status: s, headers: { ...cors, 'Content-Type': 'application/json' } });
const clip = (v: unknown, n: number) => String(v ?? '').slice(0, n);
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  if (req.method !== 'POST') return json({ error: 'Método não permitido' }, 405);
  try {
    const url = Deno.env.get('SUPABASE_URL')!;
    const anon = Deno.env.get('SUPABASE_ANON_KEY')!;
    const svc = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
    const pub = Deno.env.get('VAPID_PUBLIC_KEY');
    const priv = Deno.env.get('VAPID_PRIVATE_KEY');
    if (!pub || !priv) return json({ error: 'Notificações ainda não configuradas' }, 500);
    webpush.setVapidDetails(Deno.env.get('VAPID_SUBJECT') || 'mailto:geral@example.com', pub, priv);

    const auth = req.headers.get('Authorization') || '';
    const token = auth.replace(/^Bearer\s+/i, '');
    const userClient = createClient(url, anon, { global: { headers: { Authorization: auth } }, auth: { persistSession: false } });
    const { data: ud, error: ue } = await userClient.auth.getUser(token);
    if (ue || !ud?.user) return json({ error: 'Sem sessão' }, 401);
    const me = ud.user.id;

    const body = await req.json().catch(() => ({}));
    const msgs = (Array.isArray(body.messages) ? body.messages : []).slice(0, 4);
    if (!msgs.length) return json({ error: 'Sem mensagens' }, 400);

    const admin = createClient(url, svc, { auth: { persistSession: false } });
    let sent = 0, failed = 0;
    const seen = new Set<string>(); // cada dispositivo recebe no máximo 1 aviso por pedido
    for (const m of msgs) {
      if (!UUID.test(String(m.formation_id || ''))) continue;
      // o pedido só vale se quem pede for admin/gestor da agência desta formação
      const { data: f } = await userClient.from('formations').select('id,agency_id').eq('id', m.formation_id).maybeSingle();
      if (!f) continue;
      const { data: ok } = await userClient.rpc('can_edit', { a: f.agency_id });
      if (ok !== true) continue;
      const { data: targets, error: te } = await admin.rpc('push_targets', { p_formation: f.id, p_exclude: me });
      if (te) throw te;
      const hash = /^#[A-Za-z0-9_-]{0,200}$/.test(String(m.url || '')) ? String(m.url) : '';
      const payload = JSON.stringify({ title: clip(m.title, 80) || 'Roadcase', body: clip(m.body, 200), url: hash, tag: clip(m.tag, 60) || undefined });
      const list = (targets || []).filter((t: { endpoint: string }) => !seen.has(t.endpoint));
      for (const t of list) seen.add(t.endpoint);
      // envio em paralelo, no máximo 10 de cada vez
      for (let i = 0; i < list.length; i += 10) {
        const res = await Promise.allSettled(list.slice(i, i + 10).map((t: { endpoint: string; p256dh: string; auth: string }) =>
          webpush.sendNotification({ endpoint: t.endpoint, keys: { p256dh: t.p256dh, auth: t.auth } }, payload, { TTL: 86400 })));
        for (let j = 0; j < res.length; j++) {
          const r = res[j];
          if (r.status === 'fulfilled') { sent++; continue; }
          failed++;
          const code = (r.reason as { statusCode?: number })?.statusCode;
          if (code === 404 || code === 410) await admin.from('push_subscriptions').delete().eq('endpoint', list[i + j].endpoint);
        }
      }
    }
    return json({ sent, failed });
  } catch (e) {
    return json({ error: 'Erro ao enviar', detail: clip((e as Error).message, 200) }, 500);
  }
});
