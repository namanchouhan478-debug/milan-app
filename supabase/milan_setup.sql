-- =====================================================================
--  MILAN DATING APP · Supabase setup
--  Supabase dashboard > SQL Editor > New query > ye poori file paste karo > Run
--  Dobara chalana safe hai (purana data nahi hatega).
-- =====================================================================

-- ---------- PROFILES ----------
create table if not exists public.profiles (
  id          uuid primary key references auth.users(id) on delete cascade,
  name        text not null check (char_length(btrim(name)) between 1 and 20),
  dob         date not null,
  gender      text not null check (gender in ('man','woman','other')),
  interested  text not null check (interested in ('women','men','everyone')),
  job         text not null default '' check (char_length(job) <= 30),
  bio         text not null default '' check (char_length(bio) <= 150),
  tags        text[] not null default '{}' check (cardinality(tags) <= 5),
  photos      text[] not null default '{}' check (cardinality(photos) <= 3),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create or replace function public.check_profile() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.dob > (current_date - interval '18 years')::date then
    raise exception 'UNDERAGE' using errcode = 'check_violation';
  end if;
  if new.dob < (current_date - interval '100 years')::date then
    raise exception 'BAD_DOB' using errcode = 'check_violation';
  end if;
  new.updated_at := now();
  return new;
end $$;

drop trigger if exists profiles_check on public.profiles;
create trigger profiles_check before insert or update on public.profiles
  for each row execute function public.check_profile();

alter table public.profiles enable row level security;
drop policy if exists "own profile read"   on public.profiles;
drop policy if exists "own profile insert" on public.profiles;
drop policy if exists "own profile update" on public.profiles;
create policy "own profile read"   on public.profiles for select to authenticated using (id = (select auth.uid()));
create policy "own profile insert" on public.profiles for insert to authenticated with check (id = (select auth.uid()));
create policy "own profile update" on public.profiles for update to authenticated using (id = (select auth.uid())) with check (id = (select auth.uid()));

-- ---------- PLUS / COINS (sirf server se badlega, app se nahi) ----------
create table if not exists public.entitlements (
  user_id     uuid primary key references auth.users(id) on delete cascade,
  plus_until  timestamptz,
  coins       integer not null default 0 check (coins >= 0)
);
alter table public.entitlements enable row level security;
drop policy if exists "own entitlements read" on public.entitlements;
create policy "own entitlements read" on public.entitlements for select to authenticated using (user_id = (select auth.uid()));

-- ---------- SWIPES + MATCHES ----------
create table if not exists public.swipes (
  swiper      uuid not null references public.profiles(id) on delete cascade,
  target      uuid not null references public.profiles(id) on delete cascade,
  action      text not null check (action in ('like','pass')),
  created_at  timestamptz not null default now(),
  primary key (swiper, target),
  check (swiper <> target)
);
create index if not exists swipes_target_idx on public.swipes (target, action);
alter table public.swipes enable row level security;
drop policy if exists "own swipes read" on public.swipes;
create policy "own swipes read" on public.swipes for select to authenticated using (swiper = (select auth.uid()));

create table if not exists public.matches (
  user_a      uuid not null references public.profiles(id) on delete cascade,
  user_b      uuid not null references public.profiles(id) on delete cascade,
  created_at  timestamptz not null default now(),
  primary key (user_a, user_b),
  check (user_a < user_b)
);
create index if not exists matches_b_idx on public.matches (user_b);
alter table public.matches enable row level security;
drop policy if exists "own matches read" on public.matches;
create policy "own matches read" on public.matches for select to authenticated
  using ((select auth.uid()) in (user_a, user_b));

-- ---------- BLOCKS + REPORTS ----------
create table if not exists public.blocks (
  blocker     uuid not null references public.profiles(id) on delete cascade,
  blocked     uuid not null references public.profiles(id) on delete cascade,
  created_at  timestamptz not null default now(),
  primary key (blocker, blocked),
  check (blocker <> blocked)
);
create index if not exists blocks_blocked_idx on public.blocks (blocked);
alter table public.blocks enable row level security;
drop policy if exists "own blocks read"   on public.blocks;
drop policy if exists "own blocks insert" on public.blocks;
drop policy if exists "own blocks delete" on public.blocks;
create policy "own blocks read"   on public.blocks for select to authenticated using (blocker = (select auth.uid()));
create policy "own blocks insert" on public.blocks for insert to authenticated with check (blocker = (select auth.uid()));
create policy "own blocks delete" on public.blocks for delete to authenticated using (blocker = (select auth.uid()));

create table if not exists public.reports (
  id          bigint generated always as identity primary key,
  reporter    uuid default auth.uid() references auth.users(id) on delete set null,
  reported    uuid references auth.users(id) on delete set null,
  reason      text not null check (char_length(reason) between 1 and 100),
  note        text not null default '' check (char_length(note) <= 300),
  status      text not null default 'open' check (status in ('open','reviewed','action_taken')),
  created_at  timestamptz not null default now()
);
alter table public.reports enable row level security;
drop policy if exists "own reports insert" on public.reports;
create policy "own reports insert" on public.reports for insert to authenticated
  with check (reporter = (select auth.uid()) and reported is distinct from reporter);

create or replace function public.is_blocked(a uuid, b uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select auth.uid() in (a, b)
     and exists (select 1 from public.blocks
                 where (blocker = a and blocked = b) or (blocker = b and blocked = a));
$$;

-- ---------- CHAT ----------
create table if not exists public.conversations (
  id               uuid primary key default gen_random_uuid(),
  user_a           uuid not null references public.profiles(id) on delete cascade,
  user_b           uuid not null references public.profiles(id) on delete cascade,
  created_by       uuid not null references public.profiles(id) on delete cascade,
  created_at       timestamptz not null default now(),
  last_message_at  timestamptz,
  read_a           timestamptz not null default 'epoch',
  read_b           timestamptz not null default 'epoch',
  unique (user_a, user_b),
  check (user_a < user_b)
);
create index if not exists conversations_b_idx on public.conversations (user_b);
alter table public.conversations enable row level security;
drop policy if exists "own conversations read" on public.conversations;
create policy "own conversations read" on public.conversations for select to authenticated
  using ((select auth.uid()) in (user_a, user_b));

-- kis kis se chat shuru ki (free limit ke liye; unmatch se ye kam nahi hota)
create table if not exists public.chat_starts (
  user_id     uuid not null references auth.users(id) on delete cascade,
  other       uuid not null,
  created_at  timestamptz not null default now(),
  primary key (user_id, other)
);
alter table public.chat_starts enable row level security;
drop policy if exists "own chat starts read" on public.chat_starts;
create policy "own chat starts read" on public.chat_starts for select to authenticated using (user_id = (select auth.uid()));

create table if not exists public.messages (
  id               bigint generated always as identity primary key,
  conversation_id  uuid not null references public.conversations(id) on delete cascade,
  sender           uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  body             text not null check (char_length(btrim(body)) between 1 and 500),
  created_at       timestamptz not null default now()
);
create index if not exists messages_conv_idx on public.messages (conversation_id, id);
alter table public.messages enable row level security;
drop policy if exists "own messages read"   on public.messages;
drop policy if exists "own messages insert" on public.messages;
create policy "own messages read" on public.messages for select to authenticated
  using (exists (select 1 from public.conversations c
                 where c.id = conversation_id and (select auth.uid()) in (c.user_a, c.user_b)));
create policy "own messages insert" on public.messages for insert to authenticated
  with check (sender = (select auth.uid())
              and exists (select 1 from public.conversations c
                          where c.id = conversation_id
                            and (select auth.uid()) in (c.user_a, c.user_b)
                            and not public.is_blocked(c.user_a, c.user_b)));

create or replace function public.after_message() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  update public.conversations
     set last_message_at = new.created_at,
         read_a = case when user_a = new.sender then new.created_at else read_a end,
         read_b = case when user_b = new.sender then new.created_at else read_b end
   where id = new.conversation_id;
  return new;
end $$;
drop trigger if exists messages_after on public.messages;
create trigger messages_after after insert on public.messages
  for each row execute function public.after_message();

-- =====================================================================
--  APP FUNCTIONS (RPC)
-- =====================================================================

-- Discover: naye profiles pehle. Skip (pass) kiye hue profiles app dobara kholne par wapas aate hain
-- (p_since = app khulne ka time; usse pehle ke pass dobara dikhenge). Like kiye hue wapas nahi aate.
drop function if exists public.discover(text, int, int, int);
create or replace function public.discover(p_show text default null, p_min int default 18, p_max int default 99,
                                           p_limit int default 20, p_since timestamptz default null)
returns table (id uuid, name text, age int, job text, bio text, tags text[], photos text[], common int)
language sql stable security definer set search_path = '' as $$
  with me as (select * from public.profiles where id = auth.uid())
  select p.id, p.name, extract(year from age(current_date, p.dob))::int, p.job, p.bio, p.tags, p.photos,
         (select count(*) from unnest(p.tags) t where t = any (me.tags))::int as common
    from public.profiles p
    cross join me
    left join public.swipes s on s.swiper = me.id and s.target = p.id
   where p.id <> me.id
     and (s.target is null
          or (s.action = 'pass' and p_since is not null and s.created_at < p_since))
     and not public.is_blocked(me.id, p.id)
     and case coalesce(p_show, me.interested)
           when 'women' then p.gender = 'woman'
           when 'men'   then p.gender = 'man'
           else true end
     and extract(year from age(current_date, p.dob)) between greatest(p_min, 18) and least(p_max, 99)
   order by (s.target is not null), common desc, random()
   limit least(greatest(p_limit, 1), 50);
$$;

-- Like / pass. Dono taraf se like ho to match bante hi true lautata hai.
create or replace function public.swipe(p_target uuid, p_action text) returns boolean
language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'NOT_AUTHENTICATED'; end if;
  if p_action not in ('like','pass') then raise exception 'BAD_ACTION'; end if;
  if p_target = me then raise exception 'SELF'; end if;
  if public.is_blocked(me, p_target) then return false; end if;
  insert into public.swipes (swiper, target, action) values (me, p_target, p_action)
  on conflict (swiper, target) do update set action = excluded.action, created_at = now();
  if p_action = 'like' and exists (select 1 from public.swipes s
                                    where s.swiper = p_target and s.target = me and s.action = 'like') then
    insert into public.matches (user_a, user_b) values (least(me, p_target), greatest(me, p_target))
    on conflict do nothing;
    return true;
  end if;
  return false;
end $$;

-- Undo: aakhri swipe wapas (match ban gaya ho to nahi)
create or replace function public.undo_swipe(p_target uuid) returns void
language sql security definer set search_path = '' as $$
  delete from public.swipes s
   where s.swiper = auth.uid() and s.target = p_target
     and not exists (select 1 from public.matches m
                      where m.user_a = least(auth.uid(), p_target) and m.user_b = greatest(auth.uid(), p_target));
$$;

create or replace function public.get_card(p_id uuid)
returns table (id uuid, name text, age int, job text, bio text, tags text[], photos text[], common int)
language sql stable security definer set search_path = '' as $$
  select p.id, p.name, extract(year from age(current_date, p.dob))::int, p.job, p.bio, p.tags, p.photos,
         (select count(*) from unnest(p.tags) t
           where t = any (coalesce((select m.tags from public.profiles m where m.id = auth.uid()), '{}'::text[])))::int
    from public.profiles p
   where p.id = p_id and auth.uid() is not null and not public.is_blocked(auth.uid(), p.id);
$$;

create or replace function public.my_matches()
returns table (id uuid, name text, age int, job text, bio text, tags text[], photos text[], common int, matched_at timestamptz, has_chat boolean)
language sql stable security definer set search_path = '' as $$
  select p.id, p.name, extract(year from age(current_date, p.dob))::int, p.job, p.bio, p.tags, p.photos,
         (select count(*) from unnest(p.tags) t
           where t = any (coalesce((select me.tags from public.profiles me where me.id = auth.uid()), '{}'::text[])))::int,
         m.created_at,
         exists (select 1 from public.conversations c join public.messages x on x.conversation_id = c.id
                  where c.user_a = m.user_a and c.user_b = m.user_b and x.sender = auth.uid())
    from public.matches m
    join public.profiles p on p.id = case when m.user_a = auth.uid() then m.user_b else m.user_a end
   where auth.uid() in (m.user_a, m.user_b)
     and not public.is_blocked(m.user_a, m.user_b)
   order by m.created_at desc;
$$;

create or replace function public.chat_status()
returns table (plus_active boolean, free_left int, coins int)
language sql stable security definer set search_path = '' as $$
  select coalesce((select e.plus_until > now() from public.entitlements e where e.user_id = auth.uid()), false),
         greatest(0, 2 - (select count(*) from public.chat_starts c where c.user_id = auth.uid()))::int,
         coalesce((select e.coins from public.entitlements e where e.user_id = auth.uid()), 0);
$$;

-- Chat shuru karna: 2 logon tak free, uske baad Milan Plus chahiye
create or replace function public.start_chat(p_other uuid) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid();
  a uuid; b uuid; cid uuid; plus boolean; used int;
begin
  if me is null then raise exception 'NOT_AUTHENTICATED'; end if;
  if p_other is null or p_other = me then raise exception 'BAD_USER'; end if;
  if not exists (select 1 from public.profiles where id = p_other) then raise exception 'NO_USER'; end if;
  if public.is_blocked(me, p_other) then raise exception 'BLOCKED'; end if;
  a := least(me, p_other); b := greatest(me, p_other);
  select c.id into cid from public.conversations c where c.user_a = a and c.user_b = b;
  if cid is not null then return cid; end if;
  if not exists (select 1 from public.chat_starts s where s.user_id = me and s.other = p_other) then
    plus := coalesce((select e.plus_until > now() from public.entitlements e where e.user_id = me), false);
    if not plus then
      select count(*) into used from public.chat_starts s where s.user_id = me;
      if used >= 2 then raise exception 'FREE_LIMIT'; end if;
    end if;
    insert into public.chat_starts (user_id, other) values (me, p_other) on conflict do nothing;
  end if;
  insert into public.conversations (user_a, user_b, created_by) values (a, b, me)
  on conflict (user_a, user_b) do nothing;
  select c.id into cid from public.conversations c where c.user_a = a and c.user_b = b;
  return cid;
end $$;

create or replace function public.my_chats()
returns table (conversation_id uuid, id uuid, name text, age int, photos text[],
               last_body text, last_sender uuid, last_at timestamptz, unread int, is_match boolean)
language sql stable security definer set search_path = '' as $$
  select c.id, p.id, p.name, extract(year from age(current_date, p.dob))::int, p.photos,
         lm.body, lm.sender, coalesce(lm.created_at, c.created_at),
         (select count(*) from public.messages m
           where m.conversation_id = c.id and m.sender <> auth.uid()
             and m.created_at > case when c.user_a = auth.uid() then c.read_a else c.read_b end)::int,
         exists (select 1 from public.matches mt where mt.user_a = c.user_a and mt.user_b = c.user_b)
    from public.conversations c
    join public.profiles p on p.id = case when c.user_a = auth.uid() then c.user_b else c.user_a end
    left join lateral (select m.body, m.sender, m.created_at from public.messages m
                        where m.conversation_id = c.id order by m.id desc limit 1) lm on true
   where auth.uid() in (c.user_a, c.user_b)
     and not public.is_blocked(c.user_a, c.user_b)
   order by coalesce(lm.created_at, c.created_at) desc;
$$;

create or replace function public.mark_read(p_conv uuid) returns void
language sql security definer set search_path = '' as $$
  update public.conversations
     set read_a = case when user_a = auth.uid() then now() else read_a end,
         read_b = case when user_b = auth.uid() then now() else read_b end
   where id = p_conv and auth.uid() in (user_a, user_b);
$$;

create or replace function public.unmatch(p_other uuid) returns void
language sql security definer set search_path = '' as $$
  delete from public.matches where user_a = least(auth.uid(), p_other) and user_b = greatest(auth.uid(), p_other);
  delete from public.conversations where user_a = least(auth.uid(), p_other) and user_b = greatest(auth.uid(), p_other);
$$;

create or replace function public.my_stats()
returns table (likes int, matches int, seen int)
language sql stable security definer set search_path = '' as $$
  select (select count(*) from public.swipes where swiper = auth.uid() and action = 'like')::int,
         (select count(*) from public.matches m where auth.uid() in (m.user_a, m.user_b)
            and not public.is_blocked(m.user_a, m.user_b))::int,
         (select count(*) from public.swipes where swiper = auth.uid())::int;
$$;

-- Block ki hui list (unblock karne ke liye)
create or replace function public.my_blocked()
returns table (id uuid, name text, age int, photos text[])
language sql stable security definer set search_path = '' as $$
  select p.id, p.name, extract(year from age(current_date, p.dob))::int, p.photos
    from public.blocks b join public.profiles p on p.id = b.blocked
   where b.blocker = auth.uid()
   order by b.created_at desc;
$$;

-- Account delete (photos app pehle khud hata deta hai)
create or replace function public.delete_account() returns void
language sql security definer set search_path = '' as $$
  delete from auth.users where id = auth.uid();
$$;

-- Functions sirf logged-in users chala sakte hain
revoke execute on function public.is_blocked(uuid, uuid), public.discover(text, int, int, int, timestamptz), public.swipe(uuid, text),
  public.undo_swipe(uuid), public.get_card(uuid), public.my_matches(), public.chat_status(), public.start_chat(uuid),
  public.my_chats(), public.mark_read(uuid), public.unmatch(uuid), public.my_stats(), public.my_blocked(), public.delete_account()
  from public, anon;
grant execute on function public.is_blocked(uuid, uuid), public.discover(text, int, int, int, timestamptz), public.swipe(uuid, text),
  public.undo_swipe(uuid), public.get_card(uuid), public.my_matches(), public.chat_status(), public.start_chat(uuid),
  public.my_chats(), public.mark_read(uuid), public.unmatch(uuid), public.my_stats(), public.my_blocked(), public.delete_account()
  to authenticated;

-- =====================================================================
--  PHOTOS (Storage bucket "photos": har user sirf apne folder mein)
-- =====================================================================
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('photos', 'photos', true, 5242880, array['image/jpeg','image/png','image/webp'])
on conflict (id) do nothing;

drop policy if exists "milan upload own photos" on storage.objects;
drop policy if exists "milan delete own photos" on storage.objects;
drop policy if exists "milan read own photos" on storage.objects;
create policy "milan read own photos" on storage.objects for select to authenticated
  using (bucket_id = 'photos' and (storage.foldername(name))[1] = (select auth.uid())::text);
create policy "milan upload own photos" on storage.objects for insert to authenticated
  with check (bucket_id = 'photos' and (storage.foldername(name))[1] = (select auth.uid())::text);
create policy "milan delete own photos" on storage.objects for delete to authenticated
  using (bucket_id = 'photos' and (storage.foldername(name))[1] = (select auth.uid())::text);

-- Table permissions (naye Supabase projects mein ye apne aap nahi milti)
grant usage on schema public to authenticated;
revoke truncate, trigger, references on public.profiles, public.entitlements, public.swipes, public.matches, public.blocks,
  public.reports, public.conversations, public.chat_starts, public.messages from anon, authenticated;
grant select, insert, update on public.profiles      to authenticated;
grant select                 on public.entitlements  to authenticated;
grant select                 on public.swipes        to authenticated;
grant select                 on public.matches       to authenticated;
grant select, insert, delete on public.blocks        to authenticated;
grant insert                 on public.reports       to authenticated;
grant select                 on public.conversations to authenticated;
grant select                 on public.chat_starts   to authenticated;
grant select, insert         on public.messages      to authenticated;

-- Trigger functions ko API se band rakho
revoke execute on function public.after_message() from public, anon, authenticated;
revoke execute on function public.check_profile() from public, anon, authenticated;

notify pgrst, 'reload schema';
