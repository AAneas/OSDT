alter table public.freeplay_decks
  add column if not exists overlord_deck uuid[] not null default '{}',
  add column if not exists adversary_deck uuid[] not null default '{}';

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
  v_card_ids uuid[];
begin
  select p.id into v_player_id
  from public.freeplay_players p
  where p.room_id = p_room_id and p.user_id = auth.uid() and p.left_at is null;
  if v_player_id is null then raise exception 'Tu ne fais pas partie de cette salle.'; end if;

  select id, join_code, version into v_room
  from public.freeplay_rooms where id = p_room_id;
  select action_cards, excuse_cards, stare_cards into v_hand
  from public.freeplay_hands where player_id = v_player_id;

  select coalesce(array_agg(card_id order by card_id), '{}'::uuid[])
  into v_card_ids
  from public.freeplay_card_metadata
  where room_id = p_room_id;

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
    ),
    'card_ids', to_jsonb(coalesce(v_card_ids, '{}'::uuid[]))
  );
end;
$$;

create or replace function public.freeplay_no_next_player(
  p_room_id uuid,
  p_current_player_id uuid,
  p_dead_player_ids uuid[] default '{}'::uuid[]
)
returns uuid
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_host_id uuid;
  v_order uuid[];
  v_index integer;
begin
  select id into v_host_id
  from public.freeplay_players
  where room_id = p_room_id and is_overlord and left_at is null;

  select array_agg(p.id order by p.created_at, p.id)
  into v_order
  from public.freeplay_players p
  where p.room_id = p_room_id
    and p.left_at is null
    and p.id <> v_host_id
    and not (p.id = any(p_dead_player_ids));

  if v_order is null or cardinality(v_order) = 0 then
    return v_host_id;
  end if;

  if p_current_player_id is null or p_current_player_id = v_host_id then
    return v_order[1];
  end if;

  v_index := array_position(v_order, p_current_player_id);
  if v_index is null then
    return v_order[1];
  end if;
  if v_index < cardinality(v_order) then
    return v_order[v_index + 1];
  end if;
  return v_host_id;
end;
$$;

create or replace function public.freeplay_no_first_hero(
  p_room_id uuid,
  p_dead_player_ids uuid[] default '{}'::uuid[]
)
returns uuid
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_host_id uuid;
  v_hero uuid;
begin
  select id into v_host_id
  from public.freeplay_players
  where room_id = p_room_id and is_overlord and left_at is null;

  select p.id into v_hero
  from public.freeplay_players p
  where p.room_id = p_room_id
    and p.left_at is null
    and p.id <> v_host_id
    and not (p.id = any(p_dead_player_ids))
  order by p.created_at, p.id
  limit 1;

  return v_hero;
end;
$$;

