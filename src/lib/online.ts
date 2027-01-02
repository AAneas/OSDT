import type { RealtimeChannel } from '@supabase/supabase-js'
import type { Card, DeckKind } from '../data/cards'
import type { GameMode, GameModeSettings, GameModeState } from '../data/gameModes'
import { ensureAnonymousSession, getSupabase } from './supabase'

export type GuidedStory = {
  playerId: string
  cardIds: string[]
  storyText: string
}

export type OnlineSnapshot = {
  roomId: string
  code: string
  myPlayerId: string
  players: Array<{ id: string; nickname: string; isOverlord: boolean; watchCount: number; isConnected: boolean }>
  board: Array<{ id: string; playerId: string; cardId: string; deckKind: DeckKind; targetPlayerId: string | null; isArchived: boolean }>
  hand: { actions: string[]; excuses: string[]; stares: string[] }
  cardIds: string[]
  version: number
  mode: GameMode
  modeSettings: GameModeSettings
  modeState: GameModeState
  guidedStories: GuidedStory[]
  myGuidedStory: GuidedStory | null
}

type RpcSnapshot = {
  room_id: string
  join_code: string
  player_id: string
  players: Array<{ id: string; nickname: string; is_overlord: boolean; watch_count: number; is_connected: boolean }>
  board: Array<{ id: string; player_id: string; card_id: string; deck_kind: DeckKind; target_player_id: string | null; is_archived: boolean }>
  hand: { actions: string[]; excuses: string[]; stares: string[] }
  card_ids?: string[]
  version: number
  game_mode: GameMode
  game_settings: GameModeSettings
  game_state: GameModeState
  guided_stories?: Array<{ player_id: string; card_ids: string[]; story_text: string }>
  my_guided_story?: { player_id: string; card_ids: string[]; story_text: string } | null
}

function normalizeSnapshot(value: RpcSnapshot): OnlineSnapshot {
  return {
    roomId: value.room_id,
    code: value.join_code,
    myPlayerId: value.player_id,
    players: value.players.map((player) => ({
      id: player.id,
      nickname: player.nickname,
      isOverlord: player.is_overlord,
      watchCount: player.watch_count,
      isConnected: player.is_connected,
    })),
    board: value.board.map((card) => ({
      id: card.id,
      playerId: card.player_id,
      cardId: card.card_id,
      deckKind: card.deck_kind,
      targetPlayerId: card.target_player_id,
      isArchived: Boolean(card.is_archived),
    })),
    hand: value.hand,
    cardIds: value.card_ids ?? [],
    version: value.version,
    mode: value.game_mode,
    modeSettings: value.game_settings,
    modeState: value.game_state,
    guidedStories: (value.guided_stories ?? []).map((story) => ({
      playerId: story.player_id,
      cardIds: story.card_ids,
      storyText: story.story_text,
    })),
    myGuidedStory: value.my_guided_story
      ? {
          playerId: value.my_guided_story.player_id,
          cardIds: value.my_guided_story.card_ids,
          storyText: value.my_guided_story.story_text,
        }
      : null,
  }
}

async function snapshot(roomId: string) {
  await ensureAnonymousSession()
  const { data, error } = await getSupabase().rpc('freeplay_get_game_snapshot', { p_room_id: roomId })
  if (error) throw error
  return normalizeSnapshot(data as RpcSnapshot)
}

export async function createOnlineRoom(
  nickname: string,
  actions: Card[],
  excuses: Card[],
  stares: Card[],
  mode: GameMode,
  settings: GameModeSettings,
) {
  await ensureAnonymousSession()
  const { data, error } = await getSupabase().rpc('freeplay_create_room_with_mode_and_catalog', {
    p_nickname: nickname,
    p_action_cards: actions.map((card) => card.id),
    p_excuse_cards: excuses.map((card) => card.id),
    p_stare_cards: stares.map((card) => card.id),
    p_game_mode: mode,
    p_game_settings: settings,
    p_card_metadata: [...actions, ...excuses].map((card) => ({
      id: card.id,
      deckKind: card.deckKind,
      type: card.type,
      effect: card.effect ?? null,
      hasSkulls: card.hasSkulls ?? false,
    })),
  })
  if (error) throw error
  return snapshot(data as string)
}

export async function startOnlineGuidedGame(roomId: string) {
  await ensureAnonymousSession()
  const { error } = await getSupabase().rpc('freeplay_start_guided_game', {
    p_room_id: roomId,
  })
  if (error) throw error
}

