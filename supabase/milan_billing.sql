-- =====================================================================
--  MILAN · Play Billing + app config (milan_setup.sql ke baad chalana)
-- =====================================================================

-- App settings jo bina naya APK banaye Supabase se badal sakte ho
create table if not exists public.app_config (
  key    text primary key,
  value  text not null default ''
);
alter table public.app_config enable row level security;
drop policy if exists "public read config" on public.app_config;
create policy "public read config" on public.app_config for select to anon, authenticated using (true);
grant select on public.app_config to anon, authenticated;
insert into public.app_config (key, value) values
  ('google_web_client_id', ''),
  ('plus_product_id', 'milan_plus_monthly'),
  ('plus_price_label', '₹39 / month')
on conflict (key) do nothing;

-- Google Play ki har subscription purchase (sirf server/edge function likhta hai)
create table if not exists public.purchases (
  purchase_token  text primary key,
  user_id         uuid not null references auth.users(id) on delete cascade,
  product_id      text not null,
  state           text,
  expires_at      timestamptz,
  raw             jsonb,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);
create index if not exists purchases_user_idx on public.purchases (user_id);
alter table public.purchases enable row level security;
revoke all on public.purchases from anon, authenticated;

-- Edge function (service role) ko likhne ki permission
grant select, insert, update on public.purchases, public.entitlements to service_role;

notify pgrst, 'reload schema';
