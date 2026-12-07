-- =====================================================================
--  MILAN v3 · Online status, typing, Seen, Super Like, Who liked you,
--  aur database ki safai (purana bekaar data apne aap hatega)
--  milan_setup.sql ke baad chalao. Dobara chalana safe hai.
-- =====================================================================

-- ---------- PRESENCE: har user ki sirf EK row (online / typing) ----------
-- Nayi row nahi banti, wahi row update hoti hai, isliye table badhti nahi.
create table if not exists public.presence (
  user_id      uuid primary key references public.profiles(id) on delete cascade,
  last_seen    timestamptz not null default now(),
  typing_conv  uuid,
  typing_at    timestamptz
);
alter table public.presence enable row level security;   -- seedha access band; sirf functions se
revoke all on public.presence from anon, authenticated;

-- App har ~1 minute me bulata hai. 50 second ke andar dobara aaye to kuch nahi likhta.
create or replace function public.ping() returns void
language sql security definer set search_path = '' as $$
  insert into public.presence (user_id, last_seen) select auth.uid(), now()
   where auth.uid() is not null and exists (select 1 from public.profiles where id = auth.uid())
  on conflict (user_id) do update set last_seen = now()
   where public.presence.last_seen < now() - interval '50 seconds';
$$;

-- Type karte waqt (app 4 second me ek baar se zyada nahi bhejta)
create or replace function public.set_typing(p_conv uuid) returns void
language sql security definer set search_path = '' as $$
  insert into public.presence (user_id, last_seen, typing_conv, typing_at)
  select auth.uid(), now(), p_conv, now()
   where exists (select 1 from public.conversations c
                  where c.id = p_conv and auth.uid() in (c.user_a, c.user_b)
                    and not public.is_blocked(c.user_a, c.user_b))
  on conflict (user_id) do update set last_seen = now(), typing_conv = excluded.typing_conv, typing_at = now();
$$;

-- Chat ke liye EK request: naye messages + dusre ka Seen + online + typing.
-- Naya message aaya ho tabhi "read" likhta hai (har baar nahi).
create or replace function public.chat_poll(p_conv uuid, p_after bigint default 0) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  me uuid := auth.uid(); c public.conversations%rowtype; other uuid; msgs jsonb; pr public.presence%rowtype;
begin
  select * into c from public.conversations where id = p_conv;
  if not found or me is null or me not in (c.user_a, c.user_b) then raise exception 'NO_CHAT'; end if;
  other := case when c.user_a = me then c.user_b else c.user_a end;
  if public.is_blocked(c.user_a, c.user_b) then raise exception 'BLOCKED'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'sender', m.sender, 'body', m.body, 'created_at', m.created_at) order by m.id), '[]')
    into msgs
    from (select * from public.messages m                       -- pehli baar: aakhri 100; baad me sirf naye
           where m.conversation_id = p_conv and coalesce(p_after, 0) = 0
           order by m.id desc limit 100) m
   where coalesce(p_after, 0) = 0;
  if coalesce(p_after, 0) > 0 then
    select coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'sender', m.sender, 'body', m.body, 'created_at', m.created_at) order by m.id), '[]')
      into msgs
      from (select * from public.messages m
             where m.conversation_id = p_conv and m.id > p_after
             order by m.id limit 200) m;
  end if;
  if exists (select 1 from jsonb_array_elements(msgs) x where (x->>'sender')::uuid = other) then
    update public.conversations
       set read_a = case when user_a = me then now() else read_a end,
           read_b = case when user_b = me then now() else read_b end
     where id = p_conv;
  end if;
  select * into pr from public.presence where user_id = other;
  return jsonb_build_object(
    'm', msgs,
    'read', case when c.user_a = other then c.read_a else c.read_b end,
    'seen', pr.last_seen,
    'typing', coalesce(pr.typing_conv = p_conv and pr.typing_at > now() - interval '6 seconds', false));
end $$;

-- ---------- SUPER LIKE ----------
alter table public.swipes drop constraint if exists swipes_action_check;
alter table public.swipes add constraint swipes_action_check check (action in ('like','pass','super'));