export async function submitOnlineBriefStory(roomId: string, cardIds: string[], storyText: string) {
  await ensureAnonymousSession()
  const { error } = await getSupabase().rpc('freeplay_brief_submit_story', {
    p_room_id: roomId,
    p_card_ids: cardIds,
    p_story_text: storyText,
  })
  if (error) throw error
}

export async function voteOnlineBriefStory(roomId: string, storyPlayerId: string) {
  await ensureAnonymousSession()
  const { error } = await getSupabase().rpc('freeplay_brief_vote', {
    p_room_id: roomId,
    p_story_player_id: storyPlayerId,
  })
  if (error) throw error
}

export async function playOnlineYesOverlordAction(
  roomId: string,
  action: 'choose_first_turn' | 'play_excuse' | 'accuse' | 'accuse_without_card' | 'review_continue' | 'review_allow' | 'interrupt' | 'swap_hands' | 'discard_actions' | 'last_chance_ask' | 'last_chance_pass' | 'last_chance_accept' | 'last_chance_decline' | 'stare',
  targetPlayerId?: string,
  cardId?: string,
  excuseCardId?: string,
) {
  await ensureAnonymousSession()
  const { error } = await getSupabase().rpc('freeplay_yes_overlord_action', {
    p_room_id: roomId,
    p_action: action,
    p_target_player_id: targetPlayerId ?? null,
    p_card_id: cardId ?? null,
    p_excuse_card_id: excuseCardId ?? null,
  })
  if (error) throw error
}

export async function playOnlineYesMasterAction(
  roomId: string,
  action: 'start_mission' | 'accuse' | 'choose_next' | 'prepare_turn' | 'play_excuse' | 'challenge' | 'answer_challenge' | 'fail_challenge' | 'interrupt' | 'silence' | 'complete_interrupt' | 'counter_interrupt' | 'accept_interrupt' | 'player_accuse' | 'ask_mercy' | 'grant_mercy' | 'deny_mercy' | 'award_stare',
  targetPlayerId?: string,
  cardId?: string,
  chosenType?: 'item' | 'place' | 'character' | 'monster' | 'event',
  actionCardIds: string[] = [],
  excuseCardId?: string,
) {
  await ensureAnonymousSession()
  const { error } = await getSupabase().rpc('freeplay_yes_master_action', {
    p_room_id: roomId,
    p_action: action,
    p_target_player_id: targetPlayerId ?? null,
    p_card_id: cardId ?? null,
    p_excuse_card_id: excuseCardId ?? null,
    p_chosen_type: chosenType ?? null,
    p_action_card_ids: actionCardIds,
  })
  if (error) throw error
}

export async function playOnlineNoOverlordAction(
  roomId: string,
  action: 'choose_mission' | 'choose_alliance' | 'hero_play_excuse' | 'hero_use_ally' | 'hero_pass' | 'gm_play_trap' | 'gm_play_enemy' | 'gm_refill' | 'gm_stare' | 'gm_pass' | 'resolution_continue',
  targetPlayerId?: string,
  cardId?: string,
  excuseCardId?: string,
  chosenType?: 'item' | 'place' | 'character' | 'monster' | 'event',
  secondCardId?: string,
) {
  await ensureAnonymousSession()
  const { error } = await getSupabase().rpc('freeplay_no_overlord_action', {
    p_room_id: roomId,
    p_action: action,
    p_target_player_id: targetPlayerId ?? null,
    p_card_id: cardId ?? null,
    p_excuse_card_id: excuseCardId ?? null,
    p_chosen_type: chosenType ?? null,
    p_second_card_id: secondCardId ?? null,
  })
  if (error) throw error
}

export async function playOnlineIAmOverlordAction(
  roomId: string,
  action: 'adversary_create_obstacle' | 'adversary_pass' | 'overlord_resolve' | 'overlord_recover' | 'overlord_interrupt' | 'overlord_resurrect' | 'overlord_swap' | 'overlord_snoop' | 'overlord_pass',
  targetPlayerId?: string,
  cardId?: string,
  excuseCardId?: string,
  chosenType?: 'item' | 'place' | 'character' | 'monster' | 'event',
  secondCardId?: string,
) {
  await ensureAnonymousSession()
  const { error } = await getSupabase().rpc('freeplay_i_am_overlord_action', {
    p_room_id: roomId,
    p_action: action,
    p_target_player_id: targetPlayerId ?? null,
    p_card_id: cardId ?? null,
    p_excuse_card_id: excuseCardId ?? null,
    p_chosen_type: chosenType ?? null,
    p_second_card_id: secondCardId ?? null,
  })
  if (error) throw error
}

