// Milan · Google Play subscription verify
// App se {productId, purchaseToken} aata hai. Ye function Google se purchase check karta hai,
// aur sahi ho to user ko Milan Plus (entitlements.plus_until) deta hai.
// Secret chahiye: GOOGLE_SERVICE_ACCOUNT_JSON (Play Console se linked service account ki JSON key)
// Login check function ke andar hota hai (auth.getUser), isliye verify_jwt off hai.
import { createClient } from "jsr:@supabase/supabase-js@2";

const PKG = Deno.env.get("PLAY_PACKAGE_NAME") ?? "com.namanchouhan.milan";
const PLUS_PRODUCTS = (Deno.env.get("PLUS_PRODUCT_IDS") ?? "milan_plus_monthly").split(",").map((s) => s.trim());
const VALID_STATES = new Set([
  "SUBSCRIPTION_STATE_ACTIVE",
  "SUBSCRIPTION_STATE_IN_GRACE_PERIOD",
  "SUBSCRIPTION_STATE_CANCELED", // cancel kiya par paid period abhi baaki hai
]);
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

function b64url(input: string | Uint8Array): string {
  const bytes = typeof input === "string" ? new TextEncoder().encode(input) : input;
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

async function googleAccessToken(): Promise<string> {
  const sa = JSON.parse(Deno.env.get("GOOGLE_SERVICE_ACCOUNT_JSON")!);
  const now = Math.floor(Date.now() / 1000);
  const head = b64url(JSON.stringify({ alg: "RS256", typ: "JWT" }));
  const claim = b64url(JSON.stringify({
    iss: sa.client_email,
    scope: "https://www.googleapis.com/auth/androidpublisher",
    aud: "https://oauth2.googleapis.com/token",
    iat: now,
    exp: now + 3600,
  }));
  const pem = String(sa.private_key).replace(/-----[^-]+-----/g, "").replace(/\s+/g, "");
  const der = Uint8Array.from(atob(pem), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey("pkcs8", der, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
  const sig = new Uint8Array(await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(`${head}.${claim}`)));
  const res = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion: `${head}.${claim}.${b64url(sig)}`,
    }),
  });
  const data = await res.json();
  if (!res.ok) throw new Error("google_auth_failed: " + (data.error_description ?? data.error ?? res.status));
  return data.access_token;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);
  try {
    const url = Deno.env.get("SUPABASE_URL")!;
    const anon = Deno.env.get("SUPABASE_ANON_KEY")!;
    const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;

    // 1) Kaun user hai?
    const userClient = createClient(url, anon, { global: { headers: { Authorization: req.headers.get("Authorization") ?? "" } } });
    const { data: { user }, error: userErr } = await userClient.auth.getUser();
    if (userErr || !user) return json({ error: "not_authenticated" }, 401);

    // 2) Input check
    const body = await req.json().catch(() => ({}));
    const productId = body?.productId, token = body?.purchaseToken;
    if (typeof productId !== "string" || typeof token !== "string" || token.length < 10 || token.length > 4096) {
      return json({ error: "bad_request" }, 400);
    }
    if (!PLUS_PRODUCTS.includes(productId)) return json({ error: "unknown_product" }, 400);
    if (!Deno.env.get("GOOGLE_SERVICE_ACCOUNT_JSON")) return json({ error: "billing_not_configured" }, 503);

    // 3) Google se purchase verify
    const at = await googleAccessToken();
    const base = `https://androidpublisher.googleapis.com/androidpublisher/v3/applications/${PKG}`;
    const gr = await fetch(`${base}/purchases/subscriptionsv2/tokens/${encodeURIComponent(token)}`, {
      headers: { Authorization: `Bearer ${at}` },
    });
    const sub = await gr.json();
    if (!gr.ok) return json({ error: "google_rejected", detail: sub?.error?.message ?? gr.status }, 400);

    const item = (sub.lineItems ?? []).find((li: { productId: string }) => li.productId === productId);
    if (!item) return json({ error: "product_mismatch" }, 400);
    const owner = sub.externalAccountIdentifiers?.obfuscatedExternalAccountId;
    if (owner && owner !== user.id) return json({ error: "account_mismatch" }, 403);

    // 4) Ek purchase sirf ek account ke liye
    const admin = createClient(url, service, { auth: { persistSession: false } });
    const { data: existing } = await admin.from("purchases").select("user_id").eq("purchase_token", token).maybeSingle();
    if (existing && existing.user_id !== user.id) return json({ error: "token_used" }, 403);

    const expiry = item.expiryTime ? new Date(item.expiryTime) : null;
    const { error: pErr } = await admin.from("purchases").upsert({
      purchase_token: token,
      user_id: user.id,
      product_id: productId,
      state: sub.subscriptionState,
      expires_at: expiry?.toISOString() ?? null,
      raw: sub,
      updated_at: new Date().toISOString(),
    });
    if (pErr) throw new Error("db_purchases: " + pErr.message);

    // 5) Plus chalu karo
    let plusUntil: string | null = null;
    if (VALID_STATES.has(sub.subscriptionState) && expiry && expiry > new Date()) {
      const { data: ent } = await admin.from("entitlements").select("plus_until").eq("user_id", user.id).maybeSingle();
      const current = ent?.plus_until ? new Date(ent.plus_until) : null;
      const next = current && current > expiry ? current : expiry;
      const { error: eErr } = await admin.from("entitlements")
        .upsert({ user_id: user.id, plus_until: next.toISOString() }, { onConflict: "user_id" });
      if (eErr) throw new Error("db_entitlements: " + eErr.message);
      plusUntil = next.toISOString();

      // 6) Google ko batao ki purchase mil gayi (3 din mein na bataya to Google paisa wapas kar deta hai)
      if (sub.acknowledgementState === "ACKNOWLEDGEMENT_STATE_PENDING") {
        await fetch(`${base}/purchases/subscriptions/${encodeURIComponent(productId)}/tokens/${encodeURIComponent(token)}:acknowledge`, {
          method: "POST",
          headers: { Authorization: `Bearer ${at}`, "Content-Type": "application/json" },
          body: "{}",
        });
      }
    }
    return json({ ok: true, state: sub.subscriptionState, plus_until: plusUntil });
  } catch (e) {
    return json({ error: "server_error", detail: String((e as Error)?.message ?? e) }, 500);
  }
});
