-- =====================================================================
--  CRUSHY v4 · Naye games (Saanp-Seedhi, Dots & Boxes, Never Have I Ever)
--  aur chat streak. milan_v3.sql ke baad chalao. Dobara chalana safe hai.
--  Database: koi nayi table nahi. Streak ke liye conversations me sirf 4 chhote column.
-- =====================================================================

-- ---------- Naye game types ----------
alter table public.board_games drop constraint if exists board_games_kind_check;
alter table public.board_games add constraint board_games_kind_check check (kind in ('ludo','ttt','c4','snl','dab'));
alter table public.games drop constraint if exists games_kind_check;
alter table public.games add constraint games_kind_check check (kind in ('tot','wyr','deep','nhie'));

create or replace function public.start_board(p_other uuid, p_kind text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare cid uuid; gid uuid; st jsonb; label text;
begin
  if p_kind not in ('ludo','ttt','c4','snl','dab') then raise exception 'BAD_GAME'; end if;
  cid := public.start_chat(p_other);
  st := case p_kind
          when 'ludo' then jsonb_build_object('t', jsonb_build_array(jsonb_build_array(-1,-1,-1,-1), jsonb_build_array(-1,-1,-1,-1)), 'd', null, 'last', null)
          when 'ttt'  then jsonb_build_object('b', to_jsonb(array_fill(0, array[9])), 'last', null)
          when 'c4'   then jsonb_build_object('b', to_jsonb(array_fill(0, array[42])), 'last', null)
          when 'snl'  then jsonb_build_object('p', jsonb_build_array(0, 0), 'last', null)
          else             jsonb_build_object('h', to_jsonb(array_fill(0, array[20])), 'v', to_jsonb(array_fill(0, array[20])),
                                              'b', to_jsonb(array_fill(0, array[16])), 's', jsonb_build_array(0, 0), 'last', null)
        end;
  insert into public.board_games (conversation_id, kind, players, state)
  values (cid, p_kind, array[auth.uid(), p_other], st) returning id into gid;
  label := case p_kind when 'ludo' then 'Ludo' when 'ttt' then 'Tic-Tac-Toe' when 'c4' then 'Connect 4'
                       when 'snl' then 'Snakes & Ladders' else 'Dots & Boxes' end;
  insert into public.messages (conversation_id, sender, body)
  values (cid, auth.uid(), '🎲 Let''s play ' || label || '! Open the Games tab, it''s my move first.');
  return gid;
end $$;

-- Ek chaal. Ludo {"a":"roll"} / {"a":"move","t":0..3}, TTT {"i":0..8}, C4 {"c":0..6},
-- Saanp-Seedhi {"a":"roll"}, Dots & Boxes {"t":"h"|"v","i":0..19}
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
  hh int[]; vv int[];
  jumps jsonb := '{"4":25,"13":46,"33":49,"42":63,"50":69,"62":81,"74":92,"27":5,"40":3,"43":18,"54":31,"66":45,"76":58,"89":53,"99":41}';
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

  elsif g.kind = 'snl' then
    -- Saanp-Seedhi: sirf dice. 100 pe bilkul sahi number se pahunchna hai. 6 aaye to ek aur baari.
    if p_move->>'a' is distinct from 'roll' then raise exception 'BAD_MOVE'; end if;
    b := array(select jsonb_array_elements_text(st->'p')::int);
    d := 1 + floor(random() * 6)::int;
    pos := b[me+1]; np := pos + d;
    if np > 100 then
      st := jsonb_set(st, '{last}', jsonb_build_object('by', me, 'roll', d, 'from', pos, 'to', pos, 'end', pos, 'over', true));
      update public.board_games set state = st, turn = case when d = 6 then me else 1 - me end,
             moves = moves + 1, updated_at = now() where id = p_game;
      return st;
    end if;
    gl := coalesce((jumps->>(np::text))::int, np);
    b[me+1] := gl;
    st := jsonb_set(st, '{p}', to_jsonb(b));
    st := jsonb_set(st, '{last}', jsonb_build_object('by', me, 'roll', d, 'from', pos, 'to', np, 'end', gl));
    if gl = 100 then
      update public.board_games set state = st, status = 'won', winner = me, moves = moves + 1, updated_at = now() where id = p_game;
      return st;
    end if;
    update public.board_games set state = st, turn = case when d = 6 then me else 1 - me end,
           moves = moves + 1, updated_at = now() where id = p_game;
    return st;

  elsif g.kind = 'dab' then
    -- Dots & Boxes (4x4 dibbe): h = 20 aadi lakeerein, v = 20 khadi lakeerein. Dibba poora kiya to ek aur baari.
    hh := array(select jsonb_array_elements_text(st->'h')::int);
    vv := array(select jsonb_array_elements_text(st->'v')::int);
    b  := array(select jsonb_array_elements_text(st->'b')::int);
    mine := array(select jsonb_array_elements_text(st->'s')::int);
    i := (p_move->>'i')::int; cnt := 0; movable := array[]::int[];
    if p_move->>'t' = 'h' then
      if i is null or i < 0 or i > 19 or hh[i+1] <> 0 then raise exception 'BAD_MOVE'; end if;
      hh[i+1] := me + 1; r := i / 4; c := i % 4;
      if r > 0 then movable := movable || ((r-1)*4 + c); end if;
      if r < 4 then movable := movable || (r*4 + c); end if;
    elsif p_move->>'t' = 'v' then
      if i is null or i < 0 or i > 19 or vv[i+1] <> 0 then raise exception 'BAD_MOVE'; end if;
      vv[i+1] := me + 1; r := i / 5; c := i % 5;
      if c > 0 then movable := movable || (r*4 + c - 1); end if;
      if c < 4 then movable := movable || (r*4 + c); end if;
    else
      raise exception 'BAD_MOVE';
    end if;
    foreach k in array movable loop
      dr := k / 4; dc := k % 4;
      if b[k+1] = 0 and hh[dr*4+dc+1] <> 0 and hh[(dr+1)*4+dc+1] <> 0 and vv[dr*5+dc+1] <> 0 and vv[dr*5+dc+2] <> 0 then
        b[k+1] := me + 1; cnt := cnt + 1;
      end if;
    end loop;
    mine[me+1] := mine[me+1] + cnt;
    st := jsonb_build_object('h', to_jsonb(hh), 'v', to_jsonb(vv), 'b', to_jsonb(b), 's', to_jsonb(mine),
                             'last', jsonb_build_object('by', me, 't', p_move->>'t', 'i', i, 'got', cnt));
    if not (0 = any (b)) then
      if mine[1] = mine[2] then
        update public.board_games set state = st, status = 'draw', moves = moves + 1, updated_at = now() where id = p_game;
      else
        update public.board_games set state = st, status = 'won', winner = case when mine[1] > mine[2] then 0 else 1 end,
               moves = moves + 1, updated_at = now() where id = p_game;
      end if;
      return st;
    end if;
    update public.board_games set state = st, turn = case when cnt > 0 then me else 1 - me end,
           moves = moves + 1, updated_at = now() where id = p_game;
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

create or replace function public.start_game(p_other uuid, p_kind text, p_questions int[]) returns uuid
language plpgsql security definer set search_path = '' as $$
declare cid uuid; gid uuid; label text;
begin
  if p_kind not in ('tot','wyr','deep','nhie') then raise exception 'BAD_GAME'; end if;
  if p_questions is null or cardinality(p_questions) not between 1 and 10
     or exists (select 1 from unnest(p_questions) q where q < 0 or q > 199) then raise exception 'BAD_GAME'; end if;
  cid := public.start_chat(p_other);
  insert into public.games (conversation_id, kind, questions, created_by)
  values (cid, p_kind, p_questions, auth.uid()) returning id into gid;
  label := case p_kind when 'tot' then 'This or That' when 'wyr' then 'Would You Rather'
                       when 'nhie' then 'Never Have I Ever' else 'Get to Know Me' end;
  insert into public.messages (conversation_id, sender, body)
  values (cid, auth.uid(), '🎮 I started "' || label || '"! Open the Games tab to play.');
  return gid;
end $$;

-- ---------- Chat streak ----------
-- Jis din dono ne ek dusre ko message bheja, wo din gina jaata hai. Lagataar din = streak.
-- Ek din chhoota to streak 0. Din India ke time (IST) se gine jaate hain.
alter table public.conversations
  add column if not exists streak int not null default 0,
  add column if not exists streak_day date,
  add column if not exists day_a date,
  add column if not exists day_b date;

create or replace function public.after_message() returns trigger
language plpgsql security definer set search_path = '' as $$
declare d date := (now() at time zone 'Asia/Kolkata')::date;
begin
  update public.conversations
     set last_message_at = new.created_at,
         read_a = case when user_a = new.sender then new.created_at else read_a end,
         read_b = case when user_b = new.sender then new.created_at else read_b end,
         day_a = case when user_a = new.sender then d else day_a end,
         day_b = case when user_b = new.sender then d else day_b end,
         streak = case
                    when streak_day = d then streak
                    when (case when user_a = new.sender then day_b else day_a end) = d
                      then case when streak_day = d - 1 then streak + 1 else 1 end
                    else streak end,
         streak_day = case
                    when streak_day = d then streak_day
                    when (case when user_a = new.sender then day_b else day_a end) = d then d
                    else streak_day end
   where id = new.conversation_id;
  return new;
end $$;
revoke execute on function public.after_message() from public, anon, authenticated;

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
    'streak', case when c.streak_day >= (now() at time zone 'Asia/Kolkata')::date - 1 then c.streak else 0 end,
    'typing', coalesce(pr.typing_conv = p_conv and pr.typing_at > now() - interval '6 seconds', false));