-- Free: 1 Super Like roz · Plus: 5 roz
create or replace function public.swipe(p_target uuid, p_action text) returns boolean
language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid(); plus boolean; used int;
begin
  if me is null then raise exception 'NOT_AUTHENTICATED'; end if;
  if p_action not in ('like','pass','super') then raise exception 'BAD_ACTION'; end if;
  if p_target = me then raise exception 'SELF'; end if;
  if public.is_blocked(me, p_target) then return false; end if;
  if p_action = 'super' then
    plus := coalesce((select e.plus_until > now() from public.entitlements e where e.user_id = me), false);
    select count(*) into used from public.swipes s
     where s.swiper = me and s.action = 'super' and s.created_at > now() - interval '24 hours';
    if used >= (case when plus then 5 else 1 end) then raise exception 'SUPER_LIMIT'; end if;
  end if;
  insert into public.swipes (swiper, target, action) values (me, p_target, p_action)
  on conflict (swiper, target) do update set action = excluded.action, created_at = now();
  if p_action in ('like','super') and exists (select 1 from public.swipes s
                                    where s.swiper = p_target and s.target = me and s.action in ('like','super')) then
    insert into public.matches (user_a, user_b) values (least(me, p_target), greatest(me, p_target))
    on conflict do nothing;
    return true;
  end if;
  return false;
end $$;

create or replace function public.super_left() returns int
language sql stable security definer set search_path = '' as $$
  select greatest(0,
    (case when coalesce((select e.plus_until > now() from public.entitlements e where e.user_id = auth.uid()), false) then 5 else 1 end)
    - (select count(*) from public.swipes s where s.swiper = auth.uid() and s.action = 'super'
          and s.created_at > now() - interval '24 hours'))::int;
$$;

-- Discover: jisne aapko Super Like kiya wo pehle dikhega (naya column super_me)
drop function if exists public.discover(text, int, int, int, timestamptz);
create or replace function public.discover(p_show text default null, p_min int default 18, p_max int default 99,
                                           p_limit int default 20, p_since timestamptz default null)
returns table (id uuid, name text, age int, job text, bio text, tags text[], photos text[], common int, super_me boolean)
language sql stable security definer set search_path = '' as $$
  with me as (select * from public.profiles where id = auth.uid())
  select p.id, p.name, extract(year from age(current_date, p.dob))::int, p.job, p.bio, p.tags, p.photos,
         (select count(*) from unnest(p.tags) t where t = any (me.tags))::int as common,
         exists (select 1 from public.swipes x where x.swiper = p.id and x.target = me.id and x.action = 'super') as super_me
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
   order by (s.target is not null), super_me desc, common desc, random()
   limit least(greatest(p_limit, 1), 50);
$$;

-- ---------- WHO LIKED YOU ----------
-- Ginti sabko dikhegi; naam/photo sirf Milan Plus walon ko.
create or replace function public.likes_me_count() returns table (total int, supers int)
language sql stable security definer set search_path = '' as $$
  select count(*)::int, count(*) filter (where s.action = 'super')::int
    from public.swipes s
   where s.target = auth.uid() and s.action in ('like','super')
     and not exists (select 1 from public.swipes m where m.swiper = auth.uid() and m.target = s.swiper)
     and not public.is_blocked(auth.uid(), s.swiper);
$$;

create or replace function public.likes_me()
returns table (id uuid, name text, age int, job text, bio text, tags text[], photos text[], common int, super_me boolean, liked_at timestamptz)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not coalesce((select e.plus_until > now() from public.entitlements e where e.user_id = auth.uid()), false) then
    raise exception 'PLUS_ONLY';
  end if;
  return query
  select p.id, p.name, extract(year from age(current_date, p.dob))::int, p.job, p.bio, p.tags, p.photos,
         (select count(*) from unnest(p.tags) t
           where t = any (coalesce((select me.tags from public.profiles me where me.id = auth.uid()), '{}'::text[])))::int,
         s.action = 'super', s.created_at
    from public.swipes s
    join public.profiles p on p.id = s.swiper
   where s.target = auth.uid() and s.action in ('like','super')
     and not exists (select 1 from public.swipes m where m.swiper = auth.uid() and m.target = s.swiper)
     and not public.is_blocked(auth.uid(), s.swiper)
   order by (s.action = 'super') desc, s.created_at desc
   limit 100;
end $$;

