alter table public.freeplay_hands
  add column if not exists stare_cards uuid[] not null default '{}';

alter table public.freeplay_played_cards
  add column if not exists target_player_id uuid references public.freeplay_players(id) on delete cascade;

alter table public.freeplay_played_cards
  drop constraint if exists freeplay_played_cards_deck_kind_check;
alter table public.freeplay_played_cards
  add constraint freeplay_played_cards_deck_kind_check check (deck_kind in ('action', 'excuse', 'stare'));

alter table public.freeplay_discarded_cards
  drop constraint if exists freeplay_discarded_cards_deck_kind_check;
alter table public.freeplay_discarded_cards
  add constraint freeplay_discarded_cards_deck_kind_check check (deck_kind in ('action', 'excuse', 'stare'));

update public.freeplay_players p
set is_overlord = (p.user_id = r.created_by)
from public.freeplay_rooms r
where p.room_id = r.id;

update public.freeplay_decks d
set action_cards = coalesce(d.action_cards, '{}'::uuid[]) || coalesce(h.action_cards, '{}'::uuid[]),
    excuse_cards = coalesce(d.excuse_cards, '{}'::uuid[]) || coalesce(h.excuse_cards, '{}'::uuid[])
from public.freeplay_players p
join public.freeplay_hands h on h.player_id = p.id
where p.room_id = d.room_id and p.is_overlord;

update public.freeplay_hands h
set action_cards = '{}'::uuid[],
    excuse_cards = '{}'::uuid[],
    stare_cards = array[
      '90000000-0000-4000-8000-000000000102'::uuid,
      '90000000-0000-4000-8000-000000000103'::uuid,
      '90000000-0000-4000-8000-000000000104'::uuid
    ]
from public.freeplay_players p
where p.id = h.player_id and p.is_overlord;

