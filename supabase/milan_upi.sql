-- =====================================================================
--  CRUSHY · UPI se Plus ka payment (haath se check karke approve)
--  milan_v4.sql ke baad chalao. Dobara chalana safe hai.
--  Flow: user UPI se pay karta hai -> app me UTR daalta hai -> admin apni UPI app me
--  UTR dekh ke Approve karta hai -> user ko 30 din ka Plus mil jaata hai.
-- =====================================================================

-- App me UPI button on/off aur kis UPI ID pe paisa aayega (baad me yahin se badal sakte ho)
insert into public.app_config (key, value) values
  ('upi_enabled', '1'),
  ('upi_id', 'YOUR_UPI_ID@bank'),
  ('upi_name', 'Your Name')
on conflict (key) do nothing;

-- Kaun payments approve kar sakta hai
create table if not exists public.app_admins (
  user_id uuid primary key references auth.users(id) on delete cascade
);
alter table public.app_admins enable row level security;
revoke all on public.app_admins from anon, authenticated;

create table if not exists public.upi_payments (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references auth.users(id) on delete cascade,
  utr         text not null unique check (utr ~ '^[0-9A-Z]{10,22}$'),
  amount      int  not null default 39,
  status      text not null default 'pending' check (status in ('pending','approved','rejected')),
  created_at  timestamptz not null default now(),
  decided_at  timestamptz,
  decided_by  uuid
);
create index if not exists upi_payments_user_idx on public.upi_payments (user_id, created_at desc);
create index if not exists upi_payments_pending_idx on public.upi_payments (created_at) where status = 'pending';
alter table public.upi_payments enable row level security;      -- seedha access band; sirf functions se
revoke all on public.upi_payments from anon, authenticated;

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.app_admins a where a.user_id = auth.uid());
$$;

-- User: "maine pay kar diya, ye raha UTR". Ek UTR sirf ek baar chalega.
create or replace function public.upi_submit(p_utr text) returns text
language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid(); u text := upper(regexp_replace(coalesce(p_utr, ''), '[^0-9A-Za-z]', '', 'g'));
begin
  if me is null then raise exception 'NOT_AUTHENTICATED'; end if;
  if coalesce((select value from public.app_config where key = 'upi_enabled'), '0') <> '1' then raise exception 'UPI_OFF'; end if;
  if u !~ '^[0-9A-Z]{10,22}$' then raise exception 'BAD_UTR'; end if;
  if (select count(*) from public.upi_payments p where p.user_id = me and p.status = 'pending') >= 2
     or (select count(*) from public.upi_payments p where p.user_id = me and p.created_at > now() - interval '1 day') >= 5 then
    raise exception 'TOO_MANY';
  end if;
  begin
    insert into public.upi_payments (user_id, utr) values (me, u);
  exception when unique_violation then
    raise exception 'UTR_USED';
  end;
  return 'pending';
end $$;

-- User: mera aakhri payment kis haal me hai
create or replace function public.upi_status() returns table (status text, utr text, created_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select p.status, p.utr, p.created_at from public.upi_payments p
   where p.user_id = auth.uid() order by p.created_at desc limit 1;
$$;

-- Admin: kitne payment check hone baaki hain
create or replace function public.upi_admin_count() returns int
language sql stable security definer set search_path = '' as $$
  select case when public.is_admin()
              then (select count(*) from public.upi_payments where status = 'pending')::int else 0 end;
$$;

-- Admin: payments ki list (baaki wale pehle)
create or replace function public.upi_admin_list()
returns table (id uuid, user_id uuid, name text, email text, utr text, amount int, status text,
               created_at timestamptz, decided_at timestamptz)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'NOT_ADMIN'; end if;
  return query
  select p.id, p.user_id, pr.name, u.email::text, p.utr, p.amount, p.status, p.created_at, p.decided_at
    from public.upi_payments p
    left join public.profiles pr on pr.id = p.user_id
    left join auth.users u on u.id = p.user_id
   order by (p.status = 'pending') desc, p.created_at desc
   limit 60;
end $$;

-- Admin: Approve (30 din ka Plus) ya Reject. Plus pehle se chalu ho to 30 din aage jud jaate hain.
create or replace function public.upi_admin_decide(p_id uuid, p_ok boolean) returns text
language plpgsql security definer set search_path = '' as $$
declare r public.upi_payments%rowtype;
begin
  if not public.is_admin() then raise exception 'NOT_ADMIN'; end if;
  select * into r from public.upi_payments where id = p_id for update;
  if not found then raise exception 'NO_PAYMENT'; end if;
  if r.status <> 'pending' then raise exception 'ALREADY_DECIDED'; end if;
  update public.upi_payments set status = case when p_ok then 'approved' else 'rejected' end,
         decided_at = now(), decided_by = auth.uid() where id = p_id;
  if p_ok then
    insert into public.entitlements (user_id, plus_until) values (r.user_id, now() + interval '30 days')
    on conflict (user_id) do update
      set plus_until = greatest(coalesce(public.entitlements.plus_until, now()), now()) + interval '30 days';
  end if;
  return case when p_ok then 'approved' else 'rejected' end;
end $$;

revoke execute on function public.is_admin(), public.upi_submit(text), public.upi_status(), public.upi_admin_count(),
  public.upi_admin_list(), public.upi_admin_decide(uuid, boolean) from public, anon;
grant execute on function public.is_admin(), public.upi_submit(text), public.upi_status(), public.upi_admin_count(),
  public.upi_admin_list(), public.upi_admin_decide(uuid, boolean) to authenticated;

-- ---------- ADMIN BANAO ----------
-- Neeche apni Crushy login wali email likho (jis se aap app me login karte ho), phir ye line chalao.
-- insert into public.app_admins (user_id) select id from auth.users where lower(email) = lower('your-login-email@gmail.com') on conflict do nothing;

notify pgrst, 'reload schema';