-- ---------- Chat list me online dot (naya column last_seen) ----------
drop function if exists public.my_chats();
create or replace function public.my_chats()
returns table (conversation_id uuid, id uuid, name text, age int, photos text[],
               last_body text, last_sender uuid, last_at timestamptz, unread int, is_match boolean, last_seen timestamptz)
language sql stable security definer set search_path = '' as $$
  select c.id, p.id, p.name, extract(year from age(current_date, p.dob))::int, p.photos,
         lm.body, lm.sender, coalesce(lm.created_at, c.created_at),
         (select count(*) from public.messages m
           where m.conversation_id = c.id and m.sender <> auth.uid()
             and m.created_at > case when c.user_a = auth.uid() then c.read_a else c.read_b end)::int,
         exists (select 1 from public.matches mt where mt.user_a = c.user_a and mt.user_b = c.user_b),
         (select pr.last_seen from public.presence pr where pr.user_id = p.id)
    from public.conversations c
    join public.profiles p on p.id = case when c.user_a = auth.uid() then c.user_b else c.user_a end
    left join lateral (select m.body, m.sender, m.created_at from public.messages m
                        where m.conversation_id = c.id order by m.id desc limit 1) lm on true
   where auth.uid() in (c.user_a, c.user_b)
     and not public.is_blocked(c.user_a, c.user_b)
   order by coalesce(lm.created_at, c.created_at) desc;
$$;

create or replace function public.my_stats()
returns table (likes int, matches int, seen int)
language sql stable security definer set search_path = '' as $$
  select (select count(*) from public.swipes where swiper = auth.uid() and action in ('like','super'))::int,
         (select count(*) from public.matches m where auth.uid() in (m.user_a, m.user_b)
            and not public.is_blocked(m.user_a, m.user_b))::int,
         (select count(*) from public.swipes where swiper = auth.uid())::int;
$$;

-- ---------- DATABASE KI SAFAI (roz raat 3:30 baje apne aap) ----------
-- 1) 3 din purane "pass" hatao: app inhe waise bhi dobara dikha deta hai, to ye sirf jagah lete hain
-- 2) Khatam hue board games 30 din baad, ruke hue (koi chal nahi) 45 din baad
-- 3) Question games 60 din baad (unke answers saath me hat jaate hain)
create or replace function public.milan_cleanup() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare a int; b int; c int;
begin
  delete from public.swipes where action = 'pass' and created_at < now() - interval '3 days';
  get diagnostics a = row_count;
  delete from public.board_games
   where (status <> 'active' and updated_at < now() - interval '30 days')
      or updated_at < now() - interval '45 days';
  get diagnostics b = row_count;
  delete from public.games where created_at < now() - interval '60 days';
  get diagnostics c = row_count;
  return jsonb_build_object('passes', a, 'boards', b, 'games', c);
end $$;

-- Polling wali queries ke liye index
create index if not exists board_games_updated_idx on public.board_games (updated_at);
create index if not exists games_created_idx on public.games (created_at);
create index if not exists swipes_pass_idx on public.swipes (created_at) where action = 'pass';

-- ---------- Permissions ----------
revoke execute on function public.ping(), public.set_typing(uuid), public.chat_poll(uuid, bigint), public.super_left(),
  public.likes_me_count(), public.likes_me(), public.discover(text, int, int, int, timestamptz), public.my_chats(),
  public.swipe(uuid, text), public.my_stats(), public.milan_cleanup() from public, anon;
grant execute on function public.ping(), public.set_typing(uuid), public.chat_poll(uuid, bigint), public.super_left(),
  public.likes_me_count(), public.likes_me(), public.discover(text, int, int, int, timestamptz), public.my_chats(),
  public.swipe(uuid, text), public.my_stats() to authenticated;
revoke execute on function public.milan_cleanup() from authenticated;

-- Roz ka safai job (pg_cron). 22:00 UTC = 3:30 AM India.
do $$
begin
  begin
    create extension if not exists pg_cron with schema pg_catalog;
  exception when others then null;   -- pg_cron na mile to safai job skip
  end;
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'milan-cleanup';
    perform cron.schedule('milan-cleanup', '0 22 * * *', 'select public.milan_cleanup()');
  end if;
end $$;

notify pgrst, 'reload schema';