drop function if exists public.freeplay_create_room(text, uuid[], uuid[]);
create function public.freeplay_create_room(
  p_nickname text,
  p_action_cards uuid[],
  p_excuse_cards uuid[],
  p_stare_cards uuid[]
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
  if coalesce(cardinality(p_stare_cards), 0) <> 3
     or (select count(distinct card_id) from unnest(p_stare_cards) as cards(card_id)) <> 3 then
    raise exception 'Le Seigneur des Ténèbres doit recevoir les trois cartes Regard qui tue.';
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

  insert into public.freeplay_hands (player_id, action_cards, excuse_cards, stare_cards)
  values (v_player_id, '{}'::uuid[], '{}'::uuid[], p_stare_cards);

  insert into public.freeplay_decks (room_id, action_cards, excuse_cards)
  values (
    v_room_id,
    case when v_action_count > 0 then v_actions else '{}'::uuid[] end,
    case when v_excuse_count > 0 then v_excuses else '{}'::uuid[] end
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
  values (v_room_id, auth.uid(), btrim(p_nickname), false)
  returning id into v_player_id;

  insert into public.freeplay_hands (player_id, action_cards, excuse_cards, stare_cards)
  values (
    v_player_id,
    case when v_action_count > 0 then v_actions[1:least(3, v_action_count)] else '{}'::uuid[] end,
    case when v_excuse_count > 0 then v_excuses[1:least(3, v_excuse_count)] else '{}'::uuid[] end,
    '{}'::uuid[]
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
  select action_cards, excuse_cards, stare_cards into v_hand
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
        'deck_kind', c.deck_kind,
        'target_player_id', c.target_player_id
      ) order by c.played_at, c.id)
      from public.freeplay_played_cards c where c.room_id = p_room_id
    ), '[]'::jsonb),
    'hand', jsonb_build_object(
      'actions', to_jsonb(coalesce(v_hand.action_cards, '{}'::uuid[])),
      'excuses', to_jsonb(coalesce(v_hand.excuse_cards, '{}'::uuid[])),
      'stares', to_jsonb(coalesce(v_hand.stare_cards, '{}'::uuid[]))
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
  v_is_overlord boolean;
  v_cards uuid[];
  v_card_id uuid;
  v_remaining uuid[];
  v_count integer;
begin
  select id, is_overlord into v_player_id, v_is_overlord
  from public.freeplay_players where room_id = p_room_id and user_id = auth.uid();
  if v_player_id is null then raise exception 'Tu ne fais pas partie de cette salle.'; end if;
  if v_is_overlord then raise exception 'Le Seigneur des Ténèbres ne peut pas piocher de cartes Action ou Excuse.'; end if;
  if p_deck_kind is null or p_deck_kind not in ('action', 'excuse') then raise exception 'Type de pioche invalide.'; end if;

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

drop function if exists public.freeplay_play_card(uuid, uuid, text);
create function public.freeplay_play_card(
  p_room_id uuid,
  p_card_id uuid,
  p_deck_kind text,
  p_target_player_id uuid default null
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_player_id uuid;
  v_is_overlord boolean;
  v_target_is_goblin boolean;
  v_removed integer;
begin
  select id, is_overlord into v_player_id, v_is_overlord
  from public.freeplay_players where room_id = p_room_id and user_id = auth.uid();
  if v_player_id is null then raise exception 'Tu ne fais pas partie de cette salle.'; end if;
  if p_deck_kind is null or p_deck_kind not in ('action', 'excuse', 'stare') then raise exception 'Type de carte invalide.'; end if;

  if p_deck_kind = 'stare' then
    if not v_is_overlord then raise exception 'Seul le Seigneur des Ténèbres peut attribuer un Regard qui tue.'; end if;
    if p_target_player_id is null then raise exception 'Choisis le gobelin qui reçoit ce Regard qui tue.'; end if;
    select exists (
      select 1 from public.freeplay_players
      where id = p_target_player_id and room_id = p_room_id and not is_overlord and left_at is null
    ) into v_target_is_goblin;
    if not v_target_is_goblin then raise exception 'Ce gobelin ne fait pas partie de la salle.'; end if;

    update public.freeplay_hands
    set stare_cards = array_remove(stare_cards, p_card_id)
    where player_id = v_player_id and p_card_id = any(stare_cards);
  else
    if v_is_overlord then raise exception 'Le Seigneur des Ténèbres ne peut jouer que des cartes Regard qui tue.'; end if;
    if p_target_player_id is not null then raise exception 'Seul un Regard qui tue peut être attribué à un joueur.'; end if;
    if p_deck_kind = 'action' then
      update public.freeplay_hands
      set action_cards = array_remove(action_cards, p_card_id)
      where player_id = v_player_id and p_card_id = any(action_cards);
    else
      update public.freeplay_hands
      set excuse_cards = array_remove(excuse_cards, p_card_id)
      where player_id = v_player_id and p_card_id = any(excuse_cards);
    end if;
  end if;
  get diagnostics v_removed = row_count;
  if v_removed = 0 then raise exception 'Cette carte n’est pas dans ta main.'; end if;

  insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind, target_player_id)
  values (p_room_id, v_player_id, p_card_id, p_deck_kind, p_target_player_id);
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
  v_is_overlord boolean;
  v_deck_kind text;
begin
  select id, is_overlord into v_player_id, v_is_overlord
  from public.freeplay_players where room_id = p_room_id and user_id = auth.uid();
  if v_player_id is null then raise exception 'Tu ne fais pas partie de cette salle.'; end if;
  if v_is_overlord then raise exception 'Le Seigneur des Ténèbres ne peut pas défausser ses cartes Regard qui tue.'; end if;

  select case when p_card_id = any(action_cards) then 'action'
              when p_card_id = any(excuse_cards) then 'excuse'
              else 'stare' end
  into v_deck_kind
  from public.freeplay_hands
  where player_id = v_player_id
    and (p_card_id = any(action_cards) or p_card_id = any(excuse_cards) or p_card_id = any(stare_cards));
  if not found then raise exception 'Cette carte n’est pas dans ta main.'; end if;
  if v_deck_kind = 'stare' then raise exception 'Un Regard qui tue doit être attribué à un gobelin.'; end if;

  update public.freeplay_hands
  set action_cards = array_remove(action_cards, p_card_id),
      excuse_cards = array_remove(excuse_cards, p_card_id)
  where player_id = v_player_id;

  insert into public.freeplay_discarded_cards (room_id, player_id, card_id, deck_kind)
  values (p_room_id, v_player_id, p_card_id, v_deck_kind);
  update public.freeplay_rooms set version = version + 1 where id = p_room_id;
end;
$$;

revoke all on function public.freeplay_create_room(text, uuid[], uuid[], uuid[]) from public, anon;
revoke all on function public.freeplay_join_room(text, text) from public, anon;
revoke all on function public.freeplay_get_snapshot(uuid) from public, anon;
revoke all on function public.freeplay_draw_card(uuid, text) from public, anon;
revoke all on function public.freeplay_play_card(uuid, uuid, text, uuid) from public, anon;
revoke all on function public.freeplay_discard_card(uuid, uuid) from public, anon;

grant execute on function public.freeplay_create_room(text, uuid[], uuid[], uuid[]) to authenticated;
grant execute on function public.freeplay_join_room(text, text) to authenticated;
grant execute on function public.freeplay_get_snapshot(uuid) to authenticated;
grant execute on function public.freeplay_draw_card(uuid, text) to authenticated;
grant execute on function public.freeplay_play_card(uuid, uuid, text, uuid) to authenticated;
grant execute on function public.freeplay_discard_card(uuid, uuid) to authenticated;