export async function drawOnlineIAmOverlordCard(roomId: string) {
  await ensureAnonymousSession()
  const { error } = await getSupabase().rpc('freeplay_i_am_draw', {
    p_room_id: roomId,
  })
  if (error) throw error
}

export async function joinOnlineRoom(code: string, nickname: string) {
  await ensureAnonymousSession()
  const { data, error } = await getSupabase().rpc('freeplay_join_room', {
    p_join_code: code,
    p_nickname: nickname,
  })
  if (error) throw error
  return snapshot(data as string)
}

export const getOnlineSnapshot = snapshot

export async function drawOnlineCard(roomId: string, deckKind: DeckKind) {
  await ensureAnonymousSession()
  const { error } = await getSupabase().rpc('freeplay_draw_card', {
    p_room_id: roomId,
    p_deck_kind: deckKind,
  })
  if (error) throw error
}

export async function playOnlineCard(roomId: string, cardId: string, deckKind: DeckKind, targetPlayerId?: string) {
  await ensureAnonymousSession()
  const { error } = await getSupabase().rpc('freeplay_play_card', {
    p_room_id: roomId,
    p_card_id: cardId,
    p_deck_kind: deckKind,
    p_target_player_id: targetPlayerId ?? null,
  })
  if (error) throw error
}

export async function discardOnlineCard(roomId: string, cardId: string) {
  await ensureAnonymousSession()
  const { error } = await getSupabase().rpc('freeplay_discard_card', {
    p_room_id: roomId,
    p_card_id: cardId,
  })
  if (error) throw error
}

export async function renameOnlinePlayer(roomId: string, playerId: string, nickname: string) {
  await ensureAnonymousSession()
  const { error } = await getSupabase().rpc('freeplay_rename_player', {
    p_room_id: roomId,
    p_player_id: playerId,
    p_nickname: nickname,
  })
  if (error) throw error
}

export async function changeOnlineOverlord(roomId: string, playerId: string) {
  await ensureAnonymousSession()
  const { error } = await getSupabase().rpc('freeplay_change_overlord', {
    p_room_id: roomId,
    p_target_player_id: playerId,
  })
  if (error) throw error
}

export async function manageOnlinePlayedCard(roomId: string, playedCardId: string, action: 'discard' | 'return') {
  await ensureAnonymousSession()
  const { error } = await getSupabase().rpc('freeplay_manage_played_card', {
    p_room_id: roomId,
    p_played_card_id: playedCardId,
    p_action: action,
  })
  if (error) throw error
}

export async function archiveOnlinePlayedCards(roomId: string) {
  await ensureAnonymousSession()
  const { error } = await getSupabase().rpc('freeplay_archive_played_cards', {
    p_room_id: roomId,
  })
  if (error) throw error
}

export async function submitOnlineSuggestion(message: string, nickname: string | null, roomId: string | null) {
  await ensureAnonymousSession()
  const { error } = await getSupabase().rpc('freeplay_submit_suggestion', {
    p_message: message,
    p_nickname: nickname,
    p_room_id: roomId,
  })
  if (error) throw error
}

export async function leaveOnlineRoom(roomId: string) {
  await ensureAnonymousSession()
  const { error } = await getSupabase().rpc('freeplay_leave_room', { p_room_id: roomId })
  if (error) throw error
}

export async function pingOnlineRoom(roomId: string) {
  await ensureAnonymousSession()
  const { error } = await getSupabase().rpc('freeplay_ping', { p_room_id: roomId })
  if (error) throw error
}

export function subscribeToRoom(roomId: string, onChange: () => void): RealtimeChannel {
  const supabase = getSupabase()
  return supabase
    .channel(`freeplay:${roomId}`)
    .on('postgres_changes', {
      event: 'UPDATE',
      schema: 'public',
      table: 'freeplay_rooms',
      filter: `id=eq.${roomId}`,
    }, onChange)
    .on('postgres_changes', {
      event: '*',
      schema: 'public',
      table: 'freeplay_players',
      filter: `room_id=eq.${roomId}`,
    }, onChange)
    .on('postgres_changes', {
      event: '*',
      schema: 'public',
      table: 'freeplay_played_cards',
      filter: `room_id=eq.${roomId}`,
    }, onChange)
    .subscribe()
}
