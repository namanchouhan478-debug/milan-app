-- =====================================================================
--  MILAN · Board games: Ludo (2 players), Tic-Tac-Toe, Connect 4
--  Har chaal server check karta hai (dice bhi server pe), taaki koi cheat na kar sake.
--  milan_setup.sql ke baad chalana.
-- =====================================================================

create table if not exists public.board_games (
  id               uuid primary key default gen_random_uuid(),
  conversation_id  uuid not null references public.conversations(id) on delete cascade,
  kind             text not null check (kind in ('ludo','ttt','c4')),
  players          uuid[] not null check (cardinality(players) = 2),
  state            jsonb not null,
  turn             int  not null default 0 check (turn in (0,1)),
  status           text not null default 'active' check (status in ('active','won','draw')),
  winner           int,
  moves            int  not null default 0,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);
create index if not exists board_games_conv_idx on public.board_games (conversation_id);

create or replace function public.in_board(p_game uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.board_games g join public.conversations c on c.id = g.conversation_id
                 where g.id = p_game and auth.uid() in (c.user_a, c.user_b)
                   and not public.is_blocked(c.user_a, c.user_b));
$$;

alter table public.board_games enable row level security;
drop policy if exists "players read boards" on public.board_games;
create policy "players read boards" on public.board_games for select to authenticated using (public.in_board(id));
revoke all on public.board_games from anon, authenticated;
grant select on public.board_games to authenticated;

