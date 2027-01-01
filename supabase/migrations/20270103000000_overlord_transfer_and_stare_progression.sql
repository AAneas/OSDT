alter table public.freeplay_played_cards
  add column if not exists is_archived boolean not null default false;

create table if not exists public.freeplay_suggestions (
  id uuid primary key default gen_random_uuid(),
  submitted_by uuid references auth.users(id) on delete set null,
  nickname text,
  room_id uuid references public.freeplay_rooms(id) on delete set null,
  message text not null check (char_length(message) between 1 and 2000),
  created_at timestamptz not null default now()
);

alter table public.freeplay_suggestions enable row level security;
revoke all on public.freeplay_suggestions from public, anon, authenticated;
create index if not exists freeplay_suggestions_created_idx
  on public.freeplay_suggestions(created_at desc);

update public.freeplay_players p
set watch_count = coalesce((
  select max(case c.card_id
    when '90000000-0000-4000-8000-000000000002'::uuid then 1
    when '90000000-0000-4000-8000-000000000003'::uuid then 2
    when '90000000-0000-4000-8000-000000000004'::uuid then 3
    when '90000000-0000-4000-8000-000000000102'::uuid then 1
    when '90000000-0000-4000-8000-000000000103'::uuid then 2
    when '90000000-0000-4000-8000-000000000104'::uuid then 3
  end)
  from public.freeplay_played_cards c
  where c.target_player_id = p.id and c.deck_kind = 'stare'
), 0);

create or replace function public.freeplay_play_card(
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
  v_target_watch_count integer;
  v_stare_level integer;
  v_stare_in_hand boolean;
  v_removed integer;
  v_updated integer;
begin
  select id, is_overlord into v_player_id, v_is_overlord
  from public.freeplay_players where room_id = p_room_id and user_id = auth.uid() and left_at is null;
  if v_player_id is null then raise exception 'Tu ne fais pas partie de cette salle.'; end if;
  if p_deck_kind is null or p_deck_kind not in ('action', 'excuse', 'stare') then raise exception 'Type de carte invalide.'; end if;

  if p_deck_kind = 'stare' then
    if not v_is_overlord then raise exception 'Seul le Seigneur des Ténèbres peut attribuer un Regard qui tue.'; end if;
    v_stare_level := case p_card_id
      when '90000000-0000-4000-8000-000000000002'::uuid then 1
      when '90000000-0000-4000-8000-000000000003'::uuid then 2
      when '90000000-0000-4000-8000-000000000004'::uuid then 3
      when '90000000-0000-4000-8000-000000000102'::uuid then 1
      when '90000000-0000-4000-8000-000000000103'::uuid then 2
      when '90000000-0000-4000-8000-000000000104'::uuid then 3
    end;
    if v_stare_level is null then raise exception 'Carte Regard qui tue invalide.'; end if;
    if p_target_player_id is null then raise exception 'Choisis le gobelin qui reçoit ce Regard qui tue.'; end if;

    select not is_overlord, watch_count into v_target_is_goblin, v_target_watch_count
    from public.freeplay_players
    where id = p_target_player_id and room_id = p_room_id and left_at is null
    for update;
    if v_target_is_goblin is distinct from true then raise exception 'Ce gobelin ne fait pas partie de la salle.'; end if;
    if v_target_watch_count <> v_stare_level - 1 then
      raise exception 'Ce gobelin peut uniquement recevoir le Regard qui tue niveau %.', v_target_watch_count + 1;
    end if;

    select exists (
      select 1 from public.freeplay_hands
      where player_id = v_player_id and p_card_id = any(stare_cards)
    ) into v_stare_in_hand;
    if not v_stare_in_hand then raise exception 'Cette carte Regard qui tue ne fait pas partie de ta main.'; end if;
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
    get diagnostics v_removed = row_count;
    if v_removed = 0 then raise exception 'Cette carte n’est pas dans ta main.'; end if;
  end if;

  insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind, target_player_id)
  values (p_room_id, v_player_id, p_card_id, p_deck_kind, p_target_player_id);

  if p_deck_kind = 'stare' then
    update public.freeplay_players
    set watch_count = v_stare_level
    where id = p_target_player_id and not is_overlord and left_at is null and watch_count = v_stare_level - 1;
    get diagnostics v_updated = row_count;
    if v_updated = 0 then raise exception 'Le niveau de regard disponible a changé. Actualise la salle.'; end if;
  end if;
  update public.freeplay_rooms set version = version + 1 where id = p_room_id;
end;
$$;