create or replace function public.freeplay_start_guided_game(p_room_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_user_id uuid := auth.uid();
  v_created_by uuid;
  v_game_mode text;
  v_settings jsonb;
  v_state jsonb;
  v_host_player_id uuid;
  v_player record;
  v_actions uuid[];
  v_excuses uuid[];
  v_player_actions uuid[];
  v_player_excuses uuid[];
  v_action_count integer;
  v_excuse_count integer;
  v_initial_excuse_count integer;
  v_mixed_deal integer;
  v_index integer;
  v_card_id uuid;
  v_deck_kind text;
  v_pool uuid[];
  v_half integer;
  v_overlord_deck uuid[];
  v_adversary_deck uuid[];
  v_mission_candidates uuid[];
  v_stare_cards uuid[] := array[
    '90000000-0000-4000-8000-000000000102'::uuid,
    '90000000-0000-4000-8000-000000000103'::uuid,
    '90000000-0000-4000-8000-000000000104'::uuid
  ];
begin
  if v_user_id is null then raise exception 'Connecte-toi pour lancer la partie.'; end if;

  select r.created_by, r.game_mode, r.game_settings, r.game_state
  into v_created_by, v_game_mode, v_settings, v_state
  from public.freeplay_rooms r
  where r.id = p_room_id
  for update;
  if not found then raise exception 'Salle introuvable.'; end if;
  if v_game_mode = 'freeplay' then raise exception 'Le Freeplay ne nécessite pas de lancement.'; end if;
  if v_state->>'phase' <> 'waiting' then raise exception 'Cette partie guidée a déjà été lancée.'; end if;
  if v_user_id <> v_created_by then raise exception 'Seul le créateur de la salle peut lancer la partie.'; end if;
  if (
    select count(*)
    from public.freeplay_players
    where room_id = p_room_id and left_at is null
  ) < 2 then
    raise exception 'Il faut au moins deux joueurs pour commencer un mode guidé.';
  end if;

  v_host_player_id := (v_state->>'hostPlayerId')::uuid;
  if v_host_player_id is null then
    select id into v_host_player_id
    from public.freeplay_players
    where room_id = p_room_id and user_id = v_created_by and left_at is null;
  end if;
  v_initial_excuse_count := coalesce((v_settings->>'excuseHandSize')::integer, 3);

  select coalesce(array_agg(card_id order by random()), '{}'::uuid[])
  into v_actions
  from (
    select unnest(d.action_cards) as card_id
    from public.freeplay_decks d where d.room_id = p_room_id
    union all
    select unnest(h.action_cards) as card_id
    from public.freeplay_hands h
    join public.freeplay_players p on p.id = h.player_id
    where p.room_id = p_room_id and p.left_at is null
  ) available_actions;
  select coalesce(array_agg(card_id order by random()), '{}'::uuid[])
  into v_excuses
  from (
    select unnest(d.excuse_cards) as card_id
    from public.freeplay_decks d where d.room_id = p_room_id
    union all
    select unnest(h.excuse_cards) as card_id
    from public.freeplay_hands h
    join public.freeplay_players p on p.id = h.player_id
    where p.room_id = p_room_id and p.left_at is null
  ) available_excuses;

  update public.freeplay_hands h
  set action_cards = '{}'::uuid[],
      excuse_cards = '{}'::uuid[],
      stare_cards = '{}'::uuid[]
  where h.player_id in (
    select p.id from public.freeplay_players p
    where p.room_id = p_room_id and p.left_at is null
  );
  update public.freeplay_decks
  set action_cards = v_actions, excuse_cards = v_excuses
  where room_id = p_room_id;

  update public.freeplay_players
  set is_overlord = v_game_mode <> 'brief' and user_id = v_created_by,
      watch_count = 0
  where room_id = p_room_id and left_at is null;

  v_action_count := cardinality(v_actions);
  v_excuse_count := cardinality(v_excuses);

  if v_game_mode = 'yes_overlord' then
    for v_player in
      select id, user_id from public.freeplay_players
      where room_id = p_room_id and left_at is null
      order by created_at, id
    loop
      v_player_actions := '{}'::uuid[];
      v_player_excuses := '{}'::uuid[];
      if v_player.id <> v_host_player_id then
        for v_index in 1..3 loop
          v_player_actions := array_append(v_player_actions, v_actions[1]);
          v_actions := case when cardinality(v_actions) <= 1 then '{}'::uuid[] else v_actions[2:cardinality(v_actions)] end;
        end loop;
        for v_index in 1..v_initial_excuse_count loop
          v_player_excuses := array_append(v_player_excuses, v_excuses[1]);
          v_excuses := case when cardinality(v_excuses) <= 1 then '{}'::uuid[] else v_excuses[2:cardinality(v_excuses)] end;
        end loop;
      end if;
      update public.freeplay_hands
      set action_cards = v_player_actions, excuse_cards = v_player_excuses,
          stare_cards = case when v_player.id = v_host_player_id then v_stare_cards else '{}'::uuid[] end
      where player_id = v_player.id;
    end loop;
    update public.freeplay_decks set action_cards = v_actions, excuse_cards = v_excuses where room_id = p_room_id;

    v_state := jsonb_build_object(
      'started', true,
      'hostPlayerId', v_host_player_id,
      'phase', 'choose_first_turn',
      'currentPlayerId', null,
      'currentMasterId', null,
      'round', 1,
      'missionCardIds', '[]'::jsonb,
      'submittedPlayerIds', '[]'::jsonb,
      'votes', '{}'::jsonb,
      'nonOverlordVariant', v_settings->>'nonOverlordVariant',
      'excuseHandSize', v_initial_excuse_count
    );

  elsif v_game_mode = 'yes_master' then
    for v_player in
      select id, user_id from public.freeplay_players
      where room_id = p_room_id and left_at is null
      order by created_at, id
    loop
      v_player_actions := '{}'::uuid[];
      v_player_excuses := '{}'::uuid[];
      for v_index in 1..3 loop
        v_player_actions := array_append(v_player_actions, v_actions[1]);
        v_actions := case when cardinality(v_actions) <= 1 then '{}'::uuid[] else v_actions[2:cardinality(v_actions)] end;
      end loop;
      for v_index in 1..5 loop
        v_player_excuses := array_append(v_player_excuses, v_excuses[1]);
        v_excuses := case when cardinality(v_excuses) <= 1 then '{}'::uuid[] else v_excuses[2:cardinality(v_excuses)] end;
      end loop;
      update public.freeplay_hands
      set action_cards = v_player_actions, excuse_cards = v_player_excuses, stare_cards = '{}'::uuid[]
      where player_id = v_player.id;
    end loop;
    update public.freeplay_decks set action_cards = v_actions, excuse_cards = v_excuses where room_id = p_room_id;

    v_state := jsonb_build_object(
      'started', true,
      'hostPlayerId', v_host_player_id,
      'phase', 'master_accuse',
      'currentPlayerId', null,
      'currentMasterId', v_host_player_id,
      'round', 1,
      'missionCardIds', '[]'::jsonb,
      'submittedPlayerIds', '[]'::jsonb,
      'votes', '{}'::jsonb,
      'requiredExcuseType', null,
      'activeExcuseCardId', null,
      'activeExcuseType', null,
      'pendingChallengeCardId', null,
      'pendingChallengeMasterId', null,
      'pendingInterruptPlayerId', null,
      'pendingInterruptActionCardId', null,
      'pendingInterruptExcuseCardId', null,
      'winnerPlayerIds', '[]'::jsonb,
      'nonOverlordVariant', v_settings->>'nonOverlordVariant',
      'excuseHandSize', 5
    );

  elsif v_game_mode = 'no_overlord' then
    v_mission_candidates := v_excuses[1:3];
    v_excuses := case when cardinality(v_excuses) > 3 then v_excuses[4:cardinality(v_excuses)] else '{}'::uuid[] end;

    for v_player in
      select id, user_id from public.freeplay_players
      where room_id = p_room_id and left_at is null
      order by created_at, id
    loop
      v_player_actions := '{}'::uuid[];
      v_player_excuses := '{}'::uuid[];
      if v_player.id = v_host_player_id then
        for v_index in 1..3 loop
          v_player_excuses := array_append(v_player_excuses, v_excuses[1]);
          v_excuses := case when cardinality(v_excuses) <= 1 then '{}'::uuid[] else v_excuses[2:cardinality(v_excuses)] end;
        end loop;
      else
        for v_index in 1..2 loop
          v_player_excuses := array_append(v_player_excuses, v_excuses[1]);
          v_excuses := case when cardinality(v_excuses) <= 1 then '{}'::uuid[] else v_excuses[2:cardinality(v_excuses)] end;
        end loop;
      end if;
      update public.freeplay_hands
      set action_cards = v_player_actions, excuse_cards = v_player_excuses,
          stare_cards = case when v_player.id = v_host_player_id then v_stare_cards else '{}'::uuid[] end
      where player_id = v_player.id;
    end loop;
    update public.freeplay_decks set action_cards = v_actions, excuse_cards = v_excuses where room_id = p_room_id;

    v_state := jsonb_build_object(
      'started', true,
      'hostPlayerId', v_host_player_id,
      'phase', 'mission_choose',
      'currentPlayerId', null,
      'round', 1,
      'missionCardIds', '[]'::jsonb,
      'missionCandidates', to_jsonb(v_mission_candidates::text[]),
      'alliances', '{}'::jsonb,
      'heroIds', coalesce((
        select jsonb_agg(p.id::text order by p.created_at, p.id)
        from public.freeplay_players p
        where p.room_id = p_room_id and p.left_at is null and p.id <> v_host_player_id
      ), '[]'::jsonb),
      'deadPlayerIds', '[]'::jsonb,
      'successCounts', '{}'::jsonb,
      'lastResult', null,
      'nextPlayerId', null,
      'winnerPlayerIds', '[]'::jsonb,
      'finishedReason', null,
      'nonOverlordVariant', v_settings->>'nonOverlordVariant',
      'excuseHandSize', 2
    );

  elsif v_game_mode = 'i_am_overlord' then
    select array_agg(card_id order by random()) into v_pool
    from unnest(v_actions || v_excuses) as cards(card_id);
    v_half := cardinality(v_pool) / 2;
    v_overlord_deck := case when v_half > 0 then v_pool[1:v_half] else '{}'::uuid[] end;
    v_adversary_deck := case when v_half < cardinality(v_pool) then v_pool[v_half + 1:cardinality(v_pool)] else '{}'::uuid[] end;

    update public.freeplay_decks
    set action_cards = '{}'::uuid[], excuse_cards = '{}'::uuid[],
        overlord_deck = v_overlord_deck, adversary_deck = v_adversary_deck
    where room_id = p_room_id;

    for v_player in
      select id, user_id from public.freeplay_players
      where room_id = p_room_id and left_at is null
      order by created_at, id
    loop
      v_player_actions := '{}'::uuid[];
      v_player_excuses := '{}'::uuid[];
      if v_player.id = v_host_player_id then
        for v_index in 1..6 loop
          exit when cardinality(v_overlord_deck) = 0;
          v_card_id := v_overlord_deck[1];
          v_overlord_deck := case when cardinality(v_overlord_deck) <= 1 then '{}'::uuid[] else v_overlord_deck[2:cardinality(v_overlord_deck)] end;
          select deck_kind into v_deck_kind
          from public.freeplay_card_metadata
          where room_id = p_room_id and card_id = v_card_id;
          if v_deck_kind = 'action' then
            v_player_actions := array_append(v_player_actions, v_card_id);
          else
            v_player_excuses := array_append(v_player_excuses, v_card_id);
          end if;
        end loop;
        update public.freeplay_hands
        set action_cards = v_player_actions, excuse_cards = v_player_excuses,
            stare_cards = v_stare_cards
        where player_id = v_player.id;
      else
        for v_index in 1..2 loop
          exit when cardinality(v_adversary_deck) = 0;
          v_card_id := v_adversary_deck[1];
          v_adversary_deck := case when cardinality(v_adversary_deck) <= 1 then '{}'::uuid[] else v_adversary_deck[2:cardinality(v_adversary_deck)] end;
          select deck_kind into v_deck_kind
          from public.freeplay_card_metadata
          where room_id = p_room_id and card_id = v_card_id;
          if v_deck_kind = 'action' then
            v_player_actions := array_append(v_player_actions, v_card_id);
          else
            v_player_excuses := array_append(v_player_excuses, v_card_id);
          end if;
        end loop;
        update public.freeplay_hands
        set action_cards = v_player_actions, excuse_cards = v_player_excuses, stare_cards = '{}'::uuid[]
        where player_id = v_player.id;
      end if;
    end loop;
    update public.freeplay_decks
    set overlord_deck = v_overlord_deck, adversary_deck = v_adversary_deck
    where room_id = p_room_id;

    v_state := jsonb_build_object(
      'started', true,
      'hostPlayerId', v_host_player_id,
      'phase', 'adversary_turn',
      'currentPlayerId', to_jsonb((
        select p.id::text from public.freeplay_players p
        where p.room_id = p_room_id and p.left_at is null and p.id <> v_host_player_id
        order by p.created_at, p.id limit 1
      )),
      'round', 1,
      'overlordPlayerId', v_host_player_id,
      'adversaryIds', coalesce((
        select jsonb_agg(p.id::text order by p.created_at, p.id)
        from public.freeplay_players p
        where p.room_id = p_room_id and p.left_at is null and p.id <> v_host_player_id
      ), '[]'::jsonb),
      'obstacles', '[]'::jsonb,
      'actedAdversaryIds', '[]'::jsonb,
      'lastResult', null,
      'winnerPlayerIds', '[]'::jsonb,
      'finishedReason', null,
      'overlordDeckCount', cardinality(v_overlord_deck),
      'adversaryDeckCount', cardinality(v_adversary_deck)
    );

  else
    v_mixed_deal := 10;
    for v_player in
      select id, user_id from public.freeplay_players
      where room_id = p_room_id and left_at is null
      order by created_at, id
    loop
      v_player_actions := '{}'::uuid[];
      v_player_excuses := '{}'::uuid[];
      for v_index in 1..v_mixed_deal loop
        exit when cardinality(v_actions) = 0 and cardinality(v_excuses) = 0;
        if cardinality(v_actions) = 0 or (cardinality(v_excuses) > 0 and random() < 0.5) then
          v_player_excuses := array_append(v_player_excuses, v_excuses[1]);
          v_excuses := case when cardinality(v_excuses) <= 1 then '{}'::uuid[] else v_excuses[2:cardinality(v_excuses)] end;
        else
          v_player_actions := array_append(v_player_actions, v_actions[1]);
          v_actions := case when cardinality(v_actions) <= 1 then '{}'::uuid[] else v_actions[2:cardinality(v_actions)] end;
        end if;
      end loop;
      update public.freeplay_hands
      set action_cards = v_player_actions, excuse_cards = v_player_excuses, stare_cards = '{}'::uuid[]
      where player_id = v_player.id;
    end loop;
    update public.freeplay_decks set action_cards = v_actions, excuse_cards = v_excuses where room_id = p_room_id;

    v_state := jsonb_build_object(
      'started', true,
      'hostPlayerId', v_host_player_id,
      'phase', 'story_selection',
      'currentPlayerId', null,
      'currentMasterId', null,
      'round', 1,
      'missionCardIds', '[]'::jsonb,
      'submittedPlayerIds', '[]'::jsonb,
      'votes', '{}'::jsonb,
      'nonOverlordVariant', v_settings->>'nonOverlordVariant',
      'excuseHandSize', v_initial_excuse_count
    );
  end if;

  update public.freeplay_rooms
  set game_state = v_state, version = version + 1
  where id = p_room_id;
end;
$$;

revoke all on function public.freeplay_start_guided_game(uuid) from public, anon;
grant execute on function public.freeplay_start_guided_game(uuid) to authenticated;

create or replace function public.freeplay_no_overlord_action(
  p_room_id uuid,
  p_action text,
  p_target_player_id uuid default null,
  p_card_id uuid default null,
  p_excuse_card_id uuid default null,
  p_chosen_type text default null,
  p_second_card_id uuid default null
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_player_id uuid;
  v_host_id uuid;
  v_state jsonb;
  v_phase text;
  v_dead uuid[] := '{}'::uuid[];
  v_alliances jsonb := '{}'::jsonb;
  v_hero_ids uuid[];
  v_living_heroes uuid[];
  v_next uuid;
  v_card_id uuid;
  v_deck_kind text;
  v_has_skulls boolean;
  v_excuses uuid[];
  v_stares uuid[];
  v_watch_count integer;
  v_success_counts jsonb := '{}'::jsonb;
  v_all_success boolean;
  v_all_dead boolean;
  v_winners uuid[] := '{}'::uuid[];
  v_reason text;
  v_success boolean;
begin
  if auth.uid() is null then raise exception 'Connecte-toi pour jouer.'; end if;

  select game_state into v_state
  from public.freeplay_rooms
  where id = p_room_id and game_mode = 'no_overlord'
  for update;
  if not found then raise exception 'Cette salle n’est pas en mode Non, Seigneur des Ténèbres.'; end if;
  if v_state->>'phase' = 'finished' then raise exception 'Cette partie est terminée.'; end if;

  select id into v_player_id
  from public.freeplay_players
  where room_id = p_room_id and user_id = auth.uid() and left_at is null;
  if v_player_id is null then raise exception 'Tu ne fais pas partie de cette salle.'; end if;

  select id into v_host_id
  from public.freeplay_players
  where room_id = p_room_id and is_overlord and left_at is null;

  v_phase := v_state->>'phase';
  v_dead := coalesce(
    array(select (x)::uuid from jsonb_array_elements_text(v_state->'deadPlayerIds') as x),
    '{}'::uuid[]
  );
  v_success_counts := coalesce(v_state->'successCounts', '{}'::jsonb);
  v_alliances := coalesce(v_state->'alliances', '{}'::jsonb);

  perform set_config('osdt.guided_action', 'on', true);

  if p_action = 'choose_mission' then
    if v_phase <> 'mission_choose' then raise exception 'La mission n’est pas en cours de choix.'; end if;
    if not exists (
      select 1 from jsonb_array_elements_text(v_state->'missionCandidates') as candidate(id)
      where candidate.id::uuid = p_card_id
    ) then
      raise exception 'Cette carte ne fait pas partie des missions possibles.';
    end if;
    v_state := jsonb_set(
      jsonb_set(v_state, '{missionCardIds}', jsonb_build_array(p_card_id::text)),
      '{missionCandidates}', '[]'::jsonb
    );
    v_state := jsonb_set(v_state, '{phase}', '"alliances"');
    update public.freeplay_rooms set game_state = v_state, version = version + 1 where id = p_room_id;

  elsif p_action = 'choose_alliance' then
    if v_phase <> 'alliances' then raise exception 'Les alliances ne sont pas en cours de choix.'; end if;
    if v_player_id = v_host_id then raise exception 'Le Maître du jeu ne choisit pas d’allié.'; end if;
    if p_card_id is null or p_second_card_id is null or p_card_id = p_second_card_id then
      raise exception 'Choisis un allié et un ennemi différents.';
    end if;
    if not exists (
      select 1 from public.freeplay_card_metadata
      where room_id = p_room_id and card_id = p_card_id
    ) or not exists (
      select 1 from public.freeplay_card_metadata
      where room_id = p_room_id and card_id = p_second_card_id
    ) then
      raise exception 'Une carte ne fait pas partie du catalogue de cette salle.';
    end if;
    if exists (
      select 1
      from jsonb_each(v_alliances) as entry(player_id, alliance)
      where entry.player_id <> v_player_id::text
        and (entry.alliance->>'allyCardId' = p_card_id::text
          or entry.alliance->>'enemyCardId' = p_second_card_id::text)
    ) then
      raise exception 'Cette carte est déjà utilisée par un autre joueur.';
    end if;
    v_alliances := jsonb_set(
      v_alliances,
      array[v_player_id::text],
      jsonb_build_object('allyCardId', p_card_id::text, 'enemyCardId', p_second_card_id::text)
    );
    v_state := jsonb_set(v_state, '{alliances}', v_alliances);

    select coalesce(array_agg(p.id order by p.created_at, p.id), '{}'::uuid[])
    into v_hero_ids
    from public.freeplay_players p
    where p.room_id = p_room_id and p.left_at is null and p.id <> v_host_id
      and not (p.id = any(v_dead));

    if cardinality(v_hero_ids) > 0 then
      select not exists (
        select 1
        from unnest(v_hero_ids) as hero_id
        where coalesce(v_alliances -> hero_id::text ->> 'allyCardId', '') = ''
           or coalesce(v_alliances -> hero_id::text ->> 'enemyCardId', '') = ''
      ) into v_all_success;
      if v_all_success then
        v_state := jsonb_set(v_state, '{phase}', '"adventure"');
        v_state := jsonb_set(v_state, '{currentPlayerId}', to_jsonb(v_hero_ids[1]::text));
        v_state := jsonb_set(v_state, '{nextPlayerId}', 'null'::jsonb);
        v_state := jsonb_set(v_state, '{lastResult}', 'null'::jsonb);
      end if;
    end if;
    update public.freeplay_rooms set game_state = v_state, version = version + 1 where id = p_room_id;

  elsif p_action in ('hero_play_excuse', 'hero_use_ally', 'hero_pass') then
    if v_phase <> 'adventure' then raise exception 'Les actions ne sont pas disponibles pendant cette phase.'; end if;
    if v_player_id = v_host_id then raise exception 'Seul un gobelin peut agir pendant son tour.'; end if;
    if v_player_id = any(v_dead) then raise exception 'Ce gobelin est mort.'; end if;
    if v_state->>'currentPlayerId' <> v_player_id::text then raise exception 'Ce n’est pas ton tour.'; end if;

    v_success := false;

    if p_action = 'hero_pass' then
      v_next := public.freeplay_no_next_player(p_room_id, v_player_id, v_dead);
      v_state := jsonb_set(
        jsonb_set(v_state, '{phase}', '"resolution"'),
        '{lastResult}', jsonb_build_object('playerId', v_player_id::text, 'skipped', true)
      );
      v_state := jsonb_set(v_state, '{nextPlayerId}', to_jsonb(v_next::text));
      update public.freeplay_rooms set game_state = v_state, version = version + 1 where id = p_room_id;
      return;
    end if;

    if p_action = 'hero_use_ally' then
      if not (v_alliances ? v_player_id::text) then
        raise exception 'Tu n’as pas d’allié.';
      end if;
      v_card_id := (v_alliances -> v_player_id::text ->> 'allyCardId')::uuid;
      if v_card_id is null then raise exception 'Ton allié a déjà été utilisé.'; end if;
      select deck_kind into v_deck_kind
      from public.freeplay_card_metadata
      where room_id = p_room_id and card_id = v_card_id;
      if v_deck_kind is null then raise exception 'Métadonnées de carte introuvables pour cette salle.'; end if;
      v_alliances := jsonb_set(
        v_alliances,
        array[v_player_id::text],
        jsonb_build_object('enemyCardId', v_alliances -> v_player_id::text ->> 'enemyCardId')
      );
      v_state := jsonb_set(v_state, '{alliances}', v_alliances);
      insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
      values (p_room_id, v_player_id, v_card_id, v_deck_kind);

      select excuse_cards into v_excuses
      from public.freeplay_hands where player_id = v_player_id for update;
      while cardinality(v_excuses) < 2 loop
        v_card_id := public.freeplay_yes_draw_card(p_room_id, 'excuse');
        if v_card_id is null then exit; end if;
        v_excuses := array_append(v_excuses, v_card_id);
      end loop;
      update public.freeplay_hands set excuse_cards = v_excuses where player_id = v_player_id;

      v_success := true;
    else
      select excuse_cards into v_excuses
      from public.freeplay_hands where player_id = v_player_id for update;
      if p_card_id is null or not (p_card_id = any(v_excuses)) then
        raise exception 'Choisis une carte Excuse de ta main.';
      end if;
      v_excuses := array_remove(v_excuses, p_card_id);
      update public.freeplay_hands set excuse_cards = v_excuses where player_id = v_player_id;
      insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
      values (p_room_id, v_player_id, p_card_id, 'excuse');

      v_card_id := public.freeplay_yes_draw_card(p_room_id, 'action');
      if v_card_id is null then raise exception 'La pioche d’actions est vide.'; end if;
      select deck_kind, has_skulls into v_deck_kind, v_has_skulls
      from public.freeplay_card_metadata
      where room_id = p_room_id and card_id = v_card_id;
      if v_deck_kind is null then raise exception 'Métadonnées de carte introuvables pour cette salle.'; end if;
      insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
      values (p_room_id, v_player_id, v_card_id, v_deck_kind);

      if v_has_skulls then
        select stare_cards into v_stares
        from public.freeplay_hands where player_id = v_host_id for update;
        if cardinality(v_stares) > 0 then
          v_card_id := v_stares[1];
          update public.freeplay_hands
          set stare_cards = array_remove(stare_cards, v_card_id)
          where player_id = v_host_id;
          insert into public.freeplay_played_cards
            (room_id, player_id, card_id, deck_kind, target_player_id)
          values (p_room_id, v_host_id, v_card_id, 'stare', v_player_id);
        end if;
        update public.freeplay_players
        set watch_count = watch_count + 1
        where id = v_player_id
        returning watch_count into v_watch_count;
        if v_watch_count >= 3 then
          v_dead := v_dead || v_player_id;
        end if;
      else
        v_success := true;
      end if;
    end if;

    if v_success then
      v_success_counts := jsonb_set(
        v_success_counts,
        array[v_player_id::text],
        to_jsonb(coalesce((v_success_counts ->> v_player_id::text)::integer, 0) + 1)
      );
    end if;
    v_state := jsonb_set(v_state, '{successCounts}', v_success_counts);
    v_state := jsonb_set(v_state, '{deadPlayerIds}', to_jsonb(array(select x::text from unnest(v_dead) as x)));

    select coalesce(array_agg(p.id order by p.created_at, p.id), '{}'::uuid[])
    into v_living_heroes
    from public.freeplay_players p
    where p.room_id = p_room_id and p.left_at is null and p.id <> v_host_id
      and not (p.id = any(v_dead));

    v_all_dead := cardinality(v_living_heroes) = 0;
    select coalesce(bool_and(
      coalesce((v_success_counts -> hero_id::text)::integer, 0) >= 1
    ), false)
    into v_all_success
    from unnest(v_living_heroes) as hero_id;
    v_all_success := cardinality(v_living_heroes) > 0 and v_all_success;

    if v_all_dead then
      v_reason := 'overlord';
      v_state := jsonb_set(
        jsonb_set(v_state, '{phase}', '"finished"'),
        '{winnerPlayerIds}', to_jsonb(v_winners)
      );
      v_state := jsonb_set(v_state, '{finishedReason}', to_jsonb(v_reason));
      v_state := jsonb_set(v_state, '{nextPlayerId}', 'null'::jsonb);
    elsif v_state->>'nonOverlordVariant' = 'short' and v_all_success then
      select coalesce(array_agg(p.id order by p.created_at, p.id), '{}'::uuid[])
      into v_winners
      from public.freeplay_players p
      where p.room_id = p_room_id and p.left_at is null and p.id <> v_host_id
        and not (p.id = any(v_dead));
      v_reason := 'mission';
      v_state := jsonb_set(
        jsonb_set(v_state, '{phase}', '"finished"'),
        '{winnerPlayerIds}', to_jsonb(v_winners)
      );
      v_state := jsonb_set(v_state, '{finishedReason}', to_jsonb(v_reason));
      v_state := jsonb_set(v_state, '{nextPlayerId}', 'null'::jsonb);
    else
      v_next := public.freeplay_no_next_player(p_room_id, v_player_id, v_dead);
      v_state := jsonb_set(
        jsonb_set(v_state, '{phase}', '"resolution"'),
        '{lastResult}', jsonb_build_object(
          'playerId', v_player_id::text,
          'cardId', p_card_id::text,
          'success', v_success
        )
      );
      v_state := jsonb_set(v_state, '{nextPlayerId}', to_jsonb(v_next::text));
    end if;

    update public.freeplay_rooms set game_state = v_state, version = version + 1 where id = p_room_id;

  elsif p_action in ('gm_play_trap', 'gm_play_enemy', 'gm_refill', 'gm_stare', 'gm_pass') then
    if v_phase <> 'adventure' then raise exception 'Les actions du Maître ne sont pas disponibles.'; end if;
    if v_player_id <> v_host_id then raise exception 'Seul le Maître du jeu peut agir.'; end if;
    if v_state->>'currentPlayerId' <> v_host_id::text then raise exception 'Ce n’est pas le tour du Maître.'; end if;

    if p_action = 'gm_play_trap' then
      select excuse_cards into v_excuses
      from public.freeplay_hands where player_id = v_host_id for update;
      if p_card_id is null or not (p_card_id = any(v_excuses)) then
        raise exception 'Choisis une carte Excuse de ta main.';
      end if;
      v_excuses := array_remove(v_excuses, p_card_id);
      update public.freeplay_hands set excuse_cards = v_excuses where player_id = v_host_id;
      insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
      values (p_room_id, v_host_id, p_card_id, 'excuse');

    elsif p_action = 'gm_play_enemy' then
      if p_target_player_id is null or p_target_player_id = v_host_id then
        raise exception 'Choisis un gobelin ciblé.';
      end if;
      if not (v_alliances ? p_target_player_id::text) then
        raise exception 'Ce gobelin n’a pas d’alliance.';
      end if;
      v_card_id := (v_alliances -> p_target_player_id::text ->> 'enemyCardId')::uuid;
      if v_card_id is null then raise exception 'Ce gobelin n’a plus d’ennemi à poser.'; end if;
      select deck_kind into v_deck_kind
      from public.freeplay_card_metadata
      where room_id = p_room_id and card_id = v_card_id;
      if v_deck_kind is null then raise exception 'Métadonnées de carte introuvables pour cette salle.'; end if;
      v_alliances := jsonb_set(
        v_alliances,
        array[p_target_player_id::text],
        jsonb_build_object('allyCardId', v_alliances -> p_target_player_id::text ->> 'allyCardId')
      );
      v_state := jsonb_set(v_state, '{alliances}', v_alliances);
      insert into public.freeplay_played_cards
        (room_id, player_id, card_id, deck_kind, target_player_id)
      values (p_room_id, v_host_id, v_card_id, v_deck_kind, p_target_player_id);

    elsif p_action = 'gm_refill' then
      select excuse_cards into v_excuses
      from public.freeplay_hands where player_id = v_host_id for update;
      v_excuses := '{}'::uuid[];
      for v_index in 1..3 loop
        v_card_id := public.freeplay_yes_draw_card(p_room_id, 'excuse');
        if v_card_id is null then exit; end if;
        v_excuses := array_append(v_excuses, v_card_id);
      end loop;
      update public.freeplay_hands set excuse_cards = v_excuses where player_id = v_host_id;

    elsif p_action = 'gm_stare' then
      if p_target_player_id is null or p_target_player_id = v_host_id then
        raise exception 'Choisis un gobelin ciblé.';
      end if;
      select stare_cards into v_stares
      from public.freeplay_hands where player_id = v_host_id for update;
      if cardinality(v_stares) = 0 then raise exception 'Tu n’as plus de Regard qui tue.'; end if;
      v_card_id := v_stares[1];
      update public.freeplay_hands
      set stare_cards = array_remove(stare_cards, v_card_id)
      where player_id = v_host_id;
      insert into public.freeplay_played_cards
        (room_id, player_id, card_id, deck_kind, target_player_id)
      values (p_room_id, v_host_id, v_card_id, 'stare', p_target_player_id);
      update public.freeplay_players
      set watch_count = watch_count + 1
      where id = p_target_player_id
      returning watch_count into v_watch_count;
      if v_watch_count >= 3 then
        v_dead := v_dead || p_target_player_id;
      end if;

    else
      -- gm_pass : aucune carte jouée
    end if;

    v_state := jsonb_set(v_state, '{deadPlayerIds}', to_jsonb(array(select x::text from unnest(v_dead) as x)));

    select coalesce(array_agg(p.id order by p.created_at, p.id), '{}'::uuid[])
    into v_living_heroes
    from public.freeplay_players p
    where p.room_id = p_room_id and p.left_at is null and p.id <> v_host_id
      and not (p.id = any(v_dead));

    if cardinality(v_living_heroes) = 0 then
      v_reason := 'overlord';
      v_state := jsonb_set(
        jsonb_set(v_state, '{phase}', '"finished"'),
        '{winnerPlayerIds}', to_jsonb(v_winners)
      );
      v_state := jsonb_set(v_state, '{finishedReason}', to_jsonb(v_reason));
      v_state := jsonb_set(v_state, '{nextPlayerId}', 'null'::jsonb);
    else
      v_next := public.freeplay_no_first_hero(p_room_id, v_dead);
      v_state := jsonb_set(
        jsonb_set(v_state, '{phase}', '"resolution"'),
        '{lastResult}', jsonb_build_object('playerId', v_host_id::text, 'gmAction', true)
      );
      v_state := jsonb_set(v_state, '{nextPlayerId}', to_jsonb(v_next::text));
      v_state := jsonb_set(v_state, '{round}', to_jsonb((v_state->>'round')::integer + 1));
    end if;

    update public.freeplay_rooms set game_state = v_state, version = version + 1 where id = p_room_id;

  elsif p_action = 'resolution_continue' then
    if v_phase <> 'resolution' then raise exception 'La résolution n’est pas terminée.'; end if;
    if v_player_id <> (v_state->>'currentPlayerId')::uuid
      and v_player_id <> (v_state->>'nextPlayerId')::uuid then
      raise exception 'Tu ne peux pas continuer cette résolution.';
    end if;
    v_next := (v_state->>'nextPlayerId')::uuid;
    if v_next is null then
      v_state := jsonb_set(v_state, '{phase}', '"finished"');
    else
      v_state := jsonb_set(
        jsonb_set(v_state, '{phase}', '"adventure"'),
        '{currentPlayerId}', to_jsonb(v_next::text)
      );
    end if;
    v_state := jsonb_set(v_state, '{lastResult}', 'null'::jsonb);
    v_state := jsonb_set(v_state, '{nextPlayerId}', 'null'::jsonb);
    update public.freeplay_rooms set game_state = v_state, version = version + 1 where id = p_room_id;

  else
    raise exception 'Action inconnue pour ce mode.';
  end if;
end;
$$;

revoke all on function public.freeplay_no_overlord_action(uuid, text, uuid, uuid, uuid, text, uuid) from public, anon;
grant execute on function public.freeplay_no_overlord_action(uuid, text, uuid, uuid, uuid, text, uuid) to authenticated;

create or replace function public.freeplay_i_am_overlord_action(
  p_room_id uuid,
  p_action text,
  p_target_player_id uuid default null,
  p_card_id uuid default null,
  p_excuse_card_id uuid default null,
  p_chosen_type text default null,
  p_second_card_id uuid default null
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_player_id uuid;
  v_overlord_id uuid;
  v_state jsonb;
  v_phase text;
  v_adversary_ids uuid[];
  v_acted uuid[];
  v_obstacles jsonb;
  v_obstacle jsonb;
  v_card_id uuid;
  v_deck_kind text;
  v_excuses uuid[];
  v_actions uuid[];
  v_stares uuid[];
  v_source_player uuid;
  v_source_cards uuid[];
  v_all_cards uuid[];
  v_pool uuid[];
  v_half integer;
  v_overlord_deck uuid[];
  v_adversary_deck uuid[];
  v_overlord_remaining integer;
  v_adversary_remaining integer;
  v_overlord_deck_count integer;
  v_adversary_deck_count integer;
  v_winners uuid[] := '{}'::uuid[];
  v_reason text;
  v_level integer;
  v_index integer;
  v_index2 integer;
  v_next uuid;
begin
  if auth.uid() is null then raise exception 'Connecte-toi pour jouer.'; end if;

  select game_state into v_state
  from public.freeplay_rooms
  where id = p_room_id and game_mode = 'i_am_overlord'
  for update;
  if not found then raise exception 'Cette salle n’est pas en mode Je suis Seigneur des Ténèbres.'; end if;
  if v_state->>'phase' = 'finished' then raise exception 'Cette partie est terminée.'; end if;

  select id into v_player_id
  from public.freeplay_players
  where room_id = p_room_id and user_id = auth.uid() and left_at is null;
  if v_player_id is null then raise exception 'Tu ne fais pas partie de cette salle.'; end if;

  select id into v_overlord_id
  from public.freeplay_players
  where room_id = p_room_id and is_overlord and left_at is null;

  v_phase := v_state->>'phase';
  v_adversary_ids := coalesce(
    array(select (x)::uuid from jsonb_array_elements_text(v_state->'adversaryIds') as x),
    '{}'::uuid[]
  );
  v_acted := coalesce(
    array(select (x)::uuid from jsonb_array_elements_text(v_state->'actedAdversaryIds') as x),
    '{}'::uuid[]
  );
  v_obstacles := coalesce(v_state->'obstacles', '[]'::jsonb);

  perform set_config('osdt.guided_action', 'on', true);

  if p_action = 'adversary_create_obstacle' then
    if v_phase <> 'adversary_turn' then raise exception 'Ce n’est pas l’heure de créer un obstacle.'; end if;
    if v_player_id = v_overlord_id or v_player_id <> (v_state->>'currentPlayerId')::uuid then
      raise exception 'Ce n’est pas ton tour de créer un obstacle.';
    end if;
    select excuse_cards into v_excuses
    from public.freeplay_hands where player_id = v_player_id for update;
    if p_card_id is null or not (p_card_id = any(v_excuses)) then
      raise exception 'Choisis une carte Excuse de ta main.';
    end if;
    v_excuses := array_remove(v_excuses, p_card_id);
    update public.freeplay_hands set excuse_cards = v_excuses where player_id = v_player_id;
    insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
    values (p_room_id, v_player_id, p_card_id, 'excuse');

    v_obstacles := v_obstacles || jsonb_build_object(
      'playerId', v_player_id::text,
      'cardId', p_card_id::text,
      'kind', 'excuse'
    );
    v_state := jsonb_set(v_state, '{obstacles}', v_obstacles);
    v_acted := v_acted || v_player_id;
    v_state := jsonb_set(v_state, '{actedAdversaryIds}', to_jsonb(array(
      select x::text
      from unnest(v_acted) as x
      order by x
    )));
    if v_acted @> v_adversary_ids and cardinality(v_adversary_ids) > 0 then
      v_state := jsonb_set(v_state, '{phase}', '"overlord_turn"');
      v_state := jsonb_set(v_state, '{currentPlayerId}', to_jsonb(v_overlord_id::text));
    else
      select x into v_next
      from unnest(v_adversary_ids) as x
      where not (x = any(v_acted))
      order by x
      limit 1;
      v_state := jsonb_set(v_state, '{currentPlayerId}', to_jsonb(v_next::text));
    end if;
    v_state := jsonb_set(v_state, '{lastResult}', 'null'::jsonb);
    update public.freeplay_rooms set game_state = v_state, version = version + 1 where id = p_room_id;

  elsif p_action = 'adversary_pass' then
    if v_phase <> 'adversary_turn' then raise exception 'Ce n’est pas l’heure de passer.'; end if;
    if v_player_id = v_overlord_id or v_player_id <> (v_state->>'currentPlayerId')::uuid then
      raise exception 'Ce n’est pas ton tour de passer.';
    end if;
    v_acted := v_acted || v_player_id;
    v_state := jsonb_set(v_state, '{actedAdversaryIds}', to_jsonb(array(
      select x::text
      from unnest(v_acted) as x
      order by x
    )));
    v_state := jsonb_set(v_state, '{lastResult}', jsonb_build_object(
      'playerId', v_player_id::text,
      'skipped', true
    ));

    if v_acted @> v_adversary_ids and cardinality(v_adversary_ids) > 0 then
      if jsonb_array_length(v_obstacles) > 0 then
        v_state := jsonb_set(v_state, '{phase}', '"overlord_turn"');
        v_state := jsonb_set(v_state, '{currentPlayerId}', to_jsonb(v_overlord_id::text));
      else
        v_state := jsonb_set(v_state, '{round}', to_jsonb((v_state->>'round')::integer + 1));
        v_state := jsonb_set(v_state, '{actedAdversaryIds}', '[]'::jsonb);
        v_state := jsonb_set(v_state, '{currentPlayerId}', to_jsonb(v_adversary_ids[1]::text));
        v_state := jsonb_set(v_state, '{phase}', '"adversary_turn"');
      end if;
    else
      select x into v_next
      from unnest(v_adversary_ids) as x
      where not (x = any(v_acted))
      order by x
      limit 1;
      v_state := jsonb_set(v_state, '{currentPlayerId}', to_jsonb(v_next::text));
      v_state := jsonb_set(v_state, '{phase}', '"adversary_turn"');
    end if;
    update public.freeplay_rooms set game_state = v_state, version = version + 1 where id = p_room_id;

  elsif p_action in ('overlord_resolve', 'overlord_recover', 'overlord_interrupt') then
    if v_phase <> 'overlord_turn' then raise exception 'Ce n’est pas au tour du Seigneur.'; end if;
    if v_player_id <> v_overlord_id then raise exception 'Seul le Seigneur peut agir.'; end if;
    if jsonb_array_length(v_obstacles) = 0 then raise exception 'Il n’y a aucun obstacle à résoudre.'; end if;

    if p_action = 'overlord_resolve' then
      select action_cards, excuse_cards into v_actions, v_excuses
      from public.freeplay_hands where player_id = v_overlord_id for update;
      if p_card_id is null or not (p_card_id = any(v_excuses)) then
        raise exception 'Choisis une carte Excuse de ta main.';
      end if;
      v_excuses := array_remove(v_excuses, p_card_id);
      update public.freeplay_hands set excuse_cards = v_excuses where player_id = v_overlord_id;
      insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
      values (p_room_id, v_overlord_id, p_card_id, 'excuse');

    elsif p_action = 'overlord_recover' then
      select action_cards, excuse_cards into v_actions, v_excuses
      from public.freeplay_hands where player_id = v_overlord_id for update;
      if p_card_id is null or not (p_card_id = any(v_actions)) then
        raise exception 'Choisis une carte Action de ta main.';
      end if;
      select effect into v_deck_kind
      from public.freeplay_card_metadata
      where room_id = p_room_id and card_id = p_card_id and effect in ('doigt', 'main-doigt');
      if v_deck_kind is null then raise exception 'Cette carte ne permet pas de récupérer un obstacle.'; end if;
      v_actions := array_remove(v_actions, p_card_id);
      update public.freeplay_hands set action_cards = v_actions where player_id = v_overlord_id;
      insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
      values (p_room_id, v_overlord_id, p_card_id, 'action');

      v_obstacle := v_obstacles -> 0;
      v_card_id := (v_obstacle->>'cardId')::uuid;
      select deck_kind into v_deck_kind
      from public.freeplay_card_metadata
      where room_id = p_room_id and card_id = v_card_id;
      if v_deck_kind is null then raise exception 'Métadonnées de carte introuvables pour cette salle.'; end if;
      select action_cards, excuse_cards into v_actions, v_excuses
      from public.freeplay_hands where player_id = v_overlord_id for update;
      if v_deck_kind = 'action' then
        v_actions := array_append(v_actions, v_card_id);
      else
        v_excuses := array_append(v_excuses, v_card_id);
      end if;
      update public.freeplay_hands
      set action_cards = v_actions, excuse_cards = v_excuses
      where player_id = v_overlord_id;

    else
      select action_cards, excuse_cards into v_actions, v_excuses
      from public.freeplay_hands where player_id = v_overlord_id for update;
      if p_card_id is null or not (p_card_id = any(v_actions)) then
        raise exception 'Choisis une carte Interruption de ta main.';
      end if;
      if p_excuse_card_id is null or not (p_excuse_card_id = any(v_excuses)) then
        raise exception 'Choisis une carte Excuse pour accompagner l’interruption.';
      end if;
      select effect into v_deck_kind
      from public.freeplay_card_metadata
      where room_id = p_room_id and card_id = p_card_id and effect in ('main', 'main-doigt');
      if v_deck_kind is null then raise exception 'Cette carte ne permet pas d’interrompre.'; end if;
      v_actions := array_remove(v_actions, p_card_id);
      v_excuses := array_remove(v_excuses, p_excuse_card_id);
      update public.freeplay_hands
      set action_cards = v_actions, excuse_cards = v_excuses
      where player_id = v_overlord_id;
      insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
      values (p_room_id, v_overlord_id, p_card_id, 'action');
      insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
      values (p_room_id, v_overlord_id, p_excuse_card_id, 'excuse');
    end if;

    v_obstacles := v_obstacles - 0;
    v_state := jsonb_set(v_state, '{obstacles}', v_obstacles);
    v_state := jsonb_set(v_state, '{lastResult}', jsonb_build_object(
      'playerId', v_overlord_id::text,
      'cardId', p_card_id::text,
      'resolved', true
    ));

    if jsonb_array_length(v_obstacles) = 0 then
      if v_acted @> v_adversary_ids and cardinality(v_adversary_ids) > 0 then
        v_state := jsonb_set(v_state, '{round}', to_jsonb((v_state->>'round')::integer + 1));
        v_state := jsonb_set(v_state, '{actedAdversaryIds}', '[]'::jsonb);
        v_state := jsonb_set(v_state, '{currentPlayerId}', to_jsonb(v_adversary_ids[1]::text));
      else
        select x into v_next
        from unnest(v_adversary_ids) as x
        where not (x = any(v_acted))
        order by x
        limit 1;
        v_state := jsonb_set(v_state, '{currentPlayerId}', to_jsonb(v_next::text));
      end if;
      v_state := jsonb_set(v_state, '{phase}', '"adversary_turn"');
    end if;

  elsif p_action = 'overlord_resurrect' then
    if v_phase <> 'overlord_turn' then raise exception 'Ce n’est pas au tour du Seigneur.'; end if;
    if v_player_id <> v_overlord_id then raise exception 'Seul le Seigneur peut utiliser un Regard qui tue.'; end if;
    select stare_cards into v_stares
    from public.freeplay_hands where player_id = v_overlord_id for update;
    if p_card_id is null or not (p_card_id = any(v_stares)) then
      raise exception 'Choisis un Regard qui tue de ta main.';
    end if;
    v_level := case p_card_id
      when '90000000-0000-4000-8000-000000000102'::uuid then 1
      when '90000000-0000-4000-8000-000000000103'::uuid then 2
      when '90000000-0000-4000-8000-000000000104'::uuid then 3
      else 0
    end;
    if v_level = 0 then raise exception 'Carte de Regard inconnue.'; end if;
    update public.freeplay_hands
    set stare_cards = array_remove(stare_cards, p_card_id)
    where player_id = v_overlord_id;

    for v_index in 1..v_level loop
      select h.player_id, h.excuse_cards into v_source_player, v_excuses
      from public.freeplay_hands h
      join public.freeplay_players p on p.id = h.player_id
      where p.room_id = p_room_id and p.id <> v_overlord_id and p.left_at is null
        and cardinality(h.excuse_cards) > 0
      order by random()
      limit 1;
      if not found then exit; end if;

      select card_id into v_card_id
      from unnest(v_excuses) as card_id
      order by random()
      limit 1;
      if v_card_id is null then exit; end if;

      v_excuses := array_remove(v_excuses, v_card_id);
      update public.freeplay_hands
      set excuse_cards = v_excuses
      where player_id = v_source_player;

      select action_cards, excuse_cards into v_actions, v_excuses
      from public.freeplay_hands where player_id = v_overlord_id for update;
      v_excuses := array_append(v_excuses, v_card_id);
      update public.freeplay_hands
      set action_cards = v_actions, excuse_cards = v_excuses
      where player_id = v_overlord_id;
    end loop;

    v_state := jsonb_set(v_state, '{lastResult}', jsonb_build_object(
      'playerId', v_overlord_id::text,
      'cardId', p_card_id::text,
      'resurrected', v_level
    ));

  elsif p_action = 'overlord_swap' then
    if v_phase <> 'overlord_turn' then raise exception 'Ce n’est pas au tour du Seigneur.'; end if;
    if v_player_id <> v_overlord_id then raise exception 'Seul le Seigneur peut échanger les cartes.'; end if;
    select action_cards, excuse_cards into v_actions, v_excuses
    from public.freeplay_hands where player_id = v_overlord_id for update;
    if p_card_id is null or not (p_card_id = any(v_actions)) then
      raise exception 'Choisis une carte Action de ta main.';
    end if;
    select effect into v_deck_kind
    from public.freeplay_card_metadata
    where room_id = p_room_id and card_id = p_card_id and effect = 'pouce';
    if v_deck_kind is null then raise exception 'Cette carte ne permet pas d’échanger les camps.'; end if;
    v_actions := array_remove(v_actions, p_card_id);
    update public.freeplay_hands set action_cards = v_actions where player_id = v_overlord_id;
    insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
    values (p_room_id, v_overlord_id, p_card_id, 'action');

    select array_agg(card_id order by random()) into v_all_cards
    from (
      select unnest(h.action_cards) as card_id
      from public.freeplay_hands h
      join public.freeplay_players p on p.id = h.player_id
      where p.room_id = p_room_id and p.left_at is null
      union all
      select unnest(h.excuse_cards) as card_id
      from public.freeplay_hands h
      join public.freeplay_players p on p.id = h.player_id
      where p.room_id = p_room_id and p.left_at is null
      union all
      select unnest(d.overlord_deck) as card_id
      from public.freeplay_decks d
      where d.room_id = p_room_id
      union all
      select unnest(d.adversary_deck) as card_id
      from public.freeplay_decks d
      where d.room_id = p_room_id
    ) all_cards;

    update public.freeplay_hands
    set action_cards = '{}'::uuid[], excuse_cards = '{}'::uuid[]
    where player_id in (
      select p.id from public.freeplay_players p
      where p.room_id = p_room_id and p.left_at is null
    );

    v_actions := '{}'::uuid[];
    v_excuses := '{}'::uuid[];
    for v_index in 1..6 loop
      exit when cardinality(v_all_cards) = 0;
      v_card_id := v_all_cards[1];
      v_all_cards := case when cardinality(v_all_cards) <= 1 then '{}'::uuid[] else v_all_cards[2:cardinality(v_all_cards)] end;
      select deck_kind into v_deck_kind
      from public.freeplay_card_metadata
      where room_id = p_room_id and card_id = v_card_id;
      if v_deck_kind = 'action' then
        v_actions := array_append(v_actions, v_card_id);
      else
        v_excuses := array_append(v_excuses, v_card_id);
      end if;
    end loop;
    update public.freeplay_hands
    set action_cards = v_actions, excuse_cards = v_excuses
    where player_id = v_overlord_id;

    for v_index in 1..cardinality(v_adversary_ids) loop
      v_actions := '{}'::uuid[];
      v_excuses := '{}'::uuid[];
      for v_index2 in 1..2 loop
        exit when cardinality(v_all_cards) = 0;
        v_card_id := v_all_cards[1];
        v_all_cards := case when cardinality(v_all_cards) <= 1 then '{}'::uuid[] else v_all_cards[2:cardinality(v_all_cards)] end;
        select deck_kind into v_deck_kind
        from public.freeplay_card_metadata
        where room_id = p_room_id and card_id = v_card_id;
        if v_deck_kind = 'action' then
          v_actions := array_append(v_actions, v_card_id);
        else
          v_excuses := array_append(v_excuses, v_card_id);
        end if;
      end loop;
      update public.freeplay_hands
      set action_cards = v_actions, excuse_cards = v_excuses
      where player_id = v_adversary_ids[v_index];
    end loop;

    v_overlord_deck := case when cardinality(v_all_cards) > 0 then v_all_cards[1:least(6, cardinality(v_all_cards))] else '{}'::uuid[] end;
    v_adversary_deck := case when cardinality(v_all_cards) > 6 then v_all_cards[7:cardinality(v_all_cards)] else '{}'::uuid[] end;
    update public.freeplay_decks
    set overlord_deck = v_overlord_deck, adversary_deck = v_adversary_deck
    where room_id = p_room_id;

    v_state := jsonb_set(v_state, '{lastResult}', jsonb_build_object(
      'playerId', v_overlord_id::text,
      'cardId', p_card_id::text,
      'swapped', true
    ));

  elsif p_action = 'overlord_snoop' then
    if v_phase <> 'overlord_turn' then raise exception 'Ce n’est pas au tour du Seigneur.'; end if;
    if v_player_id <> v_overlord_id then raise exception 'Seul le Seigneur peut jouer une carte adverse.'; end if;
    select h.player_id, u.card_id into v_source_player, v_card_id
    from public.freeplay_hands h
    join public.freeplay_players p on p.id = h.player_id
    cross join lateral unnest(h.action_cards) as u(card_id)
    where p.room_id = p_room_id and p.id <> v_overlord_id and p.left_at is null
    order by random()
    limit 1;
    if not found then raise exception 'Aucune carte Action adverse à jouer.'; end if;
    update public.freeplay_hands
    set action_cards = array_remove(action_cards, v_card_id)
    where player_id = v_source_player;
    insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
    values (p_room_id, v_overlord_id, v_card_id, 'action');
    v_state := jsonb_set(v_state, '{lastResult}', jsonb_build_object(
      'playerId', v_overlord_id::text,
      'cardId', v_card_id::text,
      'snooped', true
    ));

  elsif p_action = 'overlord_pass' then
    if v_phase <> 'overlord_turn' then raise exception 'Ce n’est pas au tour du Seigneur.'; end if;
    if v_player_id <> v_overlord_id then raise exception 'Seul le Seigneur peut passer.'; end if;
    v_state := jsonb_set(v_state, '{lastResult}', jsonb_build_object(
      'playerId', v_overlord_id::text,
      'skipped', true
    ));
    if v_acted @> v_adversary_ids and cardinality(v_adversary_ids) > 0 then
      v_state := jsonb_set(v_state, '{round}', to_jsonb((v_state->>'round')::integer + 1));
      v_state := jsonb_set(v_state, '{actedAdversaryIds}', '[]'::jsonb);
      v_state := jsonb_set(v_state, '{currentPlayerId}', to_jsonb(v_adversary_ids[1]::text));
    else
      select x into v_next
      from unnest(v_adversary_ids) as x
      where not (x = any(v_acted))
      order by x
      limit 1;
      v_state := jsonb_set(v_state, '{currentPlayerId}', to_jsonb(v_next::text));
    end if;
    v_state := jsonb_set(v_state, '{phase}', '"adversary_turn"');

  else
    raise exception 'Action inconnue pour ce mode.';
  end if;

  select cardinality(overlord_deck) into v_overlord_deck_count
  from public.freeplay_decks where room_id = p_room_id;
  select cardinality(adversary_deck) into v_adversary_deck_count
  from public.freeplay_decks where room_id = p_room_id;

  select coalesce(sum(cardinality(h.action_cards) + cardinality(h.excuse_cards)), 0)
  into v_overlord_remaining
  from public.freeplay_hands h
  join public.freeplay_players p on p.id = h.player_id
  where p.room_id = p_room_id and p.is_overlord and p.left_at is null;
  v_overlord_remaining := v_overlord_remaining + coalesce(v_overlord_deck_count, 0);

  select coalesce(sum(cardinality(h.action_cards) + cardinality(h.excuse_cards)), 0)
  into v_adversary_remaining
  from public.freeplay_hands h
  join public.freeplay_players p on p.id = h.player_id
  where p.room_id = p_room_id and not p.is_overlord and p.left_at is null;
  v_adversary_remaining := v_adversary_remaining + coalesce(v_adversary_deck_count, 0);

  v_state := jsonb_set(v_state, '{overlordDeckCount}', to_jsonb(coalesce(v_overlord_deck_count, 0)));
  v_state := jsonb_set(v_state, '{adversaryDeckCount}', to_jsonb(coalesce(v_adversary_deck_count, 0)));

  if v_overlord_remaining = 0 then
    v_winners := v_adversary_ids;
    v_reason := 'overlord_exhausted';
    v_state := jsonb_set(
      jsonb_set(v_state, '{phase}', '"finished"'),
      '{winnerPlayerIds}', to_jsonb(v_winners)
    );
    v_state := jsonb_set(v_state, '{finishedReason}', to_jsonb(v_reason));
  elsif v_adversary_remaining = 0 then
    v_winners := array[v_overlord_id];
    v_reason := 'adversaries_exhausted';
    v_state := jsonb_set(
      jsonb_set(v_state, '{phase}', '"finished"'),
      '{winnerPlayerIds}', to_jsonb(v_winners)
    );
    v_state := jsonb_set(v_state, '{finishedReason}', to_jsonb(v_reason));
  end if;

  update public.freeplay_rooms set game_state = v_state, version = version + 1 where id = p_room_id;
end;
$$;

revoke all on function public.freeplay_i_am_overlord_action(uuid, text, uuid, uuid, uuid, text, uuid) from public, anon;
grant execute on function public.freeplay_i_am_overlord_action(uuid, text, uuid, uuid, uuid, text, uuid) to authenticated;

revoke all on function public.freeplay_no_next_player(uuid, uuid, uuid[]) from public, anon;
revoke all on function public.freeplay_no_first_hero(uuid, uuid[]) from public, anon;

create or replace function public.freeplay_i_am_draw(
  p_room_id uuid
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_user_id uuid := auth.uid();
  v_player_id uuid;
  v_is_overlord boolean;
  v_start_size integer;
  v_deck uuid[];
  v_actions uuid[];
  v_excuses uuid[];
  v_card_id uuid;
  v_deck_kind text;
  v_hand_size integer;
begin
  if v_user_id is null then raise exception 'Connecte-toi pour jouer.'; end if;

  select id, is_overlord into v_player_id, v_is_overlord
  from public.freeplay_players
  where room_id = p_room_id and user_id = v_user_id and left_at is null;
  if v_player_id is null then raise exception 'Tu ne fais pas partie de cette salle.'; end if;

  v_start_size := case when v_is_overlord then 6 else 2 end;

  perform set_config('osdt.guided_action', 'on', true);

  select action_cards, excuse_cards into v_actions, v_excuses
  from public.freeplay_hands
  where player_id = v_player_id
  for update;
  v_hand_size := cardinality(v_actions) + cardinality(v_excuses);

  if v_is_overlord then
    select overlord_deck into v_deck
    from public.freeplay_decks where room_id = p_room_id for update;
  else
    select adversary_deck into v_deck
    from public.freeplay_decks where room_id = p_room_id for update;
  end if;

  while v_hand_size < v_start_size and cardinality(v_deck) > 0 loop
    v_card_id := v_deck[1];
    v_deck := case when cardinality(v_deck) <= 1 then '{}'::uuid[] else v_deck[2:cardinality(v_deck)] end;
    select deck_kind into v_deck_kind
    from public.freeplay_card_metadata
    where room_id = p_room_id and card_id = v_card_id;
    if v_deck_kind = 'action' then
      v_actions := array_append(v_actions, v_card_id);
    else
      v_excuses := array_append(v_excuses, v_card_id);
    end if;
    v_hand_size := v_hand_size + 1;
  end loop;

  update public.freeplay_hands
  set action_cards = v_actions, excuse_cards = v_excuses
  where player_id = v_player_id;

  if v_is_overlord then
    update public.freeplay_decks set overlord_deck = v_deck where room_id = p_room_id;
    update public.freeplay_rooms
    set game_state = jsonb_set(game_state, '{overlordDeckCount}', to_jsonb(cardinality(v_deck))),
        version = version + 1
    where id = p_room_id;
  else
    update public.freeplay_decks set adversary_deck = v_deck where room_id = p_room_id;
    update public.freeplay_rooms
    set game_state = jsonb_set(game_state, '{adversaryDeckCount}', to_jsonb(cardinality(v_deck))),
        version = version + 1
    where id = p_room_id;
  end if;
end;
$$;

revoke all on function public.freeplay_i_am_draw(uuid) from public, anon;
grant execute on function public.freeplay_i_am_draw(uuid) to authenticated;