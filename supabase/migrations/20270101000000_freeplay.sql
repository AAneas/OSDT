create extension if not exists pgcrypto with schema extensions;

create table if not exists public.freeplay_rooms (
  id uuid primary key default gen_random_uuid(),
  join_code text not null unique,
  created_by uuid not null references auth.users(id) on delete cascade,
  status text not null default 'active' check (status in ('active', 'finished')),
  version integer not null default 1,
  created_at timestamptz not null default now()
);

create table if not exists public.freeplay_players (
  id uuid primary key default gen_random_uuid(),
  room_id uuid not null references public.freeplay_rooms(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  nickname text not null check (char_length(nickname) between 1 and 24),
  is_overlord boolean not null default false,
  watch_count integer not null default 0,
  last_seen_at timestamptz not null default now(),
  left_at timestamptz,
  created_at timestamptz not null default now(),
  unique (room_id, user_id)
);

create table if not exists public.freeplay_decks (
  room_id uuid primary key references public.freeplay_rooms(id) on delete cascade,
  action_cards uuid[] not null default '{}',
  excuse_cards uuid[] not null default '{}'
);

create table if not exists public.freeplay_hands (
  player_id uuid primary key references public.freeplay_players(id) on delete cascade,
  action_cards uuid[] not null default '{}',
  excuse_cards uuid[] not null default '{}'
);

create table if not exists public.freeplay_played_cards (
  id uuid primary key default gen_random_uuid(),
  room_id uuid not null references public.freeplay_rooms(id) on delete cascade,
  player_id uuid not null references public.freeplay_players(id) on delete cascade,
  card_id uuid not null,
  deck_kind text not null check (deck_kind in ('action', 'excuse')),
  played_at timestamptz not null default now()
);

create table if not exists public.freeplay_discarded_cards (
  id uuid primary key default gen_random_uuid(),
  room_id uuid not null references public.freeplay_rooms(id) on delete cascade,
  player_id uuid not null references public.freeplay_players(id) on delete cascade,
  card_id uuid not null,
  deck_kind text not null check (deck_kind in ('action', 'excuse')),
  discarded_at timestamptz not null default now()
);

create index if not exists freeplay_players_room_idx on public.freeplay_players(room_id);
create index if not exists freeplay_played_cards_room_idx on public.freeplay_played_cards(room_id, played_at);
create index if not exists freeplay_discarded_cards_room_idx on public.freeplay_discarded_cards(room_id);

create or replace function public.is_freeplay_member(p_room_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.freeplay_players
    where room_id = p_room_id
      and user_id = auth.uid()
      and left_at is null
  );
$$;

alter table public.freeplay_rooms enable row level security;
alter table public.freeplay_players enable row level security;
alter table public.freeplay_decks enable row level security;
alter table public.freeplay_hands enable row level security;
alter table public.freeplay_played_cards enable row level security;
alter table public.freeplay_discarded_cards enable row level security;

revoke all on public.freeplay_rooms, public.freeplay_players, public.freeplay_decks,
  public.freeplay_hands, public.freeplay_played_cards, public.freeplay_discarded_cards
  from anon, authenticated;

grant select on public.freeplay_rooms, public.freeplay_players,
  public.freeplay_played_cards, public.freeplay_discarded_cards to authenticated;
grant select on public.freeplay_hands to authenticated;

create policy "Members can read their room"
  on public.freeplay_rooms for select to authenticated
  using (public.is_freeplay_member(id));

create policy "Members can read the player list"
  on public.freeplay_players for select to authenticated
  using (public.is_freeplay_member(room_id));

create policy "Players can read only their own hand"
  on public.freeplay_hands for select to authenticated
  using (exists (
    select 1 from public.freeplay_players p
    where p.id = player_id and p.user_id = auth.uid()
  ));

create policy "Members can read played cards"
  on public.freeplay_played_cards for select to authenticated
  using (public.is_freeplay_member(room_id));

create policy "Members can read discarded cards"
  on public.freeplay_discarded_cards for select to authenticated
  using (public.is_freeplay_member(room_id));

create or replace function public.freeplay_create_room(
  p_nickname text,
  p_action_cards uuid[],
  p_excuse_cards uuid[]
)
returns uuid
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_room_id uuid;
  v_player_id uuid;
  v_join_code text;
  v_actions uuid[];
  v_excuses uuid[];
  v_action_count integer;
  v_excuse_count integer;
begin
  if auth.uid() is null then raise exception 'Connecte-toi pour créer une salle.'; end if;
  if p_nickname is null or char_length(btrim(p_nickname)) not between 1 and 24 then
    raise exception 'Le pseudo doit contenir de 1 à 24 caractères.';
  end if;
  if coalesce(cardinality(p_action_cards), 0) < 3 or coalesce(cardinality(p_excuse_cards), 0) < 3 then
    raise exception 'Les paquets doivent contenir au moins trois cartes de chaque type.';
  end if;
  if cardinality(p_action_cards) > 500 or cardinality(p_excuse_cards) > 500 then
    raise exception 'Les paquets fournis sont trop grands.';
  end if;

  select array_agg(card_id order by random()) into v_actions
  from unnest(p_action_cards) as cards(card_id);
  select array_agg(card_id order by random()) into v_excuses
  from unnest(p_excuse_cards) as cards(card_id);
  v_action_count := cardinality(v_actions);
  v_excuse_count := cardinality(v_excuses);

  loop
    v_join_code := upper(substr(encode(gen_random_bytes(8), 'hex'), 1, 10));
    exit when not exists (select 1 from public.freeplay_rooms where join_code = v_join_code);
  end loop;

  insert into public.freeplay_rooms (join_code, created_by)
  values (v_join_code, auth.uid())
  returning id into v_room_id;

  insert into public.freeplay_players (room_id, user_id, nickname, is_overlord)
  values (v_room_id, auth.uid(), btrim(p_nickname), true)
  returning id into v_player_id;

  insert into public.freeplay_hands (player_id, action_cards, excuse_cards)
  values (v_player_id, v_actions[1:3], v_excuses[1:3]);

  insert into public.freeplay_decks (room_id, action_cards, excuse_cards)
  values (
    v_room_id,
    case when v_action_count > 3 then v_actions[4:v_action_count] else '{}'::uuid[] end,
    case when v_excuse_count > 3 then v_excuses[4:v_excuse_count] else '{}'::uuid[] end
  );

  return v_room_id;
end;
$$;

create or replace function public.freeplay_join_room(p_join_code text, p_nickname text)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_room_id uuid;
  v_player_id uuid;
  v_actions uuid[];
  v_excuses uuid[];
  v_action_count integer;
  v_excuse_count integer;
begin
  if auth.uid() is null then raise exception 'Connecte-toi pour rejoindre une salle.'; end if;
  if p_nickname is null or char_length(btrim(p_nickname)) not between 1 and 24 then
    raise exception 'Le pseudo doit contenir de 1 à 24 caractères.';
  end if;

  select id into v_room_id
  from public.freeplay_rooms
  where join_code = upper(btrim(p_join_code)) and status = 'active';
  if v_room_id is null then raise exception 'Aucune salle active ne correspond à ce code.'; end if;

  select id into v_player_id
  from public.freeplay_players
  where room_id = v_room_id and user_id = auth.uid();

  if v_player_id is not null then
    update public.freeplay_players
    set nickname = btrim(p_nickname), last_seen_at = now(), left_at = null
    where id = v_player_id;
    update public.freeplay_rooms set version = version + 1 where id = v_room_id;
    return v_room_id;
  end if;

  select action_cards, excuse_cards into v_actions, v_excuses
  from public.freeplay_decks where room_id = v_room_id for update;
  v_action_count := coalesce(cardinality(v_actions), 0);
  v_excuse_count := coalesce(cardinality(v_excuses), 0);

  insert into public.freeplay_players (room_id, user_id, nickname, is_overlord)
  values (v_room_id, auth.uid(), btrim(p_nickname), true)
  returning id into v_player_id;

  insert into public.freeplay_hands (player_id, action_cards, excuse_cards)
  values (
    v_player_id,
    case when v_action_count > 0 then v_actions[1:least(3, v_action_count)] else '{}'::uuid[] end,
    case when v_excuse_count > 0 then v_excuses[1:least(3, v_excuse_count)] else '{}'::uuid[] end
  );

  update public.freeplay_decks
  set action_cards = case when v_action_count > 3 then v_actions[4:v_action_count] else '{}'::uuid[] end,
      excuse_cards = case when v_excuse_count > 3 then v_excuses[4:v_excuse_count] else '{}'::uuid[] end
  where room_id = v_room_id;

  update public.freeplay_rooms set version = version + 1 where id = v_room_id;
  return v_room_id;
end;
$$;

create or replace function public.freeplay_get_snapshot(p_room_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_player_id uuid;
  v_room record;
  v_hand record;
begin
  select p.id into v_player_id
  from public.freeplay_players p
  where p.room_id = p_room_id and p.user_id = auth.uid();
  if v_player_id is null then raise exception 'Tu ne fais pas partie de cette salle.'; end if;

  select id, join_code, version into v_room
  from public.freeplay_rooms where id = p_room_id;
  select action_cards, excuse_cards into v_hand
  from public.freeplay_hands where player_id = v_player_id;

  return jsonb_build_object(
    'room_id', v_room.id,
    'join_code', v_room.join_code,
    'player_id', v_player_id,
    'version', v_room.version,
    'players', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', p.id,
        'nickname', p.nickname,
        'is_overlord', p.is_overlord,
        'watch_count', p.watch_count,
        'is_connected', p.left_at is null and p.last_seen_at > now() - interval '75 seconds'
      ) order by p.created_at)
      from public.freeplay_players p where p.room_id = p_room_id
    ), '[]'::jsonb),
    'board', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', c.id,
        'player_id', c.player_id,
        'card_id', c.card_id,
        'deck_kind', c.deck_kind
      ) order by c.played_at, c.id)
      from public.freeplay_played_cards c where c.room_id = p_room_id
    ), '[]'::jsonb),
    'hand', jsonb_build_object(
      'actions', to_jsonb(coalesce(v_hand.action_cards, '{}'::uuid[])),
      'excuses', to_jsonb(coalesce(v_hand.excuse_cards, '{}'::uuid[]))
    )
  );
