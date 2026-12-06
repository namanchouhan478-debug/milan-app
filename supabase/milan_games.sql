-- =====================================================================
--  MILAN · Couples games (milan_setup.sql ke baad chalana)
--  Games: tot = This or That, wyr = Would You Rather, deep = Get to Know Me
-- =====================================================================

create table if not exists public.games (
  id               uuid primary key default gen_random_uuid(),
  conversation_id  uuid not null references public.conversations(id) on delete cascade,
  kind             text not null check (kind in ('tot','wyr','deep')),
  questions        int[] not null check (cardinality(questions) between 1 and 10),
  created_by       uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  created_at       timestamptz not null default now()
);
create index if not exists games_conv_idx on public.games (conversation_id);

create table if not exists public.game_answers (
  game_id     uuid not null references public.games(id) on delete cascade,
  user_id     uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  idx         int  not null check (idx between 0 and 9),
  answer      text not null check (char_length(btrim(answer)) between 1 and 200),
  created_at  timestamptz not null default now(),
  primary key (game_id, user_id, idx)
);

-- Kya main is game ka player hoon (aur block to nahi)?
create or replace function public.in_game(p_game uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.games g join public.conversations c on c.id = g.conversation_id
                 where g.id = p_game and auth.uid() in (c.user_a, c.user_b)
                   and not public.is_blocked(c.user_a, c.user_b));
$$;
-- Maine ye sawaal answer kar diya? (dusre ka jawab tabhi dikhe)
create or replace function public.answered(p_game uuid, p_idx int) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.game_answers a
                 where a.game_id = p_game and a.idx = p_idx and a.user_id = auth.uid());
$$;

alter table public.games enable row level security;
alter table public.game_answers enable row level security;
drop policy if exists "players read games" on public.games;
drop policy if exists "players read answers" on public.game_answers;
drop policy if exists "players add own answers" on public.game_answers;
create policy "players read games" on public.games for select to authenticated
  using (public.in_game(id));
create policy "players read answers" on public.game_answers for select to authenticated
  using (public.in_game(game_id) and (user_id = (select auth.uid()) or public.answered(game_id, idx)));
create policy "players add own answers" on public.game_answers for insert to authenticated
  with check (user_id = (select auth.uid()) and public.in_game(game_id)
              and idx < (select cardinality(g.questions) from public.games g where g.id = game_id));

revoke all on public.games, public.game_answers from anon, authenticated;
grant select on public.games to authenticated;
grant select, insert on public.game_answers to authenticated;

-- Naya game shuru (chat ka free limit yahan bhi lagta hai), aur chat mein ek message
create or replace function public.start_game(p_other uuid, p_kind text, p_questions int[]) returns uuid
language plpgsql security definer set search_path = '' as $$
declare cid uuid; gid uuid; label text;
begin
  if p_kind not in ('tot','wyr','deep') then raise exception 'BAD_GAME'; end if;
  if p_questions is null or cardinality(p_questions) not between 1 and 10
     or exists (select 1 from unnest(p_questions) q where q < 0 or q > 199) then raise exception 'BAD_GAME'; end if;
  cid := public.start_chat(p_other);
  insert into public.games (conversation_id, kind, questions, created_by)
  values (cid, p_kind, p_questions, auth.uid()) returning id into gid;
  label := case p_kind when 'tot' then 'This or That' when 'wyr' then 'Would You Rather' else 'Get to Know Me' end;
  insert into public.messages (conversation_id, sender, body)
  values (cid, auth.uid(), '🎮 I started "' || label || '"! Open the Games tab to play.');
  return gid;
end $$;

-- Mere saare games, partner aur progress ke saath
create or replace function public.my_games()
returns table (id uuid, kind text, questions int[], created_at timestamptz, created_by uuid,
               partner_id uuid, partner_name text, partner_photos text[], mine int, theirs int)
language sql stable security definer set search_path = '' as $$
  select g.id, g.kind, g.questions, g.created_at, g.created_by, p.id, p.name, p.photos,
         (select count(*) from public.game_answers a where a.game_id = g.id and a.user_id = auth.uid())::int,
         (select count(*) from public.game_answers a where a.game_id = g.id and a.user_id = p.id)::int
    from public.games g
    join public.conversations c on c.id = g.conversation_id
    join public.profiles p on p.id = case when c.user_a = auth.uid() then c.user_b else c.user_a end
   where auth.uid() in (c.user_a, c.user_b) and not public.is_blocked(c.user_a, c.user_b)
   order by g.created_at desc
   limit 50;
$$;

revoke execute on function public.in_game(uuid), public.answered(uuid, int), public.start_game(uuid, text, int[]), public.my_games() from public, anon;
grant execute on function public.in_game(uuid), public.answered(uuid, int), public.start_game(uuid, text, int[]), public.my_games() to authenticated;

notify pgrst, 'reload schema';
