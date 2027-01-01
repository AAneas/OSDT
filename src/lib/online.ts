import type { RealtimeChannel } from '@supabase/supabase-js'
import type { Card, DeckKind } from '../data/cards'
import { ensureAnonymousSession, getSupabase } from './supabase'

export type OnlineSnapshot = {
  roomId: string
  code: string
  myPlayerId: string
  players: Array<{ id: string; nickname: string; isOverlord: boolean; watchCount: number; isConnected: boolean }>
  board: Array<{ id: string; playerId: string; cardId: string; deckKind: DeckKind; targetPlayerId: string | null; isArchived: boolean }>
  hand: { actions: string[]; excuses: string[]; stares: string[] }
  version: number
}

type RpcSnapshot = {
  room_id: string
  join_code: string
  player_id: string
  players: Array<{ id: string; nickname: string; is_overlord: boolean; watch_count: number; is_connected: boolean }>
  board: Array<{ id: string; player_id: string; card_id: string; deck_kind: DeckKind; target_player_id: string | null; is_archived: boolean }>
  hand: { actions: string[]; excuses: string[]; stares: string[] }
  version: number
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
    version: value.version,
  }
}

async function snapshot(roomId: string) {
  await ensureAnonymousSession()
  const { data, error } = await getSupabase().rpc('freeplay_get_snapshot', { p_room_id: roomId })
  if (error) throw error
  return normalizeSnapshot(data as RpcSnapshot)
}

export async function createOnlineRoom(nickname: string, actions: Card[], excuses: Card[], stares: Card[]) {
  await ensureAnonymousSession()
  const { data, error } = await getSupabase().rpc('freeplay_create_room', {
    p_nickname: nickname,
    p_action_cards: actions.map((card) => card.id),
    p_excuse_cards: excuses.map((card) => card.id),
    p_stare_cards: stares.map((card) => card.id),
  })
  if (error) throw error
  return snapshot(data as string)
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
