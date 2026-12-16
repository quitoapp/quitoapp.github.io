// Quitô: envia os avisos de despesa para o celular (Web Push).
// GET  ?key   -> devolve a chave pública para o app ativar os avisos
// POST {id}   -> manda o aviso de número id para os aparelhos da pessoa (uma vez só)
// As chaves VAPID são criadas aqui na primeira vez e ficam guardadas só no banco.
import * as webpush from "jsr:@negrel/webpush@0.5.0";

const URL_ = Deno.env.get("SUPABASE_URL")!;
// chave de serviço: a nova (sb_secret_...) ou a antiga (service_role)
const KEY = (() => {
  try { const k = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") || "{}"); const v = k.default || Object.values(k)[0]; if (v) return String(v); } catch { /* */ }
  return Deno.env.get("SUPABASE_SECRET_KEY") || Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
})();
const AUTH: Record<string, string> = KEY.startsWith("sb_") ? { apikey: KEY } : { apikey: KEY, Authorization: `Bearer ${KEY}` };
const SITE = "https://quitoapp.github.io/";
const CORS = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "content-type, apikey, authorization" };

async function rpc(fn: string, args: unknown = {}) {
  const r = await fetch(`${URL_}/rest/v1/rpc/${fn}`, {
    method: "POST",
    headers: { ...AUTH, "Content-Type": "application/json" },
    body: JSON.stringify(args),
  });
  if (!r.ok) throw new Error(`${fn}: ${r.status} ${await r.text()}`);
  const t = await r.text();
  return t ? JSON.parse(t) : null;
}

let vapid: CryptoKeyPair | null = null;
async function keys(): Promise<CryptoKeyPair> {
  if (vapid) return vapid;
  let k = await rpc("push_get_keys");
  if (!k) {
    const fresh = await webpush.generateVapidKeys({ extractable: true });
    k = await rpc("push_set_keys", { p_keys: await webpush.exportVapidKeys(fresh) });
  }
  vapid = await webpush.importVapidKeys(k, { extractable: false });
  return vapid;
}

const money = (c: number, cur: string) => {
  try { return new Intl.NumberFormat("pt-BR", { style: "currency", currency: cur || "BRL" }).format((c || 0) / 100); }
  catch { return ((c || 0) / 100).toFixed(2); }
};

function text(n: Record<string, any>) {
  const m = (v: number) => money(v, n.cur);
  const who = n.actor || "Alguém";
  if (n.kind === "pay") {
    return n.you_paid ? `${who} registrou que você pagou ${m(n.amt)} para ${n.to || "alguém"}.`
                      : `${who} registrou que ${n.payer || "alguém"} te pagou ${m(n.amt)}.`;
  }
  const verb = n.kind === "edit" ? "alterou a despesa" : "lançou";
  const tail = n.share > 0 ? ` Sua parte: ${m(n.share)}.` : n.you_paid ? " Quem pagou foi você." : "";
  return `${who} ${verb} "${n.desc || ""}" de ${m(n.amt)}.${tail}`;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: CORS });
  try {
    if (req.method === "GET") {
      const pub = await webpush.exportApplicationServerKey(await keys());
      return new Response(JSON.stringify({ key: pub }), { headers: { ...CORS, "Content-Type": "application/json" } });
    }
    const { id } = await req.json().catch(() => ({}));
    if (!Number.isInteger(id)) return new Response("bad request", { status: 400, headers: CORS });
    const job = await rpc("push_claim", { p_id: id });
    if (!job || !job.subs?.length) return new Response("ok", { headers: CORS });
    const app = await webpush.ApplicationServer.new({ contactInformation: SITE, vapidKeys: await keys() });
    const payload = JSON.stringify({
      title: job.data.trip_name ? `Quitô · ${job.data.trip_name}` : "Quitô",
      body: text(job.data),
      url: SITE + "#" + job.trip,
      tag: "quito-" + id,
    });
    let sent = 0;
    for (const s of job.subs) {
      try {
        await app.subscribe(s).pushTextMessage(payload, { ttl: 86400 });
        sent++;
      } catch (e) {
        const st = e instanceof webpush.PushMessageError ? e.response.status : 0;
        if (st === 404 || st === 410) await rpc("push_drop", { p_endpoint: s.endpoint });
        else console.error("push falhou", st, String(e));
      }
    }
    return new Response(JSON.stringify({ sent }), { headers: { ...CORS, "Content-Type": "application/json" } });
  } catch (e) {
    console.error(e);
    return new Response("erro", { status: 500, headers: CORS });
  }
});