end;
$$;

create or replace function public.freeplay_draw_card(p_room_id uuid, p_deck_kind text)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_player_id uuid;
  v_cards uuid[];
  v_card_id uuid;
  v_remaining uuid[];
  v_count integer;
begin
  select id into v_player_id
  from public.freeplay_players where room_id = p_room_id and user_id = auth.uid();
  if v_player_id is null then raise exception 'Tu ne fais pas partie de cette salle.'; end if;
  if p_deck_kind not in ('action', 'excuse') then raise exception 'Type de pioche invalide.'; end if;

  select action_cards, excuse_cards into v_cards, v_remaining
  from public.freeplay_decks where room_id = p_room_id for update;
  if p_deck_kind = 'action' then
    v_remaining := v_cards;
  else
    v_cards := v_remaining;
  end if;
  v_count := coalesce(cardinality(v_cards), 0);
  if v_count = 0 then raise exception 'Cette pioche est vide.'; end if;
  v_card_id := v_cards[1];

  update public.freeplay_decks
  set action_cards = case when p_deck_kind = 'action' and v_count > 1 then v_cards[2:v_count]
                          when p_deck_kind = 'action' then '{}'::uuid[] else action_cards end,
      excuse_cards = case when p_deck_kind = 'excuse' and v_count > 1 then v_cards[2:v_count]
                          when p_deck_kind = 'excuse' then '{}'::uuid[] else excuse_cards end
  where room_id = p_room_id;

  update public.freeplay_hands
  set action_cards = case when p_deck_kind = 'action' then array_append(action_cards, v_card_id) else action_cards end,
      excuse_cards = case when p_deck_kind = 'excuse' then array_append(excuse_cards, v_card_id) else excuse_cards end
  where player_id = v_player_id;

  update public.freeplay_rooms set version = version + 1 where id = p_room_id;
