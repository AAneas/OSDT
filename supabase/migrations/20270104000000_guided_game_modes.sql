alter table public.freeplay_rooms
  add column game_mode text not null default 'freeplay',
  add column game_settings jsonb not null default '{}'::jsonb,
  add column game_state jsonb not null default '{"phase":"freeplay"}'::jsonb;

alter table public.freeplay_rooms
  add constraint freeplay_rooms_game_mode_check
    check (game_mode in ('freeplay', 'yes_overlord', 'yes_master', 'no_overlord', 'brief', 'i_am_overlord')),
  add constraint freeplay_rooms_game_settings_object_check
    check (jsonb_typeof(game_settings) = 'object'),
  add constraint freeplay_rooms_game_state_object_check
    check (jsonb_typeof(game_state) = 'object');

create or replace function public.freeplay_create_room_with_mode(
  p_nickname text,
  p_action_cards uuid[],
  p_excuse_cards uuid[],
  p_stare_cards uuid[],
  p_game_mode text,
  p_game_settings jsonb default '{}'::jsonb
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_room_id uuid;
  v_host_player_id uuid;
  v_settings jsonb;
  v_excuse_hand_size integer;
  v_variant text;
begin
  if p_game_mode is null or p_game_mode not in (
    'freeplay', 'yes_overlord', 'yes_master', 'no_overlord', 'brief', 'i_am_overlord'
  ) then
    raise exception 'Mode de règles invalide.';
  end if;
  if p_game_settings is not null and jsonb_typeof(p_game_settings) <> 'object' then
    raise exception 'Les réglages du mode doivent être un objet JSON.';
  end if;

  v_settings := coalesce(p_game_settings, '{}'::jsonb);
  if v_settings ? 'excuseHandSize' then
    if v_settings->>'excuseHandSize' !~ '^[0-9]+$' then
      raise exception 'Le nombre de cartes excuse est invalide.';
    end if;
    v_excuse_hand_size := (v_settings->>'excuseHandSize')::integer;
  else
    v_excuse_hand_size := 3;
  end if;
  if v_excuse_hand_size not between 1 and 10 then
    raise exception 'La main doit contenir entre 1 et 10 cartes excuse.';
  end if;

  v_variant := coalesce(v_settings->>'nonOverlordVariant', 'short');
  if v_variant not in ('short', 'long') then
    raise exception 'Version du mode Non, Seigneur des Ténèbres invalide.';
  end if;
  v_settings := jsonb_build_object(
    'excuseHandSize', v_excuse_hand_size,
    'nonOverlordVariant', v_variant
  );

  v_room_id := public.freeplay_create_room(p_nickname, p_action_cards, p_excuse_cards, p_stare_cards);
  select id into v_host_player_id
  from public.freeplay_players
  where room_id = v_room_id and user_id = auth.uid();
  update public.freeplay_rooms
  set game_mode = p_game_mode,
      game_settings = v_settings,
      game_state = jsonb_build_object(
        'phase', case when p_game_mode = 'freeplay' then 'freeplay' else 'waiting' end,
        'started', p_game_mode = 'freeplay',
        'hostPlayerId', v_host_player_id
      )
  where id = v_room_id;

  return v_room_id;
end;
$$;

create or replace function public.freeplay_get_game_snapshot(p_room_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_snapshot jsonb;
  v_game_mode text;
  v_game_settings jsonb;
  v_game_state jsonb;
begin
  v_snapshot := public.freeplay_get_snapshot(p_room_id);
  select game_mode, game_settings, game_state
  into v_game_mode, v_game_settings, v_game_state
  from public.freeplay_rooms
  where id = p_room_id;

  return v_snapshot || jsonb_build_object(
    'game_mode', v_game_mode,
    'game_settings', v_game_settings,
    'game_state', v_game_state
  );
end;
$$;

revoke all on function public.freeplay_create_room_with_mode(text, uuid[], uuid[], uuid[], text, jsonb) from public, anon;
revoke all on function public.freeplay_get_game_snapshot(uuid) from public, anon;
grant execute on function public.freeplay_create_room_with_mode(text, uuid[], uuid[], uuid[], text, jsonb) to authenticated;
grant execute on function public.freeplay_get_game_snapshot(uuid) to authenticated;

create or replace function public.freeplay_guard_guided_late_join()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if exists (
    select 1
    from public.freeplay_rooms
    where id = new.room_id
      and game_mode <> 'freeplay'
      and game_state->>'phase' <> 'waiting'
  ) then
    raise exception 'Cette partie guidée a déjà commencé et n’accepte plus de nouveaux joueurs.';
  end if;
  return new;
end;
$$;

drop trigger if exists freeplay_guard_guided_late_join on public.freeplay_players;
create trigger freeplay_guard_guided_late_join
before insert on public.freeplay_players
for each row execute function public.freeplay_guard_guided_late_join();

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
  v_action_deal integer;
  v_excuse_deal integer;
  v_mixed_deal integer;
  v_index integer;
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
    select count(*) from public.freeplay_players
    where room_id = p_room_id and left_at is null
  ) < 2 then
    raise exception 'Il faut au moins deux joueurs pour commencer un mode guidé.';
  end if;

  v_host_player_id := (v_state->>'hostPlayerId')::uuid;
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
      stare_cards = case when v_game_mode = 'brief' then '{}'::uuid[] else h.stare_cards end
  from public.freeplay_players p
  where p.id = h.player_id and p.room_id = p_room_id and p.left_at is null;
  update public.freeplay_decks
  set action_cards = v_actions, excuse_cards = v_excuses
  where room_id = p_room_id;

  update public.freeplay_players
  set is_overlord = v_game_mode <> 'brief' and user_id = v_created_by,
      watch_count = 0
  where room_id = p_room_id and left_at is null;

  v_action_count := cardinality(v_actions);
  v_excuse_count := cardinality(v_excuses);

  for v_player in
    select id, user_id from public.freeplay_players
    where room_id = p_room_id and left_at is null
    order by created_at, id
  loop
    v_player_actions := '{}'::uuid[];
    v_player_excuses := '{}'::uuid[];
    v_action_deal := 0;
    v_excuse_deal := 0;
    v_mixed_deal := 0;

    if v_game_mode = 'yes_overlord' then
      if v_player.id <> v_host_player_id then
        v_action_deal := 3;
        v_excuse_deal := v_initial_excuse_count;
      end if;
    elsif v_game_mode = 'yes_master' then
      v_action_deal := 3;
      v_excuse_deal := 5;
    elsif v_game_mode = 'no_overlord' then
      v_excuse_deal := case when v_player.id = v_host_player_id then 3 else 2 end;
    elsif v_game_mode = 'brief' then
      v_mixed_deal := 10;
    elsif v_game_mode = 'i_am_overlord' then
      v_mixed_deal := case when v_player.id = v_host_player_id then 6 else 2 end;
    end if;

    for v_index in 1..least(v_action_deal, v_action_count) loop
      v_player_actions := array_append(v_player_actions, v_actions[1]);
      v_actions := case when cardinality(v_actions) <= 1 then '{}'::uuid[] else v_actions[2:cardinality(v_actions)] end;
      v_action_count := cardinality(v_actions);
    end loop;
    for v_index in 1..least(v_excuse_deal, v_excuse_count) loop
      v_player_excuses := array_append(v_player_excuses, v_excuses[1]);
      v_excuses := case when cardinality(v_excuses) <= 1 then '{}'::uuid[] else v_excuses[2:cardinality(v_excuses)] end;
      v_excuse_count := cardinality(v_excuses);
    end loop;
    for v_index in 1..v_mixed_deal loop
      if v_action_count = 0 and v_excuse_count = 0 then exit; end if;
      if v_action_count = 0 or (v_excuse_count > 0 and random() < 0.5) then
        v_player_excuses := array_append(v_player_excuses, v_excuses[1]);
        v_excuses := case when v_excuse_count <= 1 then '{}'::uuid[] else v_excuses[2:v_excuse_count] end;
        v_excuse_count := cardinality(v_excuses);
      else
        v_player_actions := array_append(v_player_actions, v_actions[1]);
        v_actions := case when v_action_count <= 1 then '{}'::uuid[] else v_actions[2:v_action_count] end;
        v_action_count := cardinality(v_actions);
      end if;
    end loop;

    update public.freeplay_hands
    set action_cards = v_player_actions,
        excuse_cards = v_player_excuses
    where player_id = v_player.id;
  end loop;

  update public.freeplay_decks
  set action_cards = v_actions,
      excuse_cards = v_excuses
  where room_id = p_room_id;

  v_state := jsonb_build_object(
    'started', true,
    'hostPlayerId', v_host_player_id,
    'phase', case v_game_mode
      when 'yes_overlord' then 'choose_first_turn'
      when 'yes_master' then 'master_accuse'
      when 'no_overlord' then 'adventure'
      when 'brief' then 'story_selection'
      else 'adversary_obstacle'
    end,
    'currentPlayerId', null,
    'currentMasterId', case when v_game_mode = 'yes_master' then v_host_player_id else null end,
    'round', 1,
    'missionCardIds', '[]'::jsonb,
    'submittedPlayerIds', '[]'::jsonb,
    'votes', '{}'::jsonb,
    'nonOverlordVariant', v_settings->>'nonOverlordVariant',
    'excuseHandSize', v_initial_excuse_count
  );
  update public.freeplay_rooms
  set game_state = v_state, version = version + 1
  where id = p_room_id;
end;
$$;

revoke all on function public.freeplay_start_guided_game(uuid) from public, anon;
grant execute on function public.freeplay_start_guided_game(uuid) to authenticated;