-- Naya board game (shuru karne wala pehle chalega; Ludo mein Red)
create or replace function public.start_board(p_other uuid, p_kind text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare cid uuid; gid uuid; st jsonb; label text;
begin
  if p_kind not in ('ludo','ttt','c4') then raise exception 'BAD_GAME'; end if;
  cid := public.start_chat(p_other);
  st := case p_kind
          when 'ludo' then jsonb_build_object('t', jsonb_build_array(jsonb_build_array(-1,-1,-1,-1), jsonb_build_array(-1,-1,-1,-1)), 'd', null, 'last', null)
          when 'ttt'  then jsonb_build_object('b', to_jsonb(array_fill(0, array[9])), 'last', null)
          else             jsonb_build_object('b', to_jsonb(array_fill(0, array[42])), 'last', null)
        end;
  insert into public.board_games (conversation_id, kind, players, state)
  values (cid, p_kind, array[auth.uid(), p_other], st) returning id into gid;
  label := case p_kind when 'ludo' then 'Ludo' when 'ttt' then 'Tic-Tac-Toe' else 'Connect 4' end;
  insert into public.messages (conversation_id, sender, body)
  values (cid, auth.uid(), '🎲 Let''s play ' || label || '! Open the Games tab, it''s my move first.');
  return gid;
end $$;

-- Ek chaal. p_move: Ludo {"a":"roll"} / {"a":"move","t":0..3}, TTT {"i":0..8}, C4 {"c":0..6}
create or replace function public.board_move(p_game uuid, p_move jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  g public.board_games%rowtype;
  me int; st jsonb; b int[]; i int; r int; c int; k int; dr int; dc int; cnt int; isfull boolean;
  lines int[] := array[0,1,2, 3,4,5, 6,7,8, 0,3,6, 1,4,7, 2,5,8, 0,4,8, 2,4,6];
  mine int[]; opp int[]; d int; pos int; np int; gl int; extra boolean; cap boolean;
  off int[] := array[0, 26];
  safe int[] := array[0, 8, 13, 21, 26, 34, 39, 47];
  movable int[];
begin
  select * into g from public.board_games where id = p_game for update;
  if not found or not public.in_board(p_game) then raise exception 'NO_GAME'; end if;
  if g.status <> 'active' then raise exception 'GAME_OVER'; end if;
  me := array_position(g.players, auth.uid()) - 1;
  if me is null then raise exception 'NO_GAME'; end if;
  if g.turn <> me then raise exception 'NOT_YOUR_TURN'; end if;
  st := g.state;

  if g.kind = 'ttt' then
    b := array(select jsonb_array_elements_text(st->'b')::int);
    i := (p_move->>'i')::int;
    if i is null or i < 0 or i > 8 or b[i+1] <> 0 then raise exception 'BAD_MOVE'; end if;
    b[i+1] := me + 1;
    st := jsonb_set(st, '{b}', to_jsonb(b));
    st := jsonb_set(st, '{last}', jsonb_build_object('by', me, 'i', i));
    for k in 0..7 loop
      if b[lines[k*3+1]+1] = me+1 and b[lines[k*3+2]+1] = me+1 and b[lines[k*3+3]+1] = me+1 then
        st := jsonb_set(st, '{line}', to_jsonb(array[lines[k*3+1], lines[k*3+2], lines[k*3+3]]));
        update public.board_games set state = st, status = 'won', winner = me, moves = moves + 1, updated_at = now() where id = p_game;
        return st;
      end if;
    end loop;
    if not (0 = any (b)) then
      update public.board_games set state = st, status = 'draw', moves = moves + 1, updated_at = now() where id = p_game;
      return st;
    end if;
    update public.board_games set state = st, turn = 1 - me, moves = moves + 1, updated_at = now() where id = p_game;
    return st;

  elsif g.kind = 'c4' then
    b := array(select jsonb_array_elements_text(st->'b')::int);
    c := (p_move->>'c')::int;
    if c is null or c < 0 or c > 6 then raise exception 'BAD_MOVE'; end if;
    r := null;
    for k in reverse 5..0 loop
      if b[k*7 + c + 1] = 0 then r := k; exit; end if;
    end loop;
    if r is null then raise exception 'COLUMN_FULL'; end if;
    b[r*7 + c + 1] := me + 1;
    st := jsonb_set(st, '{b}', to_jsonb(b));
    st := jsonb_set(st, '{last}', jsonb_build_object('by', me, 'r', r, 'c', c));
    -- 4 in a line? (horizontal, vertical, 2 diagonals)
    for k in 1..4 loop
      dr := (array[0,1,1,1])[k]; dc := (array[1,0,1,-1])[k];
      cnt := 1;
      i := 1; while r+dr*i between 0 and 5 and c+dc*i between 0 and 6 and b[(r+dr*i)*7 + c+dc*i + 1] = me+1 loop cnt := cnt+1; i := i+1; end loop;
      i := 1; while r-dr*i between 0 and 5 and c-dc*i between 0 and 6 and b[(r-dr*i)*7 + c-dc*i + 1] = me+1 loop cnt := cnt+1; i := i+1; end loop;
      if cnt >= 4 then
        update public.board_games set state = st, status = 'won', winner = me, moves = moves + 1, updated_at = now() where id = p_game;
        return st;
      end if;
    end loop;
    isfull := not (0 = any (b));
    if isfull then
      update public.board_games set state = st, status = 'draw', moves = moves + 1, updated_at = now() where id = p_game;
      return st;
    end if;
    update public.board_games set state = st, turn = 1 - me, moves = moves + 1, updated_at = now() where id = p_game;
    return st;

  else -- LUDO: rel position -1 = ghar (yard), 0..50 = rasta, 51..55 = home column, 56 = pahunch gaya
    mine := array(select jsonb_array_elements_text(st->'t'->me)::int);
    opp  := array(select jsonb_array_elements_text(st->'t'->(1-me))::int);
    if p_move->>'a' = 'roll' then
      if st->>'d' is not null then raise exception 'MOVE_FIRST'; end if;
      d := 1 + floor(random() * 6)::int;
      movable := array(select k2 from generate_series(1,4) k2
                       where (mine[k2] = -1 and d = 6) or (mine[k2] >= 0 and mine[k2] + d <= 56));
      if cardinality(movable) = 0 then
        st := jsonb_set(jsonb_set(st, '{d}', 'null'::jsonb), '{last}', jsonb_build_object('by', me, 'roll', d, 'pass', true));
        update public.board_games set state = st, turn = 1 - me, moves = moves + 1, updated_at = now() where id = p_game;
      else
        st := jsonb_set(jsonb_set(st, '{d}', to_jsonb(d)), '{last}', jsonb_build_object('by', me, 'roll', d));
        update public.board_games set state = st, updated_at = now() where id = p_game;
      end if;
      return st;
    elsif p_move->>'a' = 'move' then
      if st->>'d' is null then raise exception 'ROLL_FIRST'; end if;
      d := (st->>'d')::int;
      k := (p_move->>'t')::int;
      if k is null or k < 0 or k > 3 then raise exception 'BAD_MOVE'; end if;
      pos := mine[k+1];
      if pos = -1 then
        if d <> 6 then raise exception 'BAD_MOVE'; end if;
        np := 0;
      else
        if pos + d > 56 then raise exception 'BAD_MOVE'; end if;
        np := pos + d;
      end if;
      cap := false;
      if np <= 50 then
        gl := (np + off[me+1]) % 52;
        if not (gl = any (safe)) then
          for i in 1..4 loop
            if opp[i] between 0 and 50 and (opp[i] + off[2-me]) % 52 = gl then opp[i] := -1; cap := true; end if;
          end loop;
        end if;
      end if;
      mine[k+1] := np;
      st := jsonb_set(st, array['t', me::text], to_jsonb(mine));
      st := jsonb_set(st, array['t', (1-me)::text], to_jsonb(opp));
      st := jsonb_set(jsonb_set(st, '{d}', 'null'::jsonb), '{last}', jsonb_build_object('by', me, 'roll', d, 'tok', k, 'from', pos, 'to', np, 'cap', cap));
      if mine = array[56,56,56,56] then
        update public.board_games set state = st, status = 'won', winner = me, moves = moves + 1, updated_at = now() where id = p_game;
        return st;
      end if;
      extra := (d = 6) or cap or (np = 56);
      update public.board_games set state = st, turn = case when extra then me else 1 - me end,
             moves = moves + 1, updated_at = now() where id = p_game;
      return st;
    else
      raise exception 'BAD_MOVE';
    end if;
  end if;
end $$;

-- Mere board games
create or replace function public.my_boards()
returns table (id uuid, kind text, players uuid[], turn int, status text, winner int, moves int, updated_at timestamptz,
               partner_id uuid, partner_name text, partner_photos text[])
language sql stable security definer set search_path = '' as $$
  select g.id, g.kind, g.players, g.turn, g.status, g.winner, g.moves, g.updated_at, p.id, p.name, p.photos
    from public.board_games g
    join public.conversations c on c.id = g.conversation_id
    join public.profiles p on p.id = case when c.user_a = auth.uid() then c.user_b else c.user_a end
   where auth.uid() in (c.user_a, c.user_b) and not public.is_blocked(c.user_a, c.user_b)
   order by g.updated_at desc
   limit 50;
$$;

revoke execute on function public.in_board(uuid), public.start_board(uuid, text), public.board_move(uuid, jsonb), public.my_boards() from public, anon;
grant execute on function public.in_board(uuid), public.start_board(uuid, text), public.board_move(uuid, jsonb), public.my_boards() to authenticated;

notify pgrst, 'reload schema';