end;
$$;

create or replace function public.freeplay_play_card(p_room_id uuid, p_card_id uuid, p_deck_kind text)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_player_id uuid;
  v_removed integer;
begin
  select id into v_player_id
  from public.freeplay_players where room_id = p_room_id and user_id = auth.uid();
  if v_player_id is null then raise exception 'Tu ne fais pas partie de cette salle.'; end if;
  if p_deck_kind not in ('action', 'excuse') then raise exception 'Type de carte invalide.'; end if;

  if p_deck_kind = 'action' then
    update public.freeplay_hands
    set action_cards = array_remove(action_cards, p_card_id)
    where player_id = v_player_id and p_card_id = any(action_cards);
  else
    update public.freeplay_hands
    set excuse_cards = array_remove(excuse_cards, p_card_id)
    where player_id = v_player_id and p_card_id = any(excuse_cards);
  end if;
  get diagnostics v_removed = row_count;
  if v_removed = 0 then raise exception 'Cette carte n’est pas dans ta main.'; end if;

  insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
  values (p_room_id, v_player_id, p_card_id, p_deck_kind);
  update public.freeplay_rooms set version = version + 1 where id = p_room_id;
end;
$$;

create or replace function public.freeplay_discard_card(p_room_id uuid, p_card_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_player_id uuid;
  v_deck_kind text;
begin
  select id into v_player_id
  from public.freeplay_players where room_id = p_room_id and user_id = auth.uid();
  if v_player_id is null then raise exception 'Tu ne fais pas partie de cette salle.'; end if;

  select case when p_card_id = any(action_cards) then 'action' else 'excuse' end
  into v_deck_kind
  from public.freeplay_hands
  where player_id = v_player_id
    and (p_card_id = any(action_cards) or p_card_id = any(excuse_cards));
  if not found then raise exception 'Cette carte n’est pas dans ta main.'; end if;

  update public.freeplay_hands
  set action_cards = array_remove(action_cards, p_card_id),
      excuse_cards = array_remove(excuse_cards, p_card_id)
  where player_id = v_player_id;

  insert into public.freeplay_discarded_cards (room_id, player_id, card_id, deck_kind)
  values (p_room_id, v_player_id, p_card_id, v_deck_kind);
  update public.freeplay_rooms set version = version + 1 where id = p_room_id;
end;
$$;

create or replace function public.freeplay_rename_player(p_room_id uuid, p_player_id uuid, p_nickname text)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_freeplay_member(p_room_id) then
    raise exception 'Tu ne fais pas partie de cette salle.';
  end if;
  if p_nickname is null or char_length(btrim(p_nickname)) not between 1 and 24 then
    raise exception 'Le pseudo doit contenir de 1 à 24 caractères.';
  end if;
  update public.freeplay_players
  set nickname = btrim(p_nickname)
  where id = p_player_id and room_id = p_room_id;
  if not found then raise exception 'Ce joueur ne fait pas partie de cette salle.'; end if;
  update public.freeplay_rooms set version = version + 1 where id = p_room_id;
end;
$$;

create or replace function public.freeplay_leave_room(p_room_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_player_id uuid;
begin
  select id into v_player_id
  from public.freeplay_players
  where room_id = p_room_id and user_id = auth.uid();
  if v_player_id is null then raise exception 'Tu ne fais pas partie de cette salle.'; end if;

  update public.freeplay_players
  set left_at = now()
  where id = v_player_id;
  if exists (
    select 1 from public.freeplay_players
    where room_id = p_room_id and left_at is null
  ) then
    update public.freeplay_rooms set version = version + 1 where id = p_room_id;
  else
    delete from public.freeplay_rooms where id = p_room_id;
  end if;
end;
$$;

create or replace function public.freeplay_ping(p_room_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_freeplay_member(p_room_id) then
    raise exception 'Tu ne fais pas partie de cette salle.';
  end if;
  update public.freeplay_players
  set last_seen_at = now()
  where room_id = p_room_id
    and user_id = auth.uid()
    and last_seen_at < now() - interval '20 seconds';
end;
$$;

revoke all on function public.is_freeplay_member(uuid) from public, anon;
revoke all on function public.freeplay_create_room(text, uuid[], uuid[]) from public, anon;
revoke all on function public.freeplay_join_room(text, text) from public, anon;
revoke all on function public.freeplay_get_snapshot(uuid) from public, anon;
revoke all on function public.freeplay_draw_card(uuid, text) from public, anon;
revoke all on function public.freeplay_play_card(uuid, uuid, text) from public, anon;
revoke all on function public.freeplay_discard_card(uuid, uuid) from public, anon;
revoke all on function public.freeplay_rename_player(uuid, uuid, text) from public, anon;
revoke all on function public.freeplay_leave_room(uuid) from public, anon;
revoke all on function public.freeplay_ping(uuid) from public, anon;
grant execute on function public.is_freeplay_member(uuid) to authenticated;
grant execute on function public.freeplay_create_room(text, uuid[], uuid[]) to authenticated;
grant execute on function public.freeplay_join_room(text, text) to authenticated;
grant execute on function public.freeplay_get_snapshot(uuid) to authenticated;
grant execute on function public.freeplay_draw_card(uuid, text) to authenticated;
grant execute on function public.freeplay_play_card(uuid, uuid, text) to authenticated;
grant execute on function public.freeplay_discard_card(uuid, uuid) to authenticated;
grant execute on function public.freeplay_rename_player(uuid, uuid, text) to authenticated;
grant execute on function public.freeplay_leave_room(uuid) to authenticated;
grant execute on function public.freeplay_ping(uuid) to authenticated;

do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'freeplay_rooms'
  ) then alter publication supabase_realtime add table public.freeplay_rooms; end if;
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'freeplay_players'
  ) then alter publication supabase_realtime add table public.freeplay_players; end if;
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'freeplay_played_cards'
  ) then alter publication supabase_realtime add table public.freeplay_played_cards; end if;
end
$$;