create or replace function public.freeplay_change_overlord(
  p_room_id uuid,
  p_target_player_id uuid
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_overlord_id uuid;
  v_target_id uuid;
  v_overlord_stares uuid[];
  v_target_stares uuid[];
  v_target_actions uuid[];
  v_target_excuses uuid[];
  v_action_deck uuid[];
  v_excuse_deck uuid[];
  v_action_count integer;
  v_excuse_count integer;
  v_new_actions uuid[];
  v_new_excuses uuid[];
begin
  if auth.uid() is null then raise exception 'Connecte-toi pour changer le Seigneur des Ténèbres.'; end if;

  select id into v_overlord_id
  from public.freeplay_players
  where room_id = p_room_id and user_id = auth.uid() and is_overlord and left_at is null;
  if v_overlord_id is null then raise exception 'Seul le Seigneur des Ténèbres peut transmettre son rôle.'; end if;

  select id into v_target_id
  from public.freeplay_players
  where id = p_target_player_id and room_id = p_room_id and not is_overlord and left_at is null;
  if v_target_id is null then raise exception 'Choisis un gobelin présent dans cette salle.'; end if;

  select action_cards, excuse_cards into v_action_deck, v_excuse_deck
  from public.freeplay_decks where room_id = p_room_id for update;
  select action_cards, excuse_cards, stare_cards
  into v_target_actions, v_target_excuses, v_target_stares
  from public.freeplay_hands where player_id = v_target_id for update;
  select stare_cards into v_overlord_stares
  from public.freeplay_hands where player_id = v_overlord_id for update;

  v_action_deck := coalesce(v_action_deck, '{}'::uuid[]) || coalesce(v_target_actions, '{}'::uuid[]);
  v_excuse_deck := coalesce(v_excuse_deck, '{}'::uuid[]) || coalesce(v_target_excuses, '{}'::uuid[]);
  v_action_count := cardinality(v_action_deck);
  v_excuse_count := cardinality(v_excuse_deck);

  v_new_actions := case when v_action_count > 0 then v_action_deck[1:least(3, v_action_count)] else '{}'::uuid[] end;
  v_new_excuses := case when v_excuse_count > 0 then v_excuse_deck[1:least(3, v_excuse_count)] else '{}'::uuid[] end;
  v_action_deck := case when v_action_count > 3 then v_action_deck[4:v_action_count] else '{}'::uuid[] end;
  v_excuse_deck := case when v_excuse_count > 3 then v_excuse_deck[4:v_excuse_count] else '{}'::uuid[] end;

  update public.freeplay_decks
  set action_cards = v_action_deck, excuse_cards = v_excuse_deck
  where room_id = p_room_id;

  update public.freeplay_hands
  set action_cards = v_new_actions,
      excuse_cards = v_new_excuses,
      stare_cards = coalesce(v_target_stares, '{}'::uuid[])
  where player_id = v_overlord_id;
  update public.freeplay_hands
  set action_cards = '{}'::uuid[],
      excuse_cards = '{}'::uuid[],
      stare_cards = coalesce(v_overlord_stares, '{}'::uuid[])
  where player_id = v_target_id;

  update public.freeplay_players set is_overlord = false where id = v_overlord_id;
  update public.freeplay_players set is_overlord = true where id = v_target_id;
  update public.freeplay_rooms set version = version + 1 where id = p_room_id;
end;
$$;

revoke all on function public.freeplay_change_overlord(uuid, uuid) from public, anon;
grant execute on function public.freeplay_change_overlord(uuid, uuid) to authenticated;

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
  where p.room_id = p_room_id and p.user_id = auth.uid() and p.left_at is null;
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
        'target_player_id', c.target_player_id,
        'is_archived', c.is_archived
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

create or replace function public.freeplay_archive_played_cards(p_room_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_player_id uuid;
  v_archived integer;
begin
  select id into v_player_id
  from public.freeplay_players
  where room_id = p_room_id and user_id = auth.uid() and is_overlord and left_at is null
  for update;
  if v_player_id is null then raise exception 'Seul le Seigneur des Ténèbres peut ranger les cartes du plateau.'; end if;

  update public.freeplay_played_cards
  set is_archived = true
  where room_id = p_room_id and not is_archived;
  get diagnostics v_archived = row_count;
  if v_archived > 0 then
    update public.freeplay_rooms set version = version + 1 where id = p_room_id;
  end if;
end;
$$;

create or replace function public.freeplay_manage_played_card(
  p_room_id uuid,
  p_played_card_id uuid,
  p_action text
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_overlord_id uuid;
  v_entry record;
  v_owner_is_overlord boolean;
  v_stare_level integer;
  v_changed integer;
begin
  select id into v_overlord_id
  from public.freeplay_players
  where room_id = p_room_id and user_id = auth.uid() and is_overlord and left_at is null
  for update;
  if v_overlord_id is null then raise exception 'Seul le Seigneur des Ténèbres peut modifier les cartes du plateau.'; end if;
  if p_action is null or p_action not in ('discard', 'return') then raise exception 'Action de carte invalide.'; end if;

  select id, player_id, card_id, deck_kind, target_player_id into v_entry
  from public.freeplay_played_cards
  where id = p_played_card_id and room_id = p_room_id
  for update;
  if not found then raise exception 'Cette carte n’est plus sur le plateau.'; end if;

  select is_overlord into v_owner_is_overlord
  from public.freeplay_players
  where id = v_entry.player_id and room_id = p_room_id;
  if v_owner_is_overlord is null then raise exception 'Le joueur ayant posé cette carte est introuvable.'; end if;

  if v_entry.deck_kind = 'stare' then
    v_stare_level := case v_entry.card_id
      when '90000000-0000-4000-8000-000000000002'::uuid then 1
      when '90000000-0000-4000-8000-000000000003'::uuid then 2
      when '90000000-0000-4000-8000-000000000004'::uuid then 3
      when '90000000-0000-4000-8000-000000000102'::uuid then 1
      when '90000000-0000-4000-8000-000000000103'::uuid then 2
      when '90000000-0000-4000-8000-000000000104'::uuid then 3
    end;
    if v_stare_level is null then raise exception 'Carte Regard qui tue invalide.'; end if;
    if v_entry.target_player_id is not null then
      if exists (
        select 1
        from public.freeplay_played_cards c
        where c.room_id = p_room_id
          and c.target_player_id = v_entry.target_player_id
          and c.deck_kind = 'stare'
          and c.id <> v_entry.id
          and case c.card_id
            when '90000000-0000-4000-8000-000000000002'::uuid then 1
            when '90000000-0000-4000-8000-000000000003'::uuid then 2
            when '90000000-0000-4000-8000-000000000004'::uuid then 3
            when '90000000-0000-4000-8000-000000000102'::uuid then 1
            when '90000000-0000-4000-8000-000000000103'::uuid then 2
            when '90000000-0000-4000-8000-000000000104'::uuid then 3
          end > v_stare_level
      ) then
        raise exception 'Retire d’abord les Regards de niveau supérieur attribués à ce gobelin.';
      end if;
      update public.freeplay_players
      set watch_count = v_stare_level - 1
      where id = v_entry.target_player_id and watch_count = v_stare_level;
      get diagnostics v_changed = row_count;
      if v_changed = 0 then raise exception 'La progression du regard a changé. Actualise la salle.'; end if;
    end if;
  elsif p_action = 'return' then
    if v_owner_is_overlord then raise exception 'Une carte Action ou Excuse ne peut pas être rendue au Seigneur des Ténèbres.'; end if;
    update public.freeplay_hands
    set action_cards = case when v_entry.deck_kind = 'action' then array_append(action_cards, v_entry.card_id) else action_cards end,
        excuse_cards = case when v_entry.deck_kind = 'excuse' then array_append(excuse_cards, v_entry.card_id) else excuse_cards end
    where player_id = v_entry.player_id;
    get diagnostics v_changed = row_count;
    if v_changed = 0 then raise exception 'Impossible de rendre la carte à la main du joueur.'; end if;
  end if;

  if p_action = 'discard' then
    insert into public.freeplay_discarded_cards (room_id, player_id, card_id, deck_kind)
    values (p_room_id, v_entry.player_id, v_entry.card_id, v_entry.deck_kind);
  end if;

  delete from public.freeplay_played_cards where id = v_entry.id;
  get diagnostics v_changed = row_count;
  if v_changed = 0 then raise exception 'La carte n’a pas pu être retirée du plateau.'; end if;
  update public.freeplay_rooms set version = version + 1 where id = p_room_id;
end;
$$;

create or replace function public.freeplay_submit_suggestion(
  p_message text,
  p_nickname text,
  p_room_id uuid
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_message text;
  v_nickname text;
begin
  if auth.uid() is null then raise exception 'Connecte-toi pour envoyer une suggestion.'; end if;
  v_message := btrim(coalesce(p_message, ''));
  if char_length(v_message) not between 1 and 2000 then
    raise exception 'Le message doit contenir entre 1 et 2000 caractères.';
  end if;
  v_nickname := nullif(btrim(coalesce(p_nickname, '')), '');
  if v_nickname is not null and char_length(v_nickname) > 24 then
    raise exception 'Le pseudo ne peut pas dépasser 24 caractères.';
  end if;
  if p_room_id is not null and not exists (
    select 1 from public.freeplay_players
    where room_id = p_room_id and user_id = auth.uid() and left_at is null
  ) then
    raise exception 'Tu ne fais pas partie de cette salle.';
  end if;

  insert into public.freeplay_suggestions (submitted_by, nickname, room_id, message)
  values (auth.uid(), v_nickname, p_room_id, v_message);
end;
$$;

revoke all on function public.freeplay_archive_played_cards(uuid) from public, anon;
revoke all on function public.freeplay_manage_played_card(uuid, uuid, text) from public, anon;
revoke all on function public.freeplay_submit_suggestion(text, text, uuid) from public, anon;
grant execute on function public.freeplay_archive_played_cards(uuid) to authenticated;
grant execute on function public.freeplay_manage_played_card(uuid, uuid, text) to authenticated;
grant execute on function public.freeplay_submit_suggestion(text, text, uuid) to authenticated;

create or replace function public.freeplay_create_room(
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
    v_join_code := upper(substr(encode(gen_random_bytes(8), 'hex'), 1, 6));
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