end $$;

drop function if exists public.my_chats();
create or replace function public.my_chats()
returns table (conversation_id uuid, id uuid, name text, age int, photos text[],
               last_body text, last_sender uuid, last_at timestamptz, unread int, is_match boolean, last_seen timestamptz, streak int)
language sql stable security definer set search_path = '' as $$
  select c.id, p.id, p.name, extract(year from age(current_date, p.dob))::int, p.photos,
         lm.body, lm.sender, coalesce(lm.created_at, c.created_at),
         (select count(*) from public.messages m
           where m.conversation_id = c.id and m.sender <> auth.uid()
             and m.created_at > case when c.user_a = auth.uid() then c.read_a else c.read_b end)::int,
         exists (select 1 from public.matches mt where mt.user_a = c.user_a and mt.user_b = c.user_b),
         (select pr.last_seen from public.presence pr where pr.user_id = p.id),
         case when c.streak_day >= (now() at time zone 'Asia/Kolkata')::date - 1 then c.streak else 0 end
    from public.conversations c
    join public.profiles p on p.id = case when c.user_a = auth.uid() then c.user_b else c.user_a end
    left join lateral (select m.body, m.sender, m.created_at from public.messages m
                        where m.conversation_id = c.id order by m.id desc limit 1) lm on true
   where auth.uid() in (c.user_a, c.user_b)
     and not public.is_blocked(c.user_a, c.user_b)
   order by coalesce(lm.created_at, c.created_at) desc;
$$;

revoke execute on function public.my_chats(), public.chat_poll(uuid, bigint), public.start_board(uuid, text),
  public.board_move(uuid, jsonb), public.start_game(uuid, text, int[]) from public, anon;
grant execute on function public.my_chats(), public.chat_poll(uuid, bigint), public.start_board(uuid, text),
  public.board_move(uuid, jsonb), public.start_game(uuid, text, int[]) to authenticated;

notify pgrst, 'reload schema';
