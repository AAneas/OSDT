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
