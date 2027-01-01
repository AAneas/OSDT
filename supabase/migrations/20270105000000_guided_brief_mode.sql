create table public.freeplay_guided_stories (
  room_id uuid not null references public.freeplay_rooms(id) on delete cascade,
  player_id uuid not null references public.freeplay_players(id) on delete cascade,
  card_ids uuid[] not null check (cardinality(card_ids) = 6),
  story_text text not null check (char_length(story_text) between 1 and 1200),
  created_at timestamptz not null default now(),
  primary key (room_id, player_id)
);

create table public.freeplay_guided_votes (
  room_id uuid not null references public.freeplay_rooms(id) on delete cascade,
  voter_id uuid not null references public.freeplay_players(id) on delete cascade,
  story_player_id uuid not null references public.freeplay_players(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (room_id, voter_id)
);

create table public.freeplay_card_metadata (
  room_id uuid not null references public.freeplay_rooms(id) on delete cascade,
  card_id uuid not null,
  deck_kind text not null check (deck_kind in ('action', 'excuse')),
  card_type text not null check (card_type in ('item', 'place', 'character', 'monster', 'event', 'special')),
  effect text check (effect is null or effect in ('main', 'mains', 'doigt', 'pouce', 'main-doigt')),
  has_skulls boolean not null default false,
  primary key (room_id, card_id)
);

alter table public.freeplay_guided_stories enable row level security;
alter table public.freeplay_guided_votes enable row level security;
alter table public.freeplay_card_metadata enable row level security;
revoke all on public.freeplay_guided_stories, public.freeplay_guided_votes, public.freeplay_card_metadata from public, anon, authenticated;

create or replace function public.freeplay_create_room_with_mode_and_catalog(
  p_nickname text,
  p_action_cards uuid[],
  p_excuse_cards uuid[],
  p_stare_cards uuid[],
  p_game_mode text,
  p_game_settings jsonb,
  p_card_metadata jsonb
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_room_id uuid;
  v_card_count integer;
  v_room_card_count integer;
  v_entry jsonb;
begin
  if jsonb_typeof(p_card_metadata) <> 'array' then
    raise exception 'Le catalogue des cartes de la salle est invalide.';
  end if;
  for v_entry in select value from jsonb_array_elements(p_card_metadata) loop
    if jsonb_typeof(v_entry) <> 'object'
      or v_entry->>'id' is null
      or v_entry->>'deckKind' not in ('action', 'excuse')
      or v_entry->>'type' not in ('item', 'place', 'character', 'monster', 'event', 'special') then
      raise exception 'Une carte du catalogue contient des métadonnées invalides.';
    end if;
  end loop;

  v_room_id := public.freeplay_create_room_with_mode(
    p_nickname, p_action_cards, p_excuse_cards, p_stare_cards, p_game_mode, p_game_settings
  );

  insert into public.freeplay_card_metadata (room_id, card_id, deck_kind, card_type, effect, has_skulls)
  select v_room_id,
    (entry->>'id')::uuid,
    entry->>'deckKind',
    entry->>'type',
    nullif(entry->>'effect', ''),
    coalesce((entry->>'hasSkulls')::boolean, false)
  from jsonb_array_elements(p_card_metadata) as cards(entry);

  select count(*) into v_card_count
  from public.freeplay_card_metadata where room_id = v_room_id;
  select count(*) into v_room_card_count
  from (
    select unnest(action_cards) as card_id from public.freeplay_decks where room_id = v_room_id
    union
    select unnest(excuse_cards) from public.freeplay_decks where room_id = v_room_id
    union
    select unnest(h.action_cards) from public.freeplay_hands h join public.freeplay_players p on p.id = h.player_id where p.room_id = v_room_id
    union
    select unnest(h.excuse_cards) from public.freeplay_hands h join public.freeplay_players p on p.id = h.player_id where p.room_id = v_room_id
  ) cards;
  if v_card_count <> v_room_card_count then
    raise exception 'Le catalogue ne correspond pas aux cartes sélectionnées pour la salle.';
  end if;
  if exists (
    select 1
    from (
      select unnest(action_cards) as card_id from public.freeplay_decks where room_id = v_room_id
      union
      select unnest(excuse_cards) from public.freeplay_decks where room_id = v_room_id
      union
      select unnest(h.action_cards) from public.freeplay_hands h join public.freeplay_players p on p.id = h.player_id where p.room_id = v_room_id
      union
      select unnest(h.excuse_cards) from public.freeplay_hands h join public.freeplay_players p on p.id = h.player_id where p.room_id = v_room_id
    ) cards
    where not exists (
      select 1 from public.freeplay_card_metadata metadata
      where metadata.room_id = v_room_id and metadata.card_id = cards.card_id
    )
  ) then
    raise exception 'Le catalogue ne correspond pas aux cartes sélectionnées pour la salle.';
  end if;

  return v_room_id;
end;
$$;

create or replace function public.freeplay_guard_brief_mode_mutation()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_room_id uuid;
begin
  if tg_table_name = 'freeplay_hands' then
    select room_id into v_room_id
    from public.freeplay_players
    where id = coalesce(new.player_id, old.player_id);
  elsif tg_table_name = 'freeplay_decks' then
    v_room_id := coalesce(new.room_id, old.room_id);
  else
    v_room_id := coalesce(new.room_id, old.room_id);
  end if;

  if exists (
    select 1 from public.freeplay_rooms
    where id = v_room_id
      and game_mode <> 'freeplay'
      and game_state->>'phase' <> 'waiting'
  ) and current_setting('osdt.brief_action', true) is distinct from 'on'
    and current_setting('osdt.guided_action', true) is distinct from 'on' then
    raise exception 'Les cartes de ce mode ne peuvent être modifiées par une action Freeplay.';
  end if;

  return new;
end;
$$;

create or replace function public.freeplay_guard_guided_player_mutation()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if (new.is_overlord is distinct from old.is_overlord
      or new.watch_count is distinct from old.watch_count)
    and exists (
      select 1 from public.freeplay_rooms
      where id = new.room_id
        and game_mode <> 'freeplay'
        and game_state->>'phase' <> 'waiting'
    )
    and current_setting('osdt.guided_action', true) is distinct from 'on' then
    raise exception 'Les rôles et blessures sont contrôlés par les règles de ce mode.';
  end if;

  return new;
end;
$$;

drop trigger if exists freeplay_guard_brief_hands on public.freeplay_hands;
create trigger freeplay_guard_brief_hands
before update on public.freeplay_hands
for each row execute function public.freeplay_guard_brief_mode_mutation();

drop trigger if exists freeplay_guard_brief_decks on public.freeplay_decks;
create trigger freeplay_guard_brief_decks
before update on public.freeplay_decks
for each row execute function public.freeplay_guard_brief_mode_mutation();

drop trigger if exists freeplay_guard_brief_played_cards on public.freeplay_played_cards;
create trigger freeplay_guard_brief_played_cards
before insert or update on public.freeplay_played_cards
for each row execute function public.freeplay_guard_brief_mode_mutation();

drop trigger if exists freeplay_guard_brief_discarded_cards on public.freeplay_discarded_cards;
create trigger freeplay_guard_brief_discarded_cards
before insert on public.freeplay_discarded_cards
for each row execute function public.freeplay_guard_brief_mode_mutation();

drop trigger if exists freeplay_guard_guided_players on public.freeplay_players;
create trigger freeplay_guard_guided_players
before update on public.freeplay_players
for each row execute function public.freeplay_guard_guided_player_mutation();

create or replace function public.freeplay_yes_draw_card(p_room_id uuid, p_deck_kind text)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_deck uuid[];
  v_card_id uuid;
begin
  if p_deck_kind not in ('action', 'excuse') then raise exception 'Type de pioche invalide.'; end if;

  if p_deck_kind = 'action' then
    select action_cards into v_deck from public.freeplay_decks where room_id = p_room_id for update;
  else
    select excuse_cards into v_deck from public.freeplay_decks where room_id = p_room_id for update;
  end if;

  if cardinality(v_deck) = 0 then
    select coalesce(array_agg(card_id order by random()), '{}'::uuid[])
    into v_deck
    from (
      select card_id from public.freeplay_discarded_cards where room_id = p_room_id and deck_kind = p_deck_kind
      union all
      select card_id from public.freeplay_played_cards where room_id = p_room_id and deck_kind = p_deck_kind
    ) available_cards;
    delete from public.freeplay_discarded_cards where room_id = p_room_id and deck_kind = p_deck_kind;
    delete from public.freeplay_played_cards where room_id = p_room_id and deck_kind = p_deck_kind;
  end if;

  if cardinality(v_deck) = 0 then return null; end if;
  v_card_id := v_deck[1];
  v_deck := case when cardinality(v_deck) = 1 then '{}'::uuid[] else v_deck[2:cardinality(v_deck)] end;
  if p_deck_kind = 'action' then
    update public.freeplay_decks set action_cards = v_deck where room_id = p_room_id;
  else
    update public.freeplay_decks set excuse_cards = v_deck where room_id = p_room_id;
  end if;
  return v_card_id;
end;
$$;

create or replace function public.freeplay_yes_advance_turn(
  p_room_id uuid,
  p_from_player_id uuid,
  p_to_player_id uuid,
  p_action_card_id uuid
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_from_actions uuid[];
  v_to_actions uuid[];
  v_excuses uuid[];
  v_state jsonb;
  v_excuse_limit integer;
  v_card_id uuid;
begin
  select action_cards, excuse_cards into v_from_actions, v_excuses
  from public.freeplay_hands where player_id = p_from_player_id for update;
  if p_action_card_id is not null then
    if not (p_action_card_id = any(v_from_actions)) then
      raise exception 'La carte Action choisie ne fait pas partie de ta main.';
    end if;
    v_from_actions := array_remove(v_from_actions, p_action_card_id);
    insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
    values (p_room_id, p_from_player_id, p_action_card_id, 'action');
  end if;

  select game_state into v_state from public.freeplay_rooms where id = p_room_id;
  v_excuse_limit := coalesce((v_state->>'excuseHandSize')::integer, 3);
  while cardinality(v_excuses) < v_excuse_limit loop
    v_card_id := public.freeplay_yes_draw_card(p_room_id, 'excuse');
    if v_card_id is null then exit; end if;
    v_excuses := array_append(v_excuses, v_card_id);
  end loop;

  select action_cards into v_to_actions
  from public.freeplay_hands where player_id = p_to_player_id for update;
  v_card_id := public.freeplay_yes_draw_card(p_room_id, 'action');
  if v_card_id is not null then v_to_actions := array_append(v_to_actions, v_card_id); end if;

  update public.freeplay_hands
  set action_cards = v_from_actions,
      excuse_cards = case when player_id = p_from_player_id then v_excuses else excuse_cards end
  where player_id = p_from_player_id;
  update public.freeplay_hands
  set action_cards = v_to_actions
  where player_id = p_to_player_id;
  update public.freeplay_rooms
  set game_state = jsonb_set(
        jsonb_set(
          jsonb_set(
            jsonb_set(game_state, '{phase}', '"goblin_turn"'),
            '{currentPlayerId}', to_jsonb(p_to_player_id::text)
          ),
          '{turnHasExcuse}', 'false'
        ),
        '{round}', to_jsonb(coalesce((game_state->>'round')::integer, 1) + 1)
      ),
      version = version + 1
  where id = p_room_id;
end;
$$;

create or replace function public.freeplay_yes_is_finger_action(p_room_id uuid, p_card_id uuid)
returns boolean
language sql
stable
as $$
  select exists (
    select 1 from public.freeplay_card_metadata
    where room_id = p_room_id and card_id = p_card_id and effect in ('doigt', 'main-doigt')
  );
$$;

create or replace function public.freeplay_yes_is_interrupt_action(p_room_id uuid, p_card_id uuid)
returns boolean
language sql
stable
as $$
  select exists (
    select 1 from public.freeplay_card_metadata
    where room_id = p_room_id and card_id = p_card_id and effect in ('main', 'main-doigt')
  );
$$;

create or replace function public.freeplay_yes_action_has_skulls(p_room_id uuid, p_card_id uuid)
returns boolean
language sql
stable
as $$
  select has_skulls from public.freeplay_card_metadata
  where room_id = p_room_id and card_id = p_card_id;
$$;

create or replace function public.freeplay_yes_is_swap_action(p_room_id uuid, p_card_id uuid)
returns boolean
language sql
stable
as $$
  select exists (
    select 1 from public.freeplay_card_metadata
    where room_id = p_room_id and card_id = p_card_id and effect = 'pouce'
  );
$$;

create or replace function public.freeplay_yes_is_discard_actions(p_room_id uuid, p_card_id uuid)
returns boolean
language sql
stable
as $$
  select exists (
    select 1 from public.freeplay_card_metadata
    where room_id = p_room_id and card_id = p_card_id and effect = 'mains'
  );
$$;

create or replace function public.freeplay_yes_overlord_action(
  p_room_id uuid,
  p_action text,
  p_target_player_id uuid default null,
  p_card_id uuid default null,
  p_excuse_card_id uuid default null
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_player_id uuid;
  v_overlord_id uuid;
  v_target_id uuid;
  v_drawn_card_id uuid;
  v_watch_count integer;
  v_state jsonb;
  v_action_cards uuid[];
  v_stare_cards uuid[];
  v_target_actions uuid[];
  v_target_excuses uuid[];
  v_actor_actions uuid[];
  v_actor_excuses uuid[];
  v_last_stare_card_id uuid;
  v_level integer;
  v_has_skulls boolean;
  v_excuse_limit integer;
begin
  if auth.uid() is null then raise exception 'Connecte-toi pour jouer.'; end if;
  select game_state into v_state
  from public.freeplay_rooms
  where id = p_room_id and game_mode = 'yes_overlord'
  for update;
  if not found then raise exception 'Cette salle n’est pas en mode Oui, Seigneur des Ténèbres.'; end if;

  select id into v_player_id
  from public.freeplay_players
  where room_id = p_room_id and user_id = auth.uid() and left_at is null;
  if v_player_id is null then raise exception 'Tu ne fais pas partie de cette salle.'; end if;
  select id into v_overlord_id
  from public.freeplay_players
  where room_id = p_room_id and is_overlord and left_at is null;
  if v_overlord_id is null then raise exception 'La salle n’a pas de Seigneur des Ténèbres.'; end if;
  if v_state->>'phase' = 'finished' then raise exception 'Cette partie est terminée.'; end if;

  perform set_config('osdt.guided_action', 'on', true);

  if p_action = 'choose_first_turn' then
    if v_state->>'phase' <> 'choose_first_turn' or v_player_id <> v_overlord_id then
      raise exception 'Seul le Seigneur peut choisir le prochain gobelin.';
    end if;
    select id into v_target_id
    from public.freeplay_players
    where id = p_target_player_id and room_id = p_room_id and not is_overlord and left_at is null;
    if v_target_id is null then raise exception 'Choisis un gobelin présent dans la salle.'; end if;
    select action_cards into v_action_cards
    from public.freeplay_hands where player_id = v_target_id for update;
    v_drawn_card_id := public.freeplay_yes_draw_card(p_room_id, 'action');
    if v_drawn_card_id is not null then
      v_action_cards := array_append(v_action_cards, v_drawn_card_id);
      update public.freeplay_hands set action_cards = v_action_cards where player_id = v_target_id;
    end if;
    update public.freeplay_rooms
    set game_state = jsonb_set(
          jsonb_set(
            jsonb_set(v_state, '{phase}', '"goblin_turn"'),
            '{currentPlayerId}', to_jsonb(v_target_id::text)
          ),
          '{turnHasExcuse}', 'false'
        ),
        version = version + 1
    where id = p_room_id;

  elsif p_action = 'play_excuse' then
    if v_state->>'phase' <> 'goblin_turn' or v_state->>'currentPlayerId' <> v_player_id::text then
      raise exception 'Ce n’est pas ton tour de raconter l’histoire.';
    end if;
    select excuse_cards into v_target_excuses
    from public.freeplay_hands where player_id = v_player_id for update;
    if p_card_id is null or not (p_card_id = any(v_target_excuses)) then
      raise exception 'Choisis une carte Excuse de ta main.';
    end if;
    update public.freeplay_hands
    set excuse_cards = array_remove(excuse_cards, p_card_id)
    where player_id = v_player_id;
    insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
    values (p_room_id, v_player_id, p_card_id, 'excuse');
    update public.freeplay_rooms
    set game_state = jsonb_set(v_state, '{turnHasExcuse}', 'true'),
        version = version + 1
    where id = p_room_id;

  elsif p_action = 'interrupt' then
    if v_state->>'phase' <> 'goblin_turn'
      or v_player_id = v_overlord_id
      or v_player_id::text = v_state->>'currentPlayerId' then
      raise exception 'Seul un autre gobelin peut interrompre ce tour.';
    end if;
    select action_cards, excuse_cards into v_action_cards, v_target_excuses
    from public.freeplay_hands where player_id = v_player_id for update;
    if p_card_id is null or not (p_card_id = any(v_action_cards))
      or not public.freeplay_yes_is_interrupt_action(p_room_id, p_card_id) then
      raise exception 'La carte Interruption ne fait pas partie de ta main.';
    end if;
    if p_excuse_card_id is null or not (p_excuse_card_id = any(v_target_excuses)) then
      raise exception 'Choisis une carte Excuse pour accompagner l’interruption.';
    end if;
    update public.freeplay_hands
    set action_cards = array_remove(action_cards, p_card_id),
        excuse_cards = array_remove(excuse_cards, p_excuse_card_id)
    where player_id = v_player_id;
    insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
    values (p_room_id, v_player_id, p_card_id, 'action');
    insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
    values (p_room_id, v_player_id, p_excuse_card_id, 'excuse');
    update public.freeplay_rooms set version = version + 1 where id = p_room_id;

  elsif p_action = 'swap_hands' then
    if v_state->>'phase' <> 'goblin_turn' or v_state->>'currentPlayerId' <> v_player_id::text
      or coalesce((v_state->>'turnHasExcuse')::boolean, false) then
      raise exception 'Cette carte ne peut être jouée qu’au début de ton tour, avant toute excuse.';
    end if;
    select id into v_target_id
    from public.freeplay_players
    where id = p_target_player_id and room_id = p_room_id and not is_overlord and left_at is null;
    if v_target_id is null or v_target_id = v_player_id then raise exception 'Choisis un autre gobelin.'; end if;
    select action_cards into v_action_cards
    from public.freeplay_hands where player_id = v_player_id for update;
    if p_card_id is null or not (p_card_id = any(v_action_cards))
      or not public.freeplay_yes_is_swap_action(p_room_id, p_card_id) then
      raise exception 'Cette carte ne permet pas d’échanger les mains.';
    end if;
    select action_cards, excuse_cards into v_actor_actions, v_actor_excuses
    from public.freeplay_hands where player_id = v_player_id for update;
    select action_cards, excuse_cards into v_target_actions, v_target_excuses
    from public.freeplay_hands where player_id = v_target_id for update;
    insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
    values (p_room_id, v_player_id, p_card_id, 'action');
    update public.freeplay_hands
    set action_cards = v_target_actions,
        excuse_cards = v_target_excuses
    where player_id = v_player_id;
    update public.freeplay_hands
    set action_cards = array_remove(v_actor_actions, p_card_id),
        excuse_cards = v_actor_excuses
    where player_id = v_target_id;
    update public.freeplay_rooms set version = version + 1 where id = p_room_id;

  elsif p_action = 'discard_actions' then
    if v_state->>'phase' <> 'goblin_turn' or v_player_id = v_overlord_id
      or v_player_id::text = v_state->>'currentPlayerId' then
      raise exception 'Cette carte se joue pendant le tour d’un autre gobelin.';
    end if;
    select action_cards into v_action_cards
    from public.freeplay_hands where player_id = v_player_id for update;
    if p_card_id is null or not (p_card_id = any(v_action_cards))
      or not public.freeplay_yes_is_discard_actions(p_room_id, p_card_id) then
      raise exception 'Cette carte ne permet pas de perturber les cartes Action.';
    end if;
    v_target_id := (v_state->>'currentPlayerId')::uuid;
    select action_cards into v_target_actions
    from public.freeplay_hands where player_id = v_target_id for update;
    insert into public.freeplay_discarded_cards (room_id, player_id, card_id, deck_kind)
    select p_room_id, v_target_id, card_id, 'action' from unnest(v_target_actions) as cards(card_id);
    update public.freeplay_hands
    set action_cards = array_remove(action_cards, p_card_id)
    where player_id = v_player_id;
    insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
    values (p_room_id, v_player_id, p_card_id, 'action');

    v_drawn_card_id := public.freeplay_yes_draw_card(p_room_id, 'action');
    v_target_actions := case when v_drawn_card_id is null then '{}'::uuid[] else array[v_drawn_card_id] end;
    update public.freeplay_hands
    set action_cards = v_target_actions
    where player_id = v_target_id;
    update public.freeplay_rooms set version = version + 1 where id = p_room_id;

  elsif p_action in ('accuse', 'accuse_without_card') then
    if v_state->>'phase' <> 'goblin_turn' or v_state->>'currentPlayerId' <> v_player_id::text then
      raise exception 'Ce n’est pas ton tour d’accuser.';
    end if;
    select id into v_target_id
    from public.freeplay_players
    where id = p_target_player_id and room_id = p_room_id and not is_overlord and left_at is null;
    if v_target_id is null or v_target_id = v_player_id then raise exception 'Choisis un autre gobelin.'; end if;
    if p_action = 'accuse' then
      select action_cards into v_action_cards
      from public.freeplay_hands where player_id = v_player_id for update;
      if p_card_id is null or not (p_card_id = any(v_action_cards))
        or not public.freeplay_yes_is_finger_action(p_room_id, p_card_id) then
        raise exception 'Choisis une carte Action Rejeter la faute.';
      end if;
    else
      p_card_id := null;
    end if;

    if coalesce((v_state->>'turnHasExcuse')::boolean, false) then
      perform public.freeplay_yes_advance_turn(p_room_id, v_player_id, v_target_id, p_card_id);
    else
      update public.freeplay_rooms
      set game_state = jsonb_set(
            jsonb_set(
              jsonb_set(
                jsonb_set(v_state, '{phase}', '"overlord_review"'),
                '{pendingTargetPlayerId}', to_jsonb(v_target_id::text)
              ),
              '{pendingActionCardId}', coalesce(to_jsonb(p_card_id::text), 'null'::jsonb)
            ),
            '{pendingAccusationWithoutCard}', to_jsonb(p_action = 'accuse_without_card')
          ),
          version = version + 1
      where id = p_room_id;
    end if;

  elsif p_action in ('review_continue', 'review_allow') then
    if v_state->>'phase' <> 'overlord_review' or v_player_id <> v_overlord_id then
      raise exception 'Seul le Seigneur peut répondre à cet avertissement.';
    end if;
    if p_action = 'review_continue' then
      update public.freeplay_rooms
      set game_state = jsonb_set(
            jsonb_set(
              jsonb_set(
                jsonb_set(v_state, '{phase}', '"goblin_turn"'),
                '{pendingTargetPlayerId}', 'null'
              ),
              '{pendingActionCardId}', 'null'
            ),
            '{pendingAccusationWithoutCard}', 'false'
          ),
          version = version + 1
      where id = p_room_id;
    else
      v_target_id := (v_state->>'pendingTargetPlayerId')::uuid;
      if v_target_id is null then raise exception 'Aucune accusation n’est en attente.'; end if;
      perform public.freeplay_yes_advance_turn(
        p_room_id,
        (v_state->>'currentPlayerId')::uuid,
        v_target_id,
        nullif(v_state->>'pendingActionCardId', 'null')::uuid
      );
    end if;

  elsif p_action in ('last_chance_ask', 'last_chance_pass') then
    if v_state->>'phase' <> 'last_chance_offer'
      or v_state->>'pendingLastChancePlayerId' <> v_player_id::text then
      raise exception 'Tu ne peux pas répondre à cette dernière chance.';
    end if;
    if p_action = 'last_chance_ask' then
      update public.freeplay_rooms
      set game_state = jsonb_set(v_state, '{phase}', '"last_chance_response"'),
          version = version + 1
      where id = p_room_id;
    else
      update public.freeplay_rooms
      set game_state = jsonb_set(v_state, '{phase}', '"finished"'),
          status = 'finished',
          version = version + 1
      where id = p_room_id;
    end if;

  elsif p_action in ('last_chance_accept', 'last_chance_decline') then
    if v_state->>'phase' <> 'last_chance_response' or v_player_id <> v_overlord_id then
      raise exception 'Seul le Seigneur peut répondre à la dernière chance.';
    end if;
    if p_action = 'last_chance_decline' then
      update public.freeplay_rooms
      set game_state = jsonb_set(v_state, '{phase}', '"finished"'),
          status = 'finished',
          version = version + 1
      where id = p_room_id;
    else
      v_drawn_card_id := public.freeplay_yes_draw_card(p_room_id, 'action');
      if v_drawn_card_id is null then
        update public.freeplay_rooms
        set game_state = jsonb_set(v_state, '{phase}', '"finished"'),
            status = 'finished',
            version = version + 1
        where id = p_room_id;
      else
        p_card_id := v_drawn_card_id;
        insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
        values (p_room_id, v_overlord_id, p_card_id, 'action');
        v_has_skulls := public.freeplay_yes_action_has_skulls(p_room_id, p_card_id);
        if v_has_skulls is null then raise exception 'Métadonnées de carte introuvables pour cette salle.'; end if;
        if v_has_skulls then
          update public.freeplay_rooms
          set game_state = jsonb_set(
                jsonb_set(v_state, '{phase}', '"finished"'),
                '{lastChanceCardId}', to_jsonb(p_card_id::text)
              ),
              status = 'finished',
              version = version + 1
          where id = p_room_id;
        else
          v_target_id := (v_state->>'pendingLastChancePlayerId')::uuid;
          v_last_stare_card_id := (v_state->>'pendingLastStareCardId')::uuid;
          delete from public.freeplay_played_cards
          where room_id = p_room_id and deck_kind = 'stare'
            and target_player_id = v_target_id and card_id = v_last_stare_card_id;
          update public.freeplay_players set watch_count = 2 where id = v_target_id;
          update public.freeplay_rooms
          set game_state = jsonb_set(
                jsonb_set(
                  jsonb_set(
                    jsonb_set(v_state, '{phase}', '"choose_first_turn"'),
                    '{currentPlayerId}', 'null'
                  ),
                  '{pendingLastChancePlayerId}', 'null'
                ),
                '{pendingLastStareCardId}', 'null'
              ),
              version = version + 1
          where id = p_room_id;
        end if;
      end if;
    end if;

  elsif p_action = 'stare' then
    if v_player_id <> v_overlord_id then raise exception 'Seul le Seigneur peut attribuer un Regard qui tue.'; end if;
    if v_state->>'phase' in ('last_chance_offer', 'last_chance_response') then
      raise exception 'La dernière chance doit être résolue avant toute autre action.';
    end if;
    select id, watch_count into v_target_id, v_watch_count
    from public.freeplay_players
    where id = p_target_player_id and room_id = p_room_id and not is_overlord and left_at is null
    for update;
    if v_target_id is null then raise exception 'Choisis un gobelin présent dans la salle.'; end if;
    v_level := case p_card_id
      when '90000000-0000-4000-8000-000000000002'::uuid then 1
      when '90000000-0000-4000-8000-000000000003'::uuid then 2
      when '90000000-0000-4000-8000-000000000004'::uuid then 3
      when '90000000-0000-4000-8000-000000000102'::uuid then 1
      when '90000000-0000-4000-8000-000000000103'::uuid then 2
      when '90000000-0000-4000-8000-000000000104'::uuid then 3
    end;
    if v_level is null or v_level <> v_watch_count + 1 then
      raise exception 'Ce gobelin ne peut recevoir que le niveau suivant du Regard qui tue.';
    end if;
    select stare_cards into v_stare_cards
    from public.freeplay_hands where player_id = v_overlord_id for update;
    if not (p_card_id = any(v_stare_cards)) then raise exception 'Ce Regard qui tue n’est pas dans ta main.'; end if;
    insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind, target_player_id)
    values (p_room_id, v_overlord_id, p_card_id, 'stare', v_target_id);
    update public.freeplay_players set watch_count = v_level where id = v_target_id;

    if v_level = 3 then
      update public.freeplay_rooms
      set game_state = jsonb_set(
            jsonb_set(
              jsonb_set(v_state, '{phase}', '"last_chance_offer"'),
              '{pendingLastChancePlayerId}', to_jsonb(v_target_id::text)
            ),
            '{pendingLastStareCardId}', to_jsonb(p_card_id::text)
          ),
          version = version + 1
      where id = p_room_id;
    else
      select action_cards, excuse_cards into v_target_actions, v_target_excuses
      from public.freeplay_hands where player_id = v_target_id for update;
      v_excuse_limit := coalesce((v_state->>'excuseHandSize')::integer, 3);
      insert into public.freeplay_discarded_cards (room_id, player_id, card_id, deck_kind)
      select p_room_id, v_target_id, card_id, 'action' from unnest(v_target_actions) as cards(card_id);
      insert into public.freeplay_discarded_cards (room_id, player_id, card_id, deck_kind)
      select p_room_id, v_target_id, card_id, 'excuse' from unnest(v_target_excuses) as cards(card_id);
      v_target_actions := '{}'::uuid[];
      v_target_excuses := '{}'::uuid[];
      while cardinality(v_target_actions) < 3 loop
        v_drawn_card_id := public.freeplay_yes_draw_card(p_room_id, 'action');
        if v_drawn_card_id is null then exit; end if;
        v_target_actions := array_append(v_target_actions, v_drawn_card_id);
      end loop;
      while cardinality(v_target_excuses) < v_excuse_limit loop
        v_drawn_card_id := public.freeplay_yes_draw_card(p_room_id, 'excuse');
        if v_drawn_card_id is null then exit; end if;
        v_target_excuses := array_append(v_target_excuses, v_drawn_card_id);
      end loop;
      update public.freeplay_hands
      set action_cards = v_target_actions, excuse_cards = v_target_excuses
      where player_id = v_target_id;
      if v_state->>'currentPlayerId' = v_target_id::text then
        update public.freeplay_rooms
        set game_state = jsonb_set(
              jsonb_set(
                jsonb_set(v_state, '{phase}', '"choose_first_turn"'),
                '{currentPlayerId}', 'null'
              ),
              '{turnHasExcuse}', 'false'
            ),
            version = version + 1
        where id = p_room_id;
      else
        update public.freeplay_rooms set version = version + 1 where id = p_room_id;
      end if;
    end if;

  else
    raise exception 'Action inconnue pour ce mode.';
  end if;
end;
$$;

create or replace function public.freeplay_yes_master_action(
  p_room_id uuid,
  p_action text,
  p_target_player_id uuid default null,
  p_card_id uuid default null,
  p_excuse_card_id uuid default null,
  p_chosen_type text default null,
  p_action_card_ids uuid[] default '{}'::uuid[]
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_player_id uuid;
  v_master_id uuid;
  v_target_id uuid;
  v_interrupt_player_id uuid;
  v_state jsonb;
  v_card_id uuid;
  v_excuse_card_id uuid;
  v_card_type text;
  v_resolved_type text;
  v_required_type text;
  v_action_cards uuid[];
  v_excuse_cards uuid[];
  v_mission_ids jsonb;
  v_winner_ids uuid[];
  v_index integer;
  v_watch_count integer;
begin
  if auth.uid() is null then raise exception 'Connecte-toi pour jouer.'; end if;
  select game_state into v_state
  from public.freeplay_rooms
  where id = p_room_id and game_mode = 'yes_master'
  for update;
  if not found then raise exception 'Cette salle n’est pas en mode Oui, Maître des Ténèbres.'; end if;
  if v_state->>'phase' = 'finished' then raise exception 'Cette partie est terminée.'; end if;

  select id into v_player_id
  from public.freeplay_players
  where room_id = p_room_id and user_id = auth.uid() and left_at is null;
  if v_player_id is null then raise exception 'Tu ne fais pas partie de cette salle.'; end if;
  v_master_id := nullif(v_state->>'currentMasterId', 'null')::uuid;
  if v_master_id is null then raise exception 'Aucun Maître des Ténèbres n’est désigné.'; end if;
  perform set_config('osdt.guided_action', 'on', true);

  if p_action = 'start_mission' then
    if v_player_id <> v_master_id or v_state->>'phase' <> 'master_accuse' then
      raise exception 'Seul le Maître peut préparer la mission.';
    end if;
    if jsonb_array_length(coalesce(v_state->'missionCardIds', '[]'::jsonb)) > 0 then
      raise exception 'La mission a déjà été préparée.';
    end if;
    v_mission_ids := '[]'::jsonb;
    for v_index in 1..3 loop
      v_card_id := public.freeplay_yes_draw_card(p_room_id, 'excuse');
      if v_card_id is null then raise exception 'Il ne reste pas assez de cartes Excuse pour préparer la mission.'; end if;
      insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
      values (p_room_id, v_master_id, v_card_id, 'excuse');
      v_mission_ids := v_mission_ids || jsonb_build_array(v_card_id::text);
    end loop;
    update public.freeplay_rooms
    set game_state = jsonb_set(v_state, '{missionCardIds}', v_mission_ids),
        version = version + 1
    where id = p_room_id;

  elsif p_action in ('accuse', 'choose_next') then
    if v_player_id <> v_master_id or v_state->>'phase' not in ('master_accuse', 'master_interaction', 'master_player_accuse') then
      raise exception 'Seul le Maître peut désigner le prochain joueur.';
    end if;
    if p_action = 'accuse' and jsonb_array_length(coalesce(v_state->'missionCardIds', '[]'::jsonb)) <> 3 then
      raise exception 'Prépare d’abord la mission avec trois cartes Excuse.';
    end if;
    if p_action = 'choose_next'
      and v_state->>'phase' = 'master_accuse'
      and jsonb_array_length(coalesce(v_state->'missionCardIds', '[]'::jsonb)) <> 3 then
      raise exception 'Prépare d’abord la mission avec trois cartes Excuse.';
    end if;
    select id into v_target_id
    from public.freeplay_players
    where id = p_target_player_id and room_id = p_room_id and left_at is null and id <> v_master_id;
    if v_target_id is null then raise exception 'Choisis un autre joueur présent dans la salle.'; end if;
    update public.freeplay_rooms
    set game_state = jsonb_set(
          jsonb_set(
            jsonb_set(v_state, '{phase}', '"master_draw"'),
            '{currentPlayerId}', to_jsonb(v_target_id::text)
          ),
          '{requiredExcuseType}', 'null'
        ),
        version = version + 1
    where id = p_room_id;

  elsif p_action = 'prepare_turn' then
    if v_state->>'phase' <> 'master_draw' or v_state->>'currentPlayerId' <> v_player_id::text then
      raise exception 'Ce n’est pas ton tour de refaire ta main.';
    end if;
    select action_cards, excuse_cards into v_action_cards, v_excuse_cards
    from public.freeplay_hands where player_id = v_player_id for update;
    if coalesce(cardinality(p_action_card_ids), 0) <> (
      select count(distinct selected.card_id) from unnest(coalesce(p_action_card_ids, '{}'::uuid[])) as selected(card_id)
    ) then
      raise exception 'Une carte Action ne peut être défaussée qu’une seule fois.';
    end if;
    foreach v_card_id in array coalesce(p_action_card_ids, '{}'::uuid[]) loop
      if not (v_card_id = any(v_action_cards)) then raise exception 'Une carte à défausser ne fait pas partie de ta main.'; end if;
      insert into public.freeplay_discarded_cards (room_id, player_id, card_id, deck_kind)
      values (p_room_id, v_player_id, v_card_id, 'action');
      v_action_cards := array_remove(v_action_cards, v_card_id);
    end loop;
    while cardinality(v_action_cards) < 3 loop
      v_card_id := public.freeplay_yes_draw_card(p_room_id, 'action');
      if v_card_id is null then exit; end if;
      v_action_cards := array_append(v_action_cards, v_card_id);
    end loop;
    while cardinality(v_excuse_cards) < 5 loop
      v_card_id := public.freeplay_yes_draw_card(p_room_id, 'excuse');
      if v_card_id is null then exit; end if;
      v_excuse_cards := array_append(v_excuse_cards, v_card_id);
    end loop;
    update public.freeplay_hands
    set action_cards = v_action_cards, excuse_cards = v_excuse_cards
    where player_id = v_player_id;
    update public.freeplay_rooms
    set game_state = jsonb_set(v_state, '{phase}', '"master_response"'),
        version = version + 1
    where id = p_room_id;

  elsif p_action = 'play_excuse' then
    if v_state->>'phase' <> 'master_response' or v_state->>'currentPlayerId' <> v_player_id::text then
      raise exception 'Ce n’est pas ton tour de répondre avec une excuse.';
    end if;
    select excuse_cards into v_excuse_cards from public.freeplay_hands where player_id = v_player_id for update;
    if p_card_id is null or not (p_card_id = any(v_excuse_cards)) then
      raise exception 'Choisis une carte Excuse de ta main.';
    end if;
    select card_type into v_card_type
    from public.freeplay_card_metadata where room_id = p_room_id and card_id = p_card_id and deck_kind = 'excuse';
    if v_card_type is null then raise exception 'Métadonnées de carte introuvables pour cette salle.'; end if;
    if v_card_type = 'special' then
      if p_chosen_type not in ('item', 'place', 'character', 'monster', 'event') then
        raise exception 'Choisis le type représenté par cette excuse fantaisiste.';
      end if;
      v_resolved_type := p_chosen_type;
    else
      if p_chosen_type is not null and p_chosen_type <> v_card_type then
        raise exception 'Le type choisi ne correspond pas à cette carte Excuse.';
      end if;
      v_resolved_type := v_card_type;
    end if;
    v_required_type := nullif(v_state->>'requiredExcuseType', 'null');
    if v_required_type is not null and v_resolved_type <> v_required_type then
      raise exception 'Cette excuse ne correspond pas au type demandé.';
    end if;
    update public.freeplay_hands set excuse_cards = array_remove(excuse_cards, p_card_id) where player_id = v_player_id;
    insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
    values (p_room_id, v_player_id, p_card_id, 'excuse');
    update public.freeplay_rooms
    set game_state = jsonb_set(
          jsonb_set(
            jsonb_set(v_state, '{phase}', '"master_interaction"'),
            '{activeExcuseCardId}', to_jsonb(p_card_id::text)
          ),
          '{activeExcuseType}', to_jsonb(v_resolved_type)
        ),
        version = version + 1
    where id = p_room_id;

  elsif p_action = 'challenge' then
    if v_state->>'phase' <> 'master_interaction' or v_player_id <> v_master_id then
      raise exception 'Seul le Maître peut remettre cette excuse en cause.';
    end if;
    select action_cards into v_action_cards from public.freeplay_hands where player_id = v_player_id for update;
    if p_card_id is null or not (p_card_id = any(v_action_cards)) then raise exception 'Choisis une carte Action de ta main.'; end if;
    select card_type into v_card_type
    from public.freeplay_card_metadata
    where room_id = p_room_id and card_id = p_card_id and effect in ('doigt', 'main-doigt');
    if v_card_type is null then raise exception 'Cette carte ne permet pas de remettre une excuse en cause.'; end if;
    if v_card_type = 'special' then
      if p_chosen_type not in ('item', 'place', 'character', 'monster', 'event') then
        raise exception 'Choisis le type demandé par cette carte fantaisiste.';
      end if;
      v_resolved_type := p_chosen_type;
    else
      v_resolved_type := v_card_type;
    end if;
    update public.freeplay_hands set action_cards = array_remove(action_cards, p_card_id) where player_id = v_player_id;
    insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
    values (p_room_id, v_player_id, p_card_id, 'action');
    update public.freeplay_rooms
    set game_state = jsonb_set(
          jsonb_set(
            jsonb_set(
              jsonb_set(v_state, '{phase}', '"master_challenge"'),
              '{requiredExcuseType}', to_jsonb(v_resolved_type)
            ),
            '{pendingChallengeCardId}', v_state->'activeExcuseCardId'
          ),
          '{pendingChallengeMasterId}', to_jsonb(v_master_id::text)
        ),
        version = version + 1
    where id = p_room_id;

  elsif p_action in ('answer_challenge', 'fail_challenge') then
    if v_state->>'phase' <> 'master_challenge' or v_state->>'currentPlayerId' <> v_player_id::text then
      raise exception 'Cette remise en cause ne te concerne pas.';
    end if;
    v_required_type := v_state->>'requiredExcuseType';
    select excuse_cards into v_excuse_cards from public.freeplay_hands where player_id = v_player_id for update;
    if p_action = 'answer_challenge' then
      if p_card_id is null or not (p_card_id = any(v_excuse_cards)) then raise exception 'Choisis une carte Excuse de ta main.'; end if;
      select card_type into v_card_type
      from public.freeplay_card_metadata where room_id = p_room_id and card_id = p_card_id and deck_kind = 'excuse';
      if v_card_type is null then raise exception 'Métadonnées de carte introuvables pour cette salle.'; end if;
      if v_card_type = 'special' then
        if p_chosen_type not in ('item', 'place', 'character', 'monster', 'event') then
          raise exception 'Choisis le type représenté par cette excuse fantaisiste.';
        end if;
        v_resolved_type := p_chosen_type;
      else
        v_resolved_type := v_card_type;
      end if;
      if v_resolved_type <> v_required_type then raise exception 'Cette excuse ne correspond pas au type demandé.'; end if;
      update public.freeplay_hands set excuse_cards = array_remove(excuse_cards, p_card_id) where player_id = v_player_id;
      insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
      values (p_room_id, v_player_id, p_card_id, 'excuse');
      update public.freeplay_rooms
      set game_state = jsonb_set(
            jsonb_set(
              jsonb_set(v_state, '{phase}', '"master_player_accuse"'),
              '{activeExcuseCardId}', to_jsonb(p_card_id::text)
            ),
            '{activeExcuseType}', to_jsonb(v_resolved_type)
          ),
          version = version + 1
      where id = p_room_id;
    else
      if exists (
        select 1
        from unnest(v_excuse_cards) as cards(card_id)
        join public.freeplay_card_metadata metadata on metadata.room_id = p_room_id and metadata.card_id = cards.card_id
        where metadata.card_type in ('special', v_required_type)
      ) then
        raise exception 'Tu as encore une excuse qui peut répondre à cette remise en cause.';
      end if;
      v_card_id := nullif(v_state->>'pendingChallengeCardId', 'null')::uuid;
      if v_card_id is not null then
        insert into public.freeplay_discarded_cards (room_id, player_id, card_id, deck_kind)
        values (p_room_id, v_player_id, v_card_id, 'excuse');
        delete from public.freeplay_played_cards
        where room_id = p_room_id and card_id = v_card_id and deck_kind = 'excuse';
      end if;
      update public.freeplay_rooms
      set game_state = jsonb_set(
            jsonb_set(
              jsonb_set(v_state, '{phase}', '"master_adjustment"'),
              '{activeExcuseCardId}', 'null'
            ),
            '{activeExcuseType}', 'null'
          ),
          version = version + 1
      where id = p_room_id;
    end if;

  elsif p_action = 'interrupt' then
    if v_state->>'phase' <> 'master_interaction'
      or v_player_id = v_master_id
      or v_player_id::text = v_state->>'currentPlayerId' then
      raise exception 'Seul un autre joueur peut interrompre cette excuse.';
    end if;
    select action_cards, excuse_cards into v_action_cards, v_excuse_cards
    from public.freeplay_hands where player_id = v_player_id for update;
    if p_card_id is null or not (p_card_id = any(v_action_cards))
      or not public.freeplay_yes_is_interrupt_action(p_room_id, p_card_id) then
      raise exception 'Choisis une carte Interruption de ta main.';
    end if;
    if p_excuse_card_id is null or not (p_excuse_card_id = any(v_excuse_cards)) then
      raise exception 'Choisis une carte Excuse pour interrompre.';
    end if;
    select card_type into v_card_type
    from public.freeplay_card_metadata
    where room_id = p_room_id and card_id = p_excuse_card_id and deck_kind = 'excuse';
    if v_card_type = 'special' then
      if p_chosen_type not in ('item', 'place', 'character', 'monster', 'event') then
        raise exception 'Choisis le type représenté par cette excuse fantaisiste.';
      end if;
      v_resolved_type := p_chosen_type;
    else
      v_resolved_type := v_card_type;
    end if;
    if v_resolved_type is distinct from v_state->>'activeExcuseType' then
      raise exception 'L’excuse d’interruption doit correspondre au type contesté.';
    end if;
    update public.freeplay_hands set action_cards = array_remove(action_cards, p_card_id) where player_id = v_player_id;
    insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
    values (p_room_id, v_player_id, p_card_id, 'action');
    update public.freeplay_rooms
    set game_state = jsonb_set(
          jsonb_set(
            jsonb_set(
              jsonb_set(v_state, '{phase}', '"master_interrupt_silence"'),
              '{pendingInterruptPlayerId}', to_jsonb(v_player_id::text)
            ),
            '{pendingInterruptActionCardId}', to_jsonb(p_card_id::text)
          ),
          '{pendingInterruptExcuseCardId}', to_jsonb(p_excuse_card_id::text)
        ),
        version = version + 1
    where id = p_room_id;

  elsif p_action = 'silence' then
    if v_state->>'phase' <> 'master_interrupt_silence' or v_player_id <> v_master_id then
      raise exception 'Seul le Maître peut faire taire cette interruption.';
    end if;
    select action_cards into v_action_cards from public.freeplay_hands where player_id = v_player_id for update;
    if p_card_id is null or not (p_card_id = any(v_action_cards))
      or not public.freeplay_yes_is_interrupt_action(p_room_id, p_card_id) then
      raise exception 'Utilise une carte Interruption pour faire taire l’autre joueur.';
    end if;
    v_interrupt_player_id := (v_state->>'pendingInterruptPlayerId')::uuid;
    v_card_id := (v_state->>'pendingInterruptActionCardId')::uuid;
    update public.freeplay_hands set action_cards = array_remove(action_cards, p_card_id) where player_id = v_player_id;
    insert into public.freeplay_discarded_cards (room_id, player_id, card_id, deck_kind)
    values (p_room_id, v_player_id, p_card_id, 'action');
    insert into public.freeplay_discarded_cards (room_id, player_id, card_id, deck_kind)
    values (p_room_id, v_interrupt_player_id, v_card_id, 'action');
    delete from public.freeplay_played_cards
    where room_id = p_room_id and player_id = v_interrupt_player_id and card_id = v_card_id and deck_kind = 'action';
    update public.freeplay_rooms
    set game_state = jsonb_set(
          jsonb_set(
            jsonb_set(
              jsonb_set(v_state, '{phase}', '"master_interaction"'),
              '{pendingInterruptPlayerId}', 'null'
            ),
            '{pendingInterruptActionCardId}', 'null'
          ),
          '{pendingInterruptExcuseCardId}', 'null'
        ),
        version = version + 1
    where id = p_room_id;

  elsif p_action = 'complete_interrupt' then
    if v_state->>'phase' <> 'master_interrupt_silence'
      or v_state->>'pendingInterruptPlayerId' <> v_player_id::text then
      raise exception 'Cette interruption ne t’appartient pas.';
    end if;
    v_excuse_card_id := nullif(v_state->>'pendingInterruptExcuseCardId', 'null')::uuid;
    select excuse_cards into v_excuse_cards from public.freeplay_hands where player_id = v_player_id for update;
    if v_excuse_card_id is null or not (v_excuse_card_id = any(v_excuse_cards)) then
      raise exception 'La carte Excuse choisie ne fait plus partie de ta main.';
    end if;
    update public.freeplay_hands set excuse_cards = array_remove(excuse_cards, v_excuse_card_id) where player_id = v_player_id;
    insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
    values (p_room_id, v_player_id, v_excuse_card_id, 'excuse');
    update public.freeplay_rooms
    set game_state = jsonb_set(
          jsonb_set(
            jsonb_set(v_state, '{phase}', '"master_interruption_response"'),
            '{activeExcuseCardId}', to_jsonb(v_excuse_card_id::text)
          ),
          '{activeExcuseType}', v_state->'activeExcuseType'
        ),
        version = version + 1
    where id = p_room_id;

  elsif p_action in ('counter_interrupt', 'accept_interrupt') then
    if v_state->>'phase' <> 'master_interruption_response'
      or v_state->>'currentPlayerId' <> v_player_id::text then
      raise exception 'Cette interruption ne te concerne pas.';
    end if;
    if p_action = 'counter_interrupt' then
      select excuse_cards into v_excuse_cards from public.freeplay_hands where player_id = v_player_id for update;
      if p_card_id is null or not (p_card_id = any(v_excuse_cards)) then raise exception 'Choisis une carte Excuse de ta main.'; end if;
      select card_type into v_card_type
      from public.freeplay_card_metadata where room_id = p_room_id and card_id = p_card_id and deck_kind = 'excuse';
      if v_card_type = 'special' then
        if p_chosen_type not in ('item', 'place', 'character', 'monster', 'event') then
          raise exception 'Choisis le type représenté par cette excuse fantaisiste.';
        end if;
        v_resolved_type := p_chosen_type;
      else
        v_resolved_type := v_card_type;
      end if;
      if v_resolved_type is distinct from v_state->>'activeExcuseType' then
        raise exception 'L’excuse doit correspondre au type contesté.';
      end if;
      update public.freeplay_hands set excuse_cards = array_remove(excuse_cards, p_card_id) where player_id = v_player_id;
      insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
      values (p_room_id, v_player_id, p_card_id, 'excuse');
      update public.freeplay_rooms
      set game_state = jsonb_set(
            jsonb_set(v_state, '{phase}', '"master_player_accuse"'),
            '{activeExcuseCardId}', to_jsonb(p_card_id::text)
          ),
          version = version + 1
      where id = p_room_id;
    else
      update public.freeplay_rooms
      set game_state = jsonb_set(
            jsonb_set(
              jsonb_set(v_state, '{phase}', '"master_adjustment"'),
              '{activeExcuseCardId}', 'null'
            ),
            '{activeExcuseType}', 'null'
          ),
          version = version + 1
      where id = p_room_id;
    end if;

  elsif p_action = 'player_accuse' then
    if v_state->>'phase' not in ('master_interaction', 'master_player_accuse')
      or v_state->>'currentPlayerId' <> v_player_id::text then
      raise exception 'Tu ne peux pas accuser un joueur maintenant.';
    end if;
    select id into v_target_id
    from public.freeplay_players
    where id = p_target_player_id and room_id = p_room_id and left_at is null;
    if v_target_id is null or v_target_id = v_player_id then raise exception 'Choisis un autre joueur présent dans la salle.'; end if;
    select action_cards into v_action_cards from public.freeplay_hands where player_id = v_player_id for update;
    if p_card_id is null or not (p_card_id = any(v_action_cards)) then raise exception 'Choisis une carte Action Rejeter la faute.'; end if;
    select card_type into v_card_type
    from public.freeplay_card_metadata
    where room_id = p_room_id and card_id = p_card_id and effect in ('doigt', 'main-doigt');
    if v_card_type is null then raise exception 'Cette carte ne permet pas d’accuser un joueur.'; end if;
    if v_card_type = 'special' then
      if p_chosen_type not in ('item', 'place', 'character', 'monster', 'event') then
        raise exception 'Choisis le type demandé par cette carte fantaisiste.';
      end if;
      v_resolved_type := p_chosen_type;
    else
      v_resolved_type := v_card_type;
    end if;
    if v_target_id = v_master_id then
      update public.freeplay_rooms
      set game_state = jsonb_set(
            jsonb_set(v_state, '{phase}', '"master_adjustment"'),
            '{requiredExcuseType}', 'null'
          ),
          version = version + 1
      where id = p_room_id;
    else
      update public.freeplay_hands set action_cards = array_remove(action_cards, p_card_id) where player_id = v_player_id;
      insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
      values (p_room_id, v_player_id, p_card_id, 'action');
      update public.freeplay_players
      set is_overlord = (id = v_player_id)
      where room_id = p_room_id and left_at is null;
      update public.freeplay_rooms
      set game_state = jsonb_set(
            jsonb_set(
              jsonb_set(
                jsonb_set(v_state, '{phase}', '"master_draw"'),
                '{currentMasterId}', to_jsonb(v_player_id::text)
              ),
              '{currentPlayerId}', to_jsonb(v_target_id::text)
            ),
            '{requiredExcuseType}', to_jsonb(v_resolved_type)
          ),
          version = version + 1
      where id = p_room_id;
    end if;

  elsif p_action = 'ask_mercy' then
    if v_state->>'phase' <> 'master_adjustment' or v_state->>'currentPlayerId' <> v_player_id::text then
      raise exception 'Tu ne peux pas demander la pitié maintenant.';
    end if;
    select action_cards into v_action_cards from public.freeplay_hands where player_id = v_player_id for update;
    if p_card_id is null or not (p_card_id = any(v_action_cards))
      or public.freeplay_yes_action_has_skulls(p_room_id, p_card_id) is distinct from false then
      raise exception 'Utilise une carte Action sans crâne pour demander la pitié.';
    end if;
    update public.freeplay_hands set action_cards = array_remove(action_cards, p_card_id) where player_id = v_player_id;
    insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
    values (p_room_id, v_player_id, p_card_id, 'action');
    update public.freeplay_rooms
    set game_state = jsonb_set(v_state, '{phase}', '"master_mercy_response"'),
        version = version + 1
    where id = p_room_id;

  elsif p_action in ('grant_mercy', 'deny_mercy', 'award_stare') then
    if v_state->>'phase' not in ('master_adjustment', 'master_mercy_response') or v_player_id <> v_master_id then
      raise exception 'Seul le Maître peut décider de la pitié ou d’un Regard qui tue.';
    end if;
    if p_action = 'grant_mercy' and v_state->>'phase' <> 'master_mercy_response' then
      raise exception 'Aucune demande de pitié n’est en attente.';
    elsif p_action = 'deny_mercy' and v_state->>'phase' <> 'master_mercy_response' then
      raise exception 'Aucune demande de pitié n’est en attente.';
    elsif p_action = 'award_stare' and v_state->>'phase' <> 'master_adjustment' then
      raise exception 'Un joueur a déjà demandé la pitié.';
    end if;
    if p_action in ('deny_mercy', 'award_stare') then
      if p_action = 'deny_mercy' then
        select action_cards into v_action_cards from public.freeplay_hands where player_id = v_player_id for update;
        if p_card_id is null or not (p_card_id = any(v_action_cards))
          or public.freeplay_yes_action_has_skulls(p_room_id, p_card_id) is distinct from false then
          raise exception 'Utilise une carte Action sans crâne pour refuser la pitié.';
        end if;
        update public.freeplay_hands set action_cards = array_remove(action_cards, p_card_id) where player_id = v_player_id;
        insert into public.freeplay_played_cards (room_id, player_id, card_id, deck_kind)
        values (p_room_id, v_player_id, p_card_id, 'action');
      end if;
      v_target_id := (v_state->>'currentPlayerId')::uuid;
      update public.freeplay_players set watch_count = watch_count + 1 where id = v_target_id
      returning watch_count into v_watch_count;
      if v_watch_count >= 3 then
        select array_agg(winners.id) into v_winner_ids
        from (
          select p.id, count(pc.id) as excuse_count
          from public.freeplay_players p
          left join public.freeplay_played_cards pc
            on pc.room_id = p_room_id and pc.player_id = p.id and pc.deck_kind = 'excuse'
            and not (coalesce(v_state->'missionCardIds', '[]'::jsonb) @> jsonb_build_array(pc.card_id::text))
          where p.room_id = p_room_id and p.left_at is null and p.watch_count < 3
          group by p.id
        ) winners
        where winners.excuse_count = (
          select max(counts.excuse_count)
          from (
            select count(pc.id) as excuse_count
            from public.freeplay_players p
            left join public.freeplay_played_cards pc
              on pc.room_id = p_room_id and pc.player_id = p.id and pc.deck_kind = 'excuse'
              and not (coalesce(v_state->'missionCardIds', '[]'::jsonb) @> jsonb_build_array(pc.card_id::text))
            where p.room_id = p_room_id and p.left_at is null and p.watch_count < 3
            group by p.id
          ) counts
        );
        update public.freeplay_rooms
        set game_state = jsonb_set(
              jsonb_set(v_state, '{phase}', '"finished"'),
              '{winnerPlayerIds}', coalesce(to_jsonb(v_winner_ids), '[]'::jsonb)
            ),
            status = 'finished',
            version = version + 1
        where id = p_room_id;
        return;
      end if;
    end if;
    update public.freeplay_rooms
    set game_state = jsonb_set(
          jsonb_set(
            jsonb_set(v_state, '{phase}', '"master_accuse"'),
            '{currentPlayerId}', 'null'
          ),
          '{requiredExcuseType}', 'null'
        ),
        version = version + 1
    where id = p_room_id;

  else
    raise exception 'Action inconnue pour ce mode.';
  end if;
end;
$$;

create or replace function public.freeplay_brief_submit_story(
  p_room_id uuid,
  p_card_ids uuid[],
  p_story_text text
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_player_id uuid;
  v_state jsonb;
  v_action_cards uuid[];
  v_excuse_cards uuid[];
  v_card_id uuid;
  v_player_count integer;
  v_submitted_count integer;
begin
  if auth.uid() is null then raise exception 'Connecte-toi pour envoyer ton histoire.'; end if;
  if p_card_ids is null or cardinality(p_card_ids) <> 6 then
    raise exception 'Sélectionne exactement six cartes pour ton histoire.';
  end if;
  if (select count(distinct selected.card_id) from unnest(p_card_ids) as selected(card_id)) <> 6 then
    raise exception 'Une même carte ne peut pas être sélectionnée deux fois.';
  end if;
  if p_story_text is null or char_length(btrim(p_story_text)) not between 1 and 1200 then
    raise exception 'L’histoire doit contenir entre 1 et 1200 caractères.';
  end if;

  select game_state into v_state
  from public.freeplay_rooms
  where id = p_room_id and game_mode = 'brief'
  for update;
  if not found then raise exception 'Cette salle n’est pas en mode En bref.'; end if;
  if v_state->>'phase' <> 'story_selection' then
    raise exception 'La sélection des histoires est terminée.';
  end if;

  select id into v_player_id
  from public.freeplay_players
  where room_id = p_room_id and user_id = auth.uid() and left_at is null;
  if v_player_id is null then raise exception 'Tu ne fais pas partie de cette salle.'; end if;
  if exists (
    select 1 from public.freeplay_guided_stories
    where room_id = p_room_id and player_id = v_player_id
  ) then raise exception 'Ton histoire a déjà été envoyée.'; end if;

  select action_cards, excuse_cards into v_action_cards, v_excuse_cards
  from public.freeplay_hands where player_id = v_player_id for update;
  foreach v_card_id in array p_card_ids loop
    if v_card_id = any(v_action_cards) then
      v_action_cards := array_remove(v_action_cards, v_card_id);
    elsif v_card_id = any(v_excuse_cards) then
      v_excuse_cards := array_remove(v_excuse_cards, v_card_id);
    else
      raise exception 'Une carte sélectionnée ne fait pas partie de ta main.';
    end if;
  end loop;

  perform set_config('osdt.brief_action', 'on', true);
  update public.freeplay_hands
  set action_cards = v_action_cards, excuse_cards = v_excuse_cards
  where player_id = v_player_id;

  insert into public.freeplay_guided_stories (room_id, player_id, card_ids, story_text)
  values (p_room_id, v_player_id, p_card_ids, btrim(p_story_text));

  select count(*) into v_player_count
  from public.freeplay_players
  where room_id = p_room_id and left_at is null;
  select count(*) into v_submitted_count
  from public.freeplay_guided_stories where room_id = p_room_id;

  update public.freeplay_rooms
  set game_state = case when v_submitted_count = v_player_count
        then jsonb_set(game_state, '{phase}', '"story_vote"')
        else game_state
      end,
      version = version + 1
  where id = p_room_id;
end;
$$;

create or replace function public.freeplay_brief_vote(
  p_room_id uuid,
  p_story_player_id uuid
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_player_id uuid;
  v_state jsonb;
  v_player_count integer;
  v_vote_count integer;
  v_max_votes integer;
  v_winners jsonb;
begin
  if auth.uid() is null then raise exception 'Connecte-toi pour voter.'; end if;

  select game_state into v_state
  from public.freeplay_rooms
  where id = p_room_id and game_mode = 'brief'
  for update;
  if not found then raise exception 'Cette salle n’est pas en mode En bref.'; end if;
  if v_state->>'phase' <> 'story_vote' then raise exception 'Le vote n’est pas ouvert.'; end if;

  select id into v_player_id
  from public.freeplay_players
  where room_id = p_room_id and user_id = auth.uid() and left_at is null;
  if v_player_id is null then raise exception 'Tu ne fais pas partie de cette salle.'; end if;
  if v_player_id = p_story_player_id then raise exception 'Tu ne peux pas voter pour ta propre histoire.'; end if;
  if not exists (
    select 1 from public.freeplay_guided_stories
    where room_id = p_room_id and player_id = p_story_player_id
  ) then raise exception 'Cette histoire n’est pas disponible pour le vote.'; end if;

  if exists (
    select 1 from public.freeplay_guided_votes
    where room_id = p_room_id and voter_id = v_player_id
  ) then raise exception 'Tu as déjà voté.'; end if;
  insert into public.freeplay_guided_votes (room_id, voter_id, story_player_id)
  values (p_room_id, v_player_id, p_story_player_id);

  select count(*) into v_player_count from public.freeplay_players
  where room_id = p_room_id and left_at is null;
  select count(*) into v_vote_count from public.freeplay_guided_votes v
  join public.freeplay_players p on p.id = v.voter_id
  where v.room_id = p_room_id and p.left_at is null;

  if v_vote_count = v_player_count then
    select max(vote_count) into v_max_votes
    from (
      select count(*) as vote_count
      from public.freeplay_guided_votes v
      join public.freeplay_players p on p.id = v.voter_id
      where v.room_id = p_room_id and p.left_at is null
      group by v.story_player_id
    ) tally;
    select jsonb_agg(player_id order by player_id) into v_winners
    from (
      select v.story_player_id::text as player_id
      from public.freeplay_guided_votes v
      join public.freeplay_players p on p.id = v.voter_id
      where v.room_id = p_room_id and p.left_at is null
      group by v.story_player_id
      having count(*) = v_max_votes
    ) tied;

    update public.freeplay_rooms
    set game_state = jsonb_set(
          jsonb_set(game_state, '{phase}', '"finished"'),
          '{winnerPlayerIds}', coalesce(v_winners, '[]'::jsonb)
        ),
        status = 'finished',
        version = version + 1
    where id = p_room_id;
  else
    update public.freeplay_rooms
    set version = version + 1
    where id = p_room_id;
  end if;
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
  v_player_id uuid;
  v_game_mode text;
  v_game_settings jsonb;
  v_game_state jsonb;
  v_public_state jsonb;
  v_my_story jsonb;
  v_has_voted boolean := false;
  v_submitted_count integer := 0;
  v_public_stories jsonb := '[]'::jsonb;
begin
  v_snapshot := public.freeplay_get_snapshot(p_room_id);
  v_player_id := (v_snapshot->>'player_id')::uuid;

  select game_mode, game_settings, game_state
  into v_game_mode, v_game_settings, v_game_state
  from public.freeplay_rooms where id = p_room_id;

  select jsonb_build_object(
    'player_id', player_id,
    'card_ids', to_jsonb(card_ids),
    'story_text', story_text
  ) into v_my_story
  from public.freeplay_guided_stories
  where room_id = p_room_id and player_id = v_player_id;

  select count(*) into v_submitted_count
  from public.freeplay_guided_stories where room_id = p_room_id;

  select exists (
    select 1 from public.freeplay_guided_votes
    where room_id = p_room_id and voter_id = v_player_id
  ) into v_has_voted;

  if v_game_state->>'phase' in ('story_vote', 'finished') then
    select coalesce(jsonb_agg(jsonb_build_object(
      'player_id', s.player_id,
      'card_ids', to_jsonb(s.card_ids),
      'story_text', s.story_text
    ) order by p.created_at, p.id), '[]'::jsonb)
    into v_public_stories
    from public.freeplay_guided_stories s
    join public.freeplay_players p on p.id = s.player_id
    where s.room_id = p_room_id;
  end if;

  v_public_state := v_game_state - 'votes';
  if v_game_mode = 'brief' and v_game_state->>'phase' in ('story_selection', 'story_vote') then
    v_public_state := (v_game_state - 'votes' - 'submittedPlayerIds') || jsonb_build_object(
      'submittedCount', v_submitted_count,
      'myStorySubmitted', v_my_story is not null
    );
    if v_game_state->>'phase' = 'story_vote' then
      v_public_state := v_public_state || jsonb_build_object(
        'hasVoted', v_has_voted
      );
    end if;
  end if;

  return v_snapshot || jsonb_build_object(
    'game_mode', v_game_mode,
    'game_settings', v_game_settings,
    'game_state', v_public_state,
    'my_guided_story', v_my_story,
    'guided_stories', v_public_stories
  );
end;
$$;

revoke all on function public.freeplay_brief_submit_story(uuid, uuid[], text) from public, anon;
revoke all on function public.freeplay_brief_vote(uuid, uuid) from public, anon;
revoke all on function public.freeplay_get_game_snapshot(uuid) from public, anon;
revoke all on function public.freeplay_yes_draw_card(uuid, text) from public, anon, authenticated;
revoke all on function public.freeplay_yes_advance_turn(uuid, uuid, uuid, uuid) from public, anon, authenticated;
revoke all on function public.freeplay_create_room_with_mode_and_catalog(text, uuid[], uuid[], uuid[], text, jsonb, jsonb) from public, anon;
revoke all on function public.freeplay_yes_is_finger_action(uuid, uuid) from public, anon, authenticated;
revoke all on function public.freeplay_yes_is_interrupt_action(uuid, uuid) from public, anon, authenticated;
revoke all on function public.freeplay_yes_action_has_skulls(uuid, uuid) from public, anon, authenticated;
revoke all on function public.freeplay_yes_is_swap_action(uuid, uuid) from public, anon, authenticated;
revoke all on function public.freeplay_yes_is_discard_actions(uuid, uuid) from public, anon, authenticated;
revoke all on function public.freeplay_yes_overlord_action(uuid, text, uuid, uuid, uuid) from public, anon;
revoke all on function public.freeplay_yes_master_action(uuid, text, uuid, uuid, uuid, text, uuid[]) from public, anon;
revoke all on function public.freeplay_guard_brief_mode_mutation() from public, anon, authenticated;
revoke all on function public.freeplay_guard_guided_player_mutation() from public, anon, authenticated;
grant execute on function public.freeplay_brief_submit_story(uuid, uuid[], text) to authenticated;
grant execute on function public.freeplay_brief_vote(uuid, uuid) to authenticated;
grant execute on function public.freeplay_yes_overlord_action(uuid, text, uuid, uuid, uuid) to authenticated;
grant execute on function public.freeplay_yes_master_action(uuid, text, uuid, uuid, uuid, text, uuid[]) to authenticated;
grant execute on function public.freeplay_get_game_snapshot(uuid) to authenticated;
grant execute on function public.freeplay_create_room_with_mode_and_catalog(text, uuid[], uuid[], uuid[], text, jsonb, jsonb) to authenticated;
