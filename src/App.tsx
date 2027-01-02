import { useEffect, useMemo, useState, type CSSProperties, type DragEvent, type FormEvent, type MouseEvent } from 'react'
import './App.css'
import { ACTION_CARDS, EXCUSE_CARDS, LEGACY_ACTION_CARDS, LEGACY_EXCUSE_CARDS, STARE_CARDS, type Card, type DeckKind } from './data/cards'
import { GAME_MODES, type GameMode, type GameModeSettings, type GameModeState, type NonOverlordVariant } from './data/gameModes'
import { isSupabaseConfigured, prepareTabSession } from './lib/supabase'
import {
  createOnlineRoom,
  startOnlineGuidedGame,
  submitOnlineBriefStory,
  voteOnlineBriefStory,
  playOnlineYesOverlordAction,
  playOnlineYesMasterAction,
  playOnlineNoOverlordAction,
  playOnlineIAmOverlordAction,
  drawOnlineIAmOverlordCard,
  getOnlineSnapshot,
  joinOnlineRoom,
  playOnlineCard,
  drawOnlineCard,
  discardOnlineCard,
  leaveOnlineRoom,
  pingOnlineRoom,
  changeOnlineOverlord,
  manageOnlinePlayedCard,
  archiveOnlinePlayedCards,
  renameOnlinePlayer,
  submitOnlineSuggestion,
  subscribeToRoom,
  type GuidedStory,
  type OnlineSnapshot,
} from './lib/online'

type Player = {
  id: string
  nickname: string
  isOverlord: boolean
  watchCount: number
  isConnected: boolean
  actions: string[]
  excuses: string[]
  stares: string[]
}

type PlayedCard = {
  id: string
  playerId: string
  cardId: string
  deckKind: DeckKind
  targetPlayerId?: string | null
  isArchived?: boolean
}

type LocalGame = {
  id: string
  code: string
  players: Player[]
  board: PlayedCard[]
  actionDeck: string[]
  excuseDeck: string[]
  online: boolean
  mode: GameMode
  modeSettings: GameModeSettings
  modeState: GameModeState
  cardIds: string[]
  guidedStories: GuidedStory[]
  myGuidedStory: GuidedStory | null
}

type Screen = 'menu' | 'game'
type SelectedCard = { playerId: string; cardId: string; deckKind: DeckKind } | null
type BoardCardMenu = { entryId: string; left: number; top: number } | null
type ExcuseType = keyof typeof EXCUSE_TYPE_LABELS

const cardById = new Map([...ACTION_CARDS, ...EXCUSE_CARDS, ...STARE_CARDS, ...LEGACY_ACTION_CARDS, ...LEGACY_EXCUSE_CARDS].map((card) => [card.id, card]))
const LOCAL_GAME_KEY = 'osdt-freeplay-v1'
const ONLINE_ROOM_KEY = 'osdt-freeplay-online-room'
const CARD_TEXT_SIZE_KEY = 'osdt-card-text-size'
const ACTION_BACK_IMAGE_ID = '1I2VJzRS-gMWDWQoNSDjvXdCxaBco7fqY'
const EXCUSE_BACK_IMAGE_ID = '10Kf5frXfJh8xoRDGPcBj1AEyuP_yHaEY'
const EXCUSE_TYPE_LABELS = {
  item: 'Objet',
  place: 'Lieu',
  character: 'Personnage',
  monster: 'Monstre',
  event: 'Événement',
} as const

type BaseSetKey = 'red' | 'green'

function shuffled(ids: string[]) {
  const result = [...ids]
  for (let index = result.length - 1; index > 0; index -= 1) {
    const swap = Math.floor(Math.random() * (index + 1))
    ;[result[index], result[swap]] = [result[swap], result[index]]
  }
  return result
}

function isExcuseType(value: unknown): value is ExcuseType {
  return typeof value === 'string' && Object.hasOwn(EXCUSE_TYPE_LABELS, value)
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function stringArray(value: unknown): string[] {
  return Array.isArray(value) ? value.filter((item): item is string => typeof item === 'string') : []
}

function createLocalGame(nickname: string, actionCards: Card[], excuseCards: Card[]): LocalGame {
  const actions = shuffled(actionCards.map((card) => card.id))
  const excuses = shuffled(excuseCards.map((card) => card.id))
  const player: Player = {
    id: crypto.randomUUID(),
    nickname,
    isOverlord: false,
    watchCount: 0,
    isConnected: true,
    actions: actions.splice(0, 3),
    excuses: excuses.splice(0, 3),
    stares: [],
  }
  return {
    id: crypto.randomUUID(),
    code: '',
    players: [player],
    board: [],
    actionDeck: actions,
    excuseDeck: excuses,
    online: false,
    mode: 'freeplay',
    modeSettings: { excuseHandSize: 3, nonOverlordVariant: 'short' },
    modeState: { phase: 'freeplay' },
    cardIds: [],
    guidedStories: [],
    myGuidedStory: null,
  }
}

function fromOnlineSnapshot(snapshot: OnlineSnapshot): LocalGame {
  return {
    id: snapshot.roomId,
    code: snapshot.code,
    players: snapshot.players.map((player) => ({
      ...player,
      actions: player.id === snapshot.myPlayerId ? snapshot.hand.actions : [],
      excuses: player.id === snapshot.myPlayerId ? snapshot.hand.excuses : [],
      stares: player.id === snapshot.myPlayerId ? snapshot.hand.stares : [],
    })),
    board: snapshot.board,
    actionDeck: [],
    excuseDeck: [],
    online: true,
    mode: snapshot.mode,
    modeSettings: snapshot.modeSettings,
    modeState: snapshot.modeState,
    cardIds: snapshot.cardIds,
    guidedStories: snapshot.guidedStories,
    myGuidedStory: snapshot.myGuidedStory,
  }
}

function readLocalGame(): LocalGame | null {
  try {
    const saved = localStorage.getItem(LOCAL_GAME_KEY)
    if (!saved) return null
    const parsed: unknown = JSON.parse(saved)
    if (typeof parsed !== 'object' || parsed === null || !('players' in parsed) || !Array.isArray(parsed.players)) return null
    const savedGame = parsed as LocalGame
    const actionDeck = Array.isArray(savedGame.actionDeck) ? [...savedGame.actionDeck] : []
    const excuseDeck = Array.isArray(savedGame.excuseDeck) ? [...savedGame.excuseDeck] : []
    const players = savedGame.players.map((player) => {
      let actions = Array.isArray(player.actions) ? player.actions : []
      let excuses = Array.isArray(player.excuses) ? player.excuses : []
      if (player.isOverlord && actions.length === 0 && excuses.length === 0) {
        actions = actionDeck.splice(0, 3)
        excuses = excuseDeck.splice(0, 3)
      }
      return {
        ...player,
        isOverlord: false,
        actions,
        excuses,
        stares: [],
      }
    })
    return {
      ...savedGame,
      players,
      actionDeck,
      excuseDeck,
      mode: 'freeplay',
      modeSettings: { excuseHandSize: 3, nonOverlordVariant: 'short' },
      modeState: { phase: 'freeplay' },
      cardIds: [],
      guidedStories: [],
      myGuidedStory: null,
    }
  } catch {
    return null
  }
}

function App() {
  const [pendingRoomId] = useState(() => {
    prepareTabSession(ONLINE_ROOM_KEY)
    return sessionStorage.getItem(ONLINE_ROOM_KEY)
  })
  const [initialLocalGame] = useState(() => pendingRoomId ? null : readLocalGame())
  const [screen, setScreen] = useState<Screen>(initialLocalGame ? 'game' : 'menu')
  const [game, setGame] = useState<LocalGame | null>(initialLocalGame)
  const [myPlayerId, setMyPlayerId] = useState(initialLocalGame?.players[0]?.id ?? '')
  const [nickname, setNickname] = useState('')
  const [joinCode, setJoinCode] = useState('')
  const [selectedMode, setSelectedMode] = useState<GameMode>('freeplay')
  const [excuseHandSize, setExcuseHandSize] = useState(3)
  const [nonOverlordVariant, setNonOverlordVariant] = useState<NonOverlordVariant>('short')
  const [selectedSets, setSelectedSets] = useState<Record<BaseSetKey, boolean>>({ red: true, green: true })
  const [customCardOpen, setCustomCardOpen] = useState(false)
  const [customCardTitle, setCustomCardTitle] = useState('')
  const [customCardDescription, setCustomCardDescription] = useState('')
  const [customCardType, setCustomCardType] = useState('item')
  const [customCardImageUrl, setCustomCardImageUrl] = useState('')
  const [includeGreenSpecialActions, setIncludeGreenSpecialActions] = useState(false)
  const [selected, setSelected] = useState<SelectedCard>(null)
  const [briefSelectionIds, setBriefSelectionIds] = useState<string[]>([])
  const [briefStoryText, setBriefStoryText] = useState('')
  const [hoveredCardId, setHoveredCardId] = useState<string | null>(null)
  const [pinnedCardId, setPinnedCardId] = useState<string | null>(null)
  const [expandedCard, setExpandedCard] = useState<Card | null>(null)
  const [archivedCardsOpen, setArchivedCardsOpen] = useState(false)
  const [boardCardMenu, setBoardCardMenu] = useState<BoardCardMenu>(null)
  const [stareTargetId, setStareTargetId] = useState('')
  const [interruptExcuseId, setInterruptExcuseId] = useState('')
  const [masterDiscardActionIds, setMasterDiscardActionIds] = useState<string[]>([])
  const [masterInterruptActionId, setMasterInterruptActionId] = useState('')
  const [wildCardType, setWildCardType] = useState<'item' | 'place' | 'character' | 'monster' | 'event'>('item')
  const [allianceAllyId, setAllianceAllyId] = useState('')
  const [allianceEnemyId, setAllianceEnemyId] = useState('')
  const [noGmEnemyTarget, setNoGmEnemyTarget] = useState('')
  const [noGmStareTarget, setNoGmStareTarget] = useState('')
  const [iAmInterruptExcuseId, setIAmInterruptExcuseId] = useState('')
  const [cardTextSize, setCardTextSize] = useState(() => {
    const saved = Number(localStorage.getItem(CARD_TEXT_SIZE_KEY))
    return Number.isInteger(saved) && saved >= 12 && saved <= 24 ? saved : 16
  })
  const [roomPanelOpen, setRoomPanelOpen] = useState(false)
  const [roomPanelFoldedUp, setRoomPanelFoldedUp] = useState(false)
  const [draggingCardId, setDraggingCardId] = useState<string | null>(null)
  const [isDragOverTable, setIsDragOverTable] = useState(false)
  const [error, setError] = useState('')
  const [notice, setNotice] = useState(() => pendingRoomId
    ? 'Restauration de la salle en ligne…'
    : initialLocalGame ? 'Partie locale restaurée après rechargement.' : '')
  const [busy, setBusy] = useState(Boolean(pendingRoomId))
  const [rulesOpen, setRulesOpen] = useState(false)

  const me = game?.players.find((player) => player.id === myPlayerId) ?? null
  const onlineReady = isSupabaseConfigured()
  const selectedActionCards = useMemo(
    () => ACTION_CARDS.filter((card) => card.sourceDeck !== 'demo'
      && selectedSets[card.sourceDeck]
      && (card.sourceDeck !== 'green' || includeGreenSpecialActions || !['mains', 'pouce'].includes(card.effect ?? ''))),
    [includeGreenSpecialActions, selectedSets],
  )
  const selectedExcuseCards = useMemo(
    () => EXCUSE_CARDS.filter((card) => card.sourceDeck !== 'demo' && selectedSets[card.sourceDeck]),
    [selectedSets],
  )
  const selectedStareCards = useMemo(() => {
    const sourceDeck = selectedSets.green ? 'green' : 'red'
    return STARE_CARDS.filter((card) => card.sourceDeck === sourceDeck)
  }, [selectedSets])
  const redActionCount = ACTION_CARDS.filter((card) => card.sourceDeck === 'red').length
  const greenActionCount = ACTION_CARDS.filter((card) => card.sourceDeck === 'green'
    && (includeGreenSpecialActions || !['mains', 'pouce'].includes(card.effect ?? ''))).length
  const targetPlayers = useMemo(() => game?.players.filter((player) => !player.isOverlord) ?? [], [game?.players])
  const currentMaster = game?.mode === 'yes_master'
    ? game.players.find((player) => player.id === game.modeState.currentMasterId) ?? null
    : null
  const yesMasterPlayers = game?.mode === 'yes_master'
    ? game.players.filter((player) => player.id !== currentMaster?.id)
    : []
  const yesMasterAccuseTargets = game?.mode === 'yes_master'
    ? game.players.filter((player) => player.id !== game.modeState.currentPlayerId)
    : []
  const yesMasterTargetId = yesMasterPlayers.find((player) => player.id === stareTargetId)?.id
    ?? yesMasterPlayers[0]?.id
    ?? ''
  const yesMasterPhase = game?.mode === 'yes_master' && typeof game.modeState.phase === 'string' ? game.modeState.phase : ''
  const yesMasterMissionCardIds = Array.isArray(game?.modeState.missionCardIds)
    ? game.modeState.missionCardIds.filter((id): id is string => typeof id === 'string')
    : []
  const yesMasterRequiredExcuseType = isExcuseType(game?.modeState.requiredExcuseType) ? game.modeState.requiredExcuseType : null
  const yesMasterActiveExcuseType = isExcuseType(game?.modeState.activeExcuseType) ? game.modeState.activeExcuseType : null
  const activeInterruptExcuseId = me?.excuses.includes(interruptExcuseId) ? interruptExcuseId : me?.excuses[0] ?? ''
  const interruptibleActionIds = (me?.actions ?? []).filter((id) => {
    const card = cardById.get(id)
    return card && ['main', 'main-doigt'].includes(card.effect ?? '')
  })
  const activeMasterInterruptActionId = interruptibleActionIds.includes(masterInterruptActionId)
    ? masterInterruptActionId
    : interruptibleActionIds[0] ?? ''
  const eligibleStareTargets = useMemo(() => targetPlayers.filter((player) => player.watchCount < 3), [targetPlayers])
  const activeStareTargetId = eligibleStareTargets.find((player) => player.id === stareTargetId)?.id ?? eligibleStareTargets[0]?.id ?? ''
  const activeStareTarget = eligibleStareTargets.find((player) => player.id === activeStareTargetId) ?? null
  const activeAccusationTargetId = targetPlayers.find((player) => player.id === stareTargetId && player.id !== game?.modeState.currentPlayerId)?.id
    ?? targetPlayers.find((player) => player.id !== game?.modeState.currentPlayerId)?.id
  const usesOverlordStareHand = (game?.mode === 'freeplay' || game?.mode === 'yes_overlord') && me?.isOverlord === true
  const availableStareCards = usesOverlordStareHand && activeStareTarget
    ? me.stares.map((id) => cardById.get(id)).filter((card): card is Card => Boolean(card && card.level === activeStareTarget.watchCount + 1))
    : []

  useEffect(() => {
    if (!game || game.online) return
    localStorage.setItem(LOCAL_GAME_KEY, JSON.stringify(game))
  }, [game])

  useEffect(() => {
    localStorage.setItem(CARD_TEXT_SIZE_KEY, String(cardTextSize))
  }, [cardTextSize])

  useEffect(() => {
    let active = true
    if (pendingRoomId) {
      void getOnlineSnapshot(pendingRoomId)
        .then((snapshot) => {
          if (!active) return
          setGame(fromOnlineSnapshot(snapshot))
          setMyPlayerId(snapshot.myPlayerId)
          setScreen('game')
          setNotice('Salle en ligne restaurée après rechargement.')
        })
        .catch((caught: unknown) => {
          if (active) {
            setNotice('')
            setError(`Impossible de restaurer la salle en ligne : ${errorMessage(caught)}`)
          }
        })
        .finally(() => {
          if (active) setBusy(false)
        })
      return () => { active = false }
    }
    return () => { active = false }
  }, [pendingRoomId])

  useEffect(() => {
    if (!game?.online) return
    let active = true
    const refresh = async () => {
      try {
        await pingOnlineRoom(game.id)
        const snapshot = await getOnlineSnapshot(game.id)
        if (active) {
          setGame(fromOnlineSnapshot(snapshot))
          setMyPlayerId(snapshot.myPlayerId)
        }
      } catch (caught) {
        if (active) setError(errorMessage(caught))
      }
    }
    const channel = subscribeToRoom(game.id, () => void refresh())
    const heartbeat = window.setInterval(() => void refresh(), 30_000)
    void refresh()
    return () => {
      active = false
      window.clearInterval(heartbeat)
      void channel.unsubscribe()
    }
  }, [game?.id, game?.online])

  useEffect(() => {
    if (!expandedCard && !archivedCardsOpen && !boardCardMenu) return
    const closeOnEscape = (event: KeyboardEvent) => {
      if (event.key === 'Escape') {
        setExpandedCard(null)
        setArchivedCardsOpen(false)
        setBoardCardMenu(null)
      }
    }
    window.addEventListener('keydown', closeOnEscape)
    return () => window.removeEventListener('keydown', closeOnEscape)
  }, [archivedCardsOpen, boardCardMenu, expandedCard])

  const selectedCard = selected?.playerId === myPlayerId && (
    selected.deckKind === 'action' ? me?.actions.includes(selected.cardId)
      : selected.deckKind === 'excuse' ? me?.excuses.includes(selected.cardId)
        : availableStareCards.some((card) => card.id === selected.cardId)
          || ((game?.mode === 'no_overlord' || game?.mode === 'i_am_overlord') && me?.isOverlord === true && (me.stares ?? []).includes(selected.cardId))
          || (game?.mode === 'no_overlord' && game.modeState.phase === 'mission_choose'
            && stringArray(game.modeState.missionCandidates).includes(selected.cardId))
  )
    ? cardById.get(selected.cardId)
    : undefined
  const yesMasterSelectedExcuseFits = selectedCard?.deckKind === 'excuse'
    && (selectedCard.type === 'special' || !yesMasterRequiredExcuseType || selectedCard.type === yesMasterRequiredExcuseType)
  const yesMasterCanAnswerChallenge = (me?.excuses ?? []).some((id) => {
    const card = cardById.get(id)
    return Boolean(card && (card.type === 'special' || card.type === yesMasterRequiredExcuseType))
  })
  const yesMasterInterruptExcuseMatches = Boolean(
    cardById.get(activeInterruptExcuseId)
      && (cardById.get(activeInterruptExcuseId)?.type === 'special'
        || cardById.get(activeInterruptExcuseId)?.type === yesMasterActiveExcuseType),
  )
  const yesMasterSelectedExcuseMatchesActive = selectedCard?.deckKind === 'excuse'
    && (selectedCard.type === 'special' || selectedCard.type === yesMasterActiveExcuseType)
  const previewCard = (hoveredCardId ? cardById.get(hoveredCardId) : undefined)
    ?? (pinnedCardId ? cardById.get(pinnedCardId) : undefined)
    ?? selectedCard
  const archivedBoardCards = game?.board.filter((entry) => entry.isArchived) ?? []
  const visibleBoardCards = game?.board.filter((entry) => !entry.isArchived) ?? []
  const contextualBoardEntry = boardCardMenu ? game?.board.find((entry) => entry.id === boardCardMenu.entryId) : undefined
  const contextualBoardOwner = contextualBoardEntry ? game?.players.find((player) => player.id === contextualBoardEntry.playerId) : undefined
  const deckCounts = useMemo(() => ({
    actions: game?.online ? undefined : game?.actionDeck.length,
    excuses: game?.online ? undefined : game?.excuseDeck.length,
  }), [game])
  const guidedLobby = Boolean(game?.online && game.mode !== 'freeplay' && game.modeState.phase === 'waiting')
  const isGuidedHost = Boolean(game && me && game.modeState.hostPlayerId === me.id)
  const briefPhase = game?.mode === 'brief' ? game.modeState.phase : null
  const yesPhase = game?.mode === 'yes_overlord' ? game.modeState.phase : null
  const briefVotes = game?.modeState.votes
  const briefHasVoted = game?.modeState.hasVoted === true || (typeof briefVotes === 'object' && briefVotes !== null && myPlayerId in briefVotes)
  const briefSubmittedCount = typeof game?.modeState.submittedCount === 'number'
    ? game.modeState.submittedCount
    : Array.isArray(game?.modeState.submittedPlayerIds) ? game.modeState.submittedPlayerIds.length : 0
  const briefWinners = Array.isArray(game?.modeState.winnerPlayerIds)
    ? game.modeState.winnerPlayerIds.filter((id): id is string => typeof id === 'string')
    : []
  const noPhase = game?.mode === 'no_overlord' ? game.modeState.phase : null
  const iAmPhase = game?.mode === 'i_am_overlord' ? game.modeState.phase : null
  const noState = game?.mode === 'no_overlord' ? game.modeState : null
  const iAmState = game?.mode === 'i_am_overlord' ? game.modeState : null
  const noMissionCandidates = stringArray(noState?.missionCandidates)
  const noDead = stringArray(noState?.deadPlayerIds)
  const noHeroIds = stringArray(noState?.heroIds)
  const noAlliances: Record<string, unknown> = isRecord(noState?.alliances) ? noState.alliances : {}
  const noLastResult = isRecord(noState?.lastResult) ? noState.lastResult : null
  const noNextPlayer = typeof noState?.nextPlayerId === 'string' ? noState.nextPlayerId : null
  const noCurrentPlayer = typeof noState?.currentPlayerId === 'string' ? noState.currentPlayerId : null
  const noWinners = stringArray(noState?.winnerPlayerIds)
  const noReason = typeof noState?.finishedReason === 'string' ? noState.finishedReason : null
  const noVariant = typeof noState?.nonOverlordVariant === 'string' ? noState.nonOverlordVariant : 'short'
  const myAlliance = isRecord(noAlliances[myPlayerId]) ? noAlliances[myPlayerId] : null
  const noCanContinue = noPhase === 'resolution' && (noCurrentPlayer === myPlayerId || noNextPlayer === myPlayerId)
  const noGmCanAct = noPhase === 'adventure' && noCurrentPlayer === myPlayerId && me?.isOverlord === true
  const noHeroCanAct = noPhase === 'adventure' && noCurrentPlayer === myPlayerId && me?.isOverlord !== true && !noDead.includes(myPlayerId)
  const noAllAlliesReady = noHeroIds.length > 0 && noHeroIds.every((id) => {
    const alliance = isRecord(noAlliances[id]) ? noAlliances[id] : null
    return Boolean(alliance?.allyCardId && alliance?.enemyCardId)
  })
  const iAmObstacles = Array.isArray(iAmState?.obstacles) ? iAmState.obstacles.filter(isRecord) : []
  const iAmLastResult = isRecord(iAmState?.lastResult) ? iAmState.lastResult : null
  const iAmWinners = stringArray(iAmState?.winnerPlayerIds)
  const iAmReason = typeof iAmState?.finishedReason === 'string' ? iAmState.finishedReason : null
  const iAmCurrent = typeof iAmState?.currentPlayerId === 'string' ? iAmState.currentPlayerId : null
  const iAmIsOverlordTurn = iAmPhase === 'overlord_turn' && iAmCurrent === myPlayerId
  const iAmIsAdversaryTurn = iAmPhase === 'adversary_turn' && iAmCurrent === myPlayerId
  const iAmInterruptExcuseValid = Boolean(iAmInterruptExcuseId && (me?.excuses ?? []).includes(iAmInterruptExcuseId))
  const iAmOverlordDeckCount = typeof iAmState?.overlordDeckCount === 'number' ? iAmState.overlordDeckCount : 0
  const iAmAdversaryDeckCount = typeof iAmState?.adversaryDeckCount === 'number' ? iAmState.adversaryDeckCount : 0
  const guidedStareCards = (game?.mode === 'no_overlord' || game?.mode === 'i_am_overlord') && me?.isOverlord === true
    ? me.stares.map((id) => cardById.get(id)).filter((card): card is Card => Boolean(card))
    : []
  const guidedOverlord = (game?.mode === 'no_overlord' || game?.mode === 'i_am_overlord') && me?.isOverlord === true
  const overlordHandMode = usesOverlordStareHand
  const renderStareCards = overlordHandMode
    ? (game?.mode === 'yes_overlord' || game?.mode === 'freeplay' ? availableStareCards : guidedStareCards)
    : guidedOverlord ? guidedStareCards : []
  const handCardCount = (me?.actions.length ?? 0) + (me?.excuses.length ?? 0) + renderStareCards.length

  async function startLocal() {
    const name = nickname.trim()
    if (!name) {
      setError('Choisis un pseudo pour commencer.')
      return
    }
    if (selectedMode !== 'freeplay') {
      setError('Les modes guidés sont disponibles uniquement dans une salle en ligne.')
      return
    }
    if (selectedActionCards.length < 3 || selectedExcuseCards.length < 3) {
      setError('Sélectionne au moins un set de cartes.')
      return
    }
    const newGame = createLocalGame(name, selectedActionCards, selectedExcuseCards)
    sessionStorage.removeItem(ONLINE_ROOM_KEY)
    setGame(newGame)
    setMyPlayerId(newGame.players[0].id)
    setScreen('game')
    setError('')
    setNotice('Partie locale : les autres joueurs ne peuvent pas encore la rejoindre.')
  }

  async function createRoom() {
    const name = nickname.trim()
    if (!name) return setError('Choisis un pseudo avant de créer la partie.')
    if (selectedActionCards.length < 3 || selectedExcuseCards.length < 3) return setError('Sélectionne au moins un set de cartes.')
    if (!onlineReady) return setError('Le mode en ligne nécessite VITE_SUPABASE_URL et VITE_SUPABASE_ANON_KEY dans .env.local.')
    setBusy(true)
    setError('')
    try {
      const modeSettings: GameModeSettings = { excuseHandSize, nonOverlordVariant }
      const snapshot = await createOnlineRoom(name, selectedActionCards, selectedExcuseCards, selectedStareCards, selectedMode, modeSettings)
      sessionStorage.setItem(ONLINE_ROOM_KEY, snapshot.roomId)
      setGame(fromOnlineSnapshot(snapshot))
      setMyPlayerId(snapshot.myPlayerId)
      setScreen('game')
      setNotice('Salle en ligne créée. Partage le code pour inviter les autres joueurs.')
    } catch (caught) {
      setError(errorMessage(caught))
    } finally {
      setBusy(false)
    }
  }

  async function startGuidedGame() {
    if (!game?.online || game.mode === 'freeplay' || !isGuidedHost) return
    setBusy(true)
    setError('')
    try {
      await startOnlineGuidedGame(game.id)
      setGame(fromOnlineSnapshot(await getOnlineSnapshot(game.id)))
      setNotice('La partie guidée a commencé.')
    } catch (caught) {
      setError(errorMessage(caught))
    } finally {
      setBusy(false)
    }
  }

  async function submitBriefStory() {
    if (!game?.online || game.mode !== 'brief' || briefSelectionIds.length !== 6) return
    setBusy(true)
    setError('')
    try {
      await submitOnlineBriefStory(game.id, briefSelectionIds, briefStoryText)
      const snapshot = await getOnlineSnapshot(game.id)
      setGame(fromOnlineSnapshot(snapshot))
      setBriefSelectionIds([])
      setBriefStoryText('')
      setNotice('Ton histoire est envoyée. Elle sera révélée quand tous les joueurs auront terminé.')
    } catch (caught) {
      setError(errorMessage(caught))
    } finally {
      setBusy(false)
    }
  }

  async function voteBriefStory(playerId: string) {
    if (!game?.online || game.mode !== 'brief') return
    setBusy(true)
    setError('')
    try {
      await voteOnlineBriefStory(game.id, playerId)
      setGame(fromOnlineSnapshot(await getOnlineSnapshot(game.id)))
      setNotice('Ton vote est enregistré.')
    } catch (caught) {
      setError(errorMessage(caught))
    } finally {
      setBusy(false)
    }
  }

  async function playYesOverlordAction(
    action: 'choose_first_turn' | 'play_excuse' | 'accuse' | 'accuse_without_card' | 'review_continue' | 'review_allow' | 'interrupt' | 'swap_hands' | 'discard_actions' | 'last_chance_ask' | 'last_chance_pass' | 'last_chance_accept' | 'last_chance_decline' | 'stare',
    targetPlayerId?: string,
    cardId?: string,
    excuseCardId?: string,
  ) {
    if (!game?.online || game.mode !== 'yes_overlord') return
    setBusy(true)
    setError('')
    try {
      await playOnlineYesOverlordAction(game.id, action, targetPlayerId, cardId, excuseCardId)
      setGame(fromOnlineSnapshot(await getOnlineSnapshot(game.id)))
      setSelected(null)
      setHoveredCardId(null)
      setNotice('Action de jeu enregistrée.')
    } catch (caught) {
      setError(errorMessage(caught))
    } finally {
      setBusy(false)
    }
  }

  async function playYesMasterAction(
    action: 'start_mission' | 'accuse' | 'choose_next' | 'prepare_turn' | 'play_excuse' | 'challenge' | 'answer_challenge' | 'fail_challenge' | 'interrupt' | 'silence' | 'complete_interrupt' | 'counter_interrupt' | 'accept_interrupt' | 'player_accuse' | 'ask_mercy' | 'grant_mercy' | 'deny_mercy' | 'award_stare',
    targetPlayerId?: string,
    cardId?: string,
    chosenType?: 'item' | 'place' | 'character' | 'monster' | 'event',
    actionCardIds: string[] = [],
    excuseCardId?: string,
  ) {
    if (!game?.online || game.mode !== 'yes_master') return
    setBusy(true)
    setError('')
    try {
      await playOnlineYesMasterAction(game.id, action, targetPlayerId, cardId, chosenType, actionCardIds, excuseCardId)
      setGame(fromOnlineSnapshot(await getOnlineSnapshot(game.id)))
      setMasterDiscardActionIds([])
      setSelected(null)
      setNotice('Action de jeu enregistrée.')
    } catch (caught) {
      setError(errorMessage(caught))
    } finally {
      setBusy(false)
    }
  }

  async function playNoOverlordAction(
  action: 'choose_mission' | 'choose_alliance' | 'hero_play_excuse' | 'hero_use_ally' | 'hero_pass' | 'gm_play_trap' | 'gm_play_enemy' | 'gm_refill' | 'gm_stare' | 'gm_pass' | 'resolution_continue',
  targetPlayerId?: string,
  cardId?: string,
  excuseCardId?: string,
  chosenType?: 'item' | 'place' | 'character' | 'monster' | 'event',
  secondCardId?: string,
) {
  if (!game?.online || game.mode !== 'no_overlord') return
  setBusy(true)
  setError('')
  try {
    await playOnlineNoOverlordAction(game.id, action, targetPlayerId, cardId, excuseCardId, chosenType, secondCardId)
    setGame(fromOnlineSnapshot(await getOnlineSnapshot(game.id)))
    setSelected(null)
    setHoveredCardId(null)
    setAllianceAllyId('')
    setAllianceEnemyId('')
    setNoGmEnemyTarget('')
    setNoGmStareTarget('')
    setNotice('Action de jeu enregistrée.')
  } catch (caught) {
    setError(errorMessage(caught))
  } finally {
    setBusy(false)
  }
}

async function playIAmOverlordAction(
  action: 'adversary_create_obstacle' | 'adversary_pass' | 'overlord_resolve' | 'overlord_recover' | 'overlord_interrupt' | 'overlord_resurrect' | 'overlord_swap' | 'overlord_snoop' | 'overlord_pass',
  targetPlayerId?: string,
  cardId?: string,
  excuseCardId?: string,
  chosenType?: 'item' | 'place' | 'character' | 'monster' | 'event',
  secondCardId?: string,
) {
  if (!game?.online || game.mode !== 'i_am_overlord') return
  setBusy(true)
  setError('')
  try {
    await playOnlineIAmOverlordAction(game.id, action, targetPlayerId, cardId, excuseCardId, chosenType, secondCardId)
    await drawOnlineIAmOverlordCard(game.id)
    setGame(fromOnlineSnapshot(await getOnlineSnapshot(game.id)))
    setSelected(null)
    setHoveredCardId(null)
    setIAmInterruptExcuseId('')
    setNotice('Action de jeu enregistrée.')
  } catch (caught) {
    setError(errorMessage(caught))
  } finally {
    setBusy(false)
  }
}

async function joinRoom() {
    const name = nickname.trim()
    const code = joinCode.trim().toUpperCase()
    if (!name || !code) return setError('Saisis ton pseudo et le code de la salle.')
    if (!onlineReady) return setError('Le mode en ligne nécessite la configuration Supabase dans .env.local.')
    setBusy(true)
    setError('')
    try {
      const snapshot = await joinOnlineRoom(code, name)
      sessionStorage.setItem(ONLINE_ROOM_KEY, snapshot.roomId)
      setGame(fromOnlineSnapshot(snapshot))
      setMyPlayerId(snapshot.myPlayerId)
      setScreen('game')
      setNotice('Tu as rejoint la salle.')
    } catch (caught) {
      setError(errorMessage(caught))
    } finally {
      setBusy(false)
    }
  }

  function resumeLocal() {
    const saved = readLocalGame()
    if (!saved) return
    setGame(saved)
    setMyPlayerId(saved.players[0]?.id ?? '')
    setScreen('game')
    setNotice('Partie locale restaurée depuis ce navigateur.')
    setError('')
  }

  async function draw(deckKind: DeckKind) {
    if (!game || !me) return
    if (game.mode === 'brief') return setError('Dans En bref, la main est fixe : sélectionne six cartes pour ton histoire.')
    if (game.mode === 'yes_overlord') return setError('Dans ce mode, les cartes se jouent pendant le tour du gobelin.')
    if (game.mode === 'yes_master') return setError('Dans ce mode, ta main se complète au début de ton tour guidé.')
    if (game.mode === 'no_overlord' || game.mode === 'i_am_overlord') return setError('Dans ce mode, la main est gérée par les tours du jeu.')
    if (me.isOverlord) return setError('Le Seigneur des Ténèbres ne peut pas piocher de cartes Action ou Excuse.')
    if (deckKind === 'stare') return setError('Les cartes Regard qui tue ne se piochent pas.')
    setError('')
    try {
      if (game.online) {
        await drawOnlineCard(game.id, deckKind)
        setGame(fromOnlineSnapshot(await getOnlineSnapshot(game.id)))
      } else {
        const deck = deckKind === 'action' ? game.actionDeck : game.excuseDeck
        if (deck.length === 0) return setError('La pioche est vide.')
        const cardId = deck[0]
        setGame({
          ...game,
          players: game.players.map((player) => player.id !== me.id ? player : {
            ...player,
            actions: deckKind === 'action' ? [...player.actions, cardId] : player.actions,
            excuses: deckKind === 'excuse' ? [...player.excuses, cardId] : player.excuses,
          }),
          actionDeck: deckKind === 'action' ? deck.slice(1) : game.actionDeck,
          excuseDeck: deckKind === 'excuse' ? deck.slice(1) : game.excuseDeck,
        })
      }
      setNotice(`Carte ${deckKind === 'action' ? 'action' : 'excuse'} piochée.`)
    } catch (caught) {
      setError(errorMessage(caught))
    }
  }

  function selectHandCard(cardId: string, deckKind: DeckKind) {
    setHoveredCardId(cardId)
    setPinnedCardId(null)
    setSelected({ playerId: myPlayerId, cardId, deckKind })
    setRoomPanelOpen(false)
    setRoomPanelFoldedUp(true)
  }

  function toggleBriefCard(cardId: string) {
    if (game?.mode !== 'brief' || briefPhase !== 'story_selection' || game.myGuidedStory) return
    setBriefSelectionIds((current) => current.includes(cardId)
      ? current.filter((id) => id !== cardId)
      : current.length < 6 ? [...current, cardId] : current)
  }

  async function playOrDiscard(discard: boolean, cardToPlay = selected) {
    if (!game || !cardToPlay || cardToPlay.playerId !== myPlayerId) return
    if (game.mode === 'brief') return setError('Dans En bref, choisis six cartes puis envoie ton histoire.')
    if (game.mode === 'no_overlord' || game.mode === 'i_am_overlord') return setError('Utilise les actions guidées pour jouer dans ce mode.')
    if (game.mode === 'yes_overlord') {
      if (discard || cardToPlay.deckKind !== 'stare') return setError('Dans ce mode, seules les cartes Regard du Seigneur se jouent hors tour.')
      await playYesOverlordAction('stare', activeStareTargetId, cardToPlay.cardId)
      return
    }
    if (game.mode === 'yes_master') return setError('Dans ce mode, utilise les actions guidées pour jouer tes cartes.')
    if (cardToPlay.deckKind === 'stare' && discard) return setError('Un Regard qui tue doit être attribué à un gobelin.')
    if (cardToPlay.deckKind === 'stare' && !activeStareTargetId) return setError('Aucun gobelin ne peut recevoir ce Regard qui tue.')
    if (cardToPlay.deckKind === 'stare' && (!activeStareTarget || cardById.get(cardToPlay.cardId)?.level !== activeStareTarget.watchCount + 1)) {
      return setError('Ce gobelin ne peut recevoir que le niveau suivant de Regard qui tue.')
    }
    setError('')
    try {
      if (game.online) {
        if (discard) await discardOnlineCard(game.id, cardToPlay.cardId)
        else await playOnlineCard(game.id, cardToPlay.cardId, cardToPlay.deckKind, cardToPlay.deckKind === 'stare' ? activeStareTargetId : undefined)
        setGame(fromOnlineSnapshot(await getOnlineSnapshot(game.id)))
      } else {
        const player = game.players.find((item) => item.id === myPlayerId)
        if (!player) return
        const nextPlayers = game.players.map((item) => item.id !== myPlayerId ? item : {
          ...item,
          actions: cardToPlay.deckKind === 'action' ? item.actions.filter((id) => id !== cardToPlay.cardId) : item.actions,
          excuses: cardToPlay.deckKind === 'excuse' ? item.excuses.filter((id) => id !== cardToPlay.cardId) : item.excuses,
          stares: item.stares,
        })
        setGame({
          ...game,
          players: nextPlayers.map((player) => player.id === activeStareTargetId && cardToPlay.deckKind === 'stare'
            ? { ...player, watchCount: player.watchCount + 1 }
            : player),
          board: discard ? game.board : [
            ...game.board,
            { id: crypto.randomUUID(), playerId: myPlayerId, cardId: cardToPlay.cardId, deckKind: cardToPlay.deckKind, targetPlayerId: cardToPlay.deckKind === 'stare' ? activeStareTargetId : null },
          ],
        })
      }
      setSelected(null)
      setHoveredCardId(null)
      setPinnedCardId(null)
      const recipient = game.players.find((player) => player.id === activeStareTargetId)
      setNotice(discard ? 'Carte défaussée.' : cardToPlay.deckKind === 'stare'
        ? `Regard qui tue attribué à ${recipient?.nickname ?? 'un gobelin'}.`
        : 'Carte posée sur le plateau.')
    } catch (caught) {
      setError(errorMessage(caught))
    }
  }

  function dragCard(event: DragEvent<HTMLButtonElement>, cardId: string) {
    event.dataTransfer.setData('text/plain', cardId)
    event.dataTransfer.effectAllowed = 'move'
    setDraggingCardId(cardId)
  }

  function selectBoardCard(cardId: string) {
    setSelected(null)
    setHoveredCardId(null)
    setPinnedCardId(cardId)
    setRoomPanelOpen(false)
    setRoomPanelFoldedUp(true)
  }

  function openPlayedCard(event: MouseEvent<HTMLButtonElement>, entry: PlayedCard) {
    selectBoardCard(entry.cardId)
    if (!game?.online || !me?.isOverlord) return
    const bounds = event.currentTarget.getBoundingClientRect()
    setBoardCardMenu({
      entryId: entry.id,
      left: Math.max(12, Math.min(bounds.left, window.innerWidth - 232)),
      top: Math.max(12, Math.min(bounds.bottom, window.innerHeight - 132)),
    })
  }

  async function archivePlayedCards() {
    if (!game || !me?.isOverlord || visibleBoardCards.length === 0) return
    setBusy(true)
    setError('')
    try {
      if (game.online) {
        await archiveOnlinePlayedCards(game.id)
        setGame(fromOnlineSnapshot(await getOnlineSnapshot(game.id)))
      } else {
        setGame({ ...game, board: game.board.map((entry) => ({ ...entry, isArchived: true })) })
      }
      setNotice('Les cartes jouées ont été empilées.')
    } catch (caught) {
      setError(errorMessage(caught))
    } finally {
      setBusy(false)
    }
  }

  async function managePlayedCard(action: 'discard' | 'return') {
    if (!game?.online || !me?.isOverlord || !contextualBoardEntry) return
    const wasStare = contextualBoardEntry.deckKind === 'stare'
    setBusy(true)
    setError('')
    setBoardCardMenu(null)
    try {
      await manageOnlinePlayedCard(game.id, contextualBoardEntry.id, action)
      setGame(fromOnlineSnapshot(await getOnlineSnapshot(game.id)))
      setPinnedCardId(null)
      setNotice(action === 'discard'
        ? 'La carte a été supprimée du terrain.'
        : wasStare ? 'Le Regard a été retiré du terrain ; les cartes du Seigneur restent illimitées.' : 'La carte a été rendue à son propriétaire.')
    } catch (caught) {
      setError(errorMessage(caught))
    } finally {
      setBusy(false)
    }
  }

  function dropCard(event: DragEvent<HTMLDivElement>) {
    event.preventDefault()
    setIsDragOverTable(false)
    setDraggingCardId(null)
    if (game?.mode !== 'freeplay') return
    const cardId = event.dataTransfer.getData('text/plain')
    if (!me || !cardId) return
    const deckKind = me.actions.includes(cardId) ? 'action' : me.excuses.includes(cardId) ? 'excuse' : null
    if (!deckKind) return
    void playOrDiscard(false, { playerId: myPlayerId, cardId, deckKind })
  }

  async function leaveGame() {
    if (!game) return
    if (game.online) {
      const confirmed = window.confirm('Quitter la salle et revenir au menu ?')
      if (!confirmed) return
      try {
        await leaveOnlineRoom(game.id)
      } catch (caught) {
        setError(errorMessage(caught))
        return
      }
      sessionStorage.removeItem(ONLINE_ROOM_KEY)
    } else {
      localStorage.removeItem(LOCAL_GAME_KEY)
    }
    setGame(null)
    setMyPlayerId('')
    setScreen('menu')
    setSelected(null)
    setHoveredCardId(null)
    setError('')
    setNotice('')
  }

  async function renamePlayer(playerId: string, currentName: string) {
    if (!game) return
    const newName = window.prompt('Nouveau pseudo (24 caractères maximum) :', currentName)?.trim()
    if (!newName || newName === currentName) return
    if (newName.length > 24) return setError('Le pseudo ne peut pas dépasser 24 caractères.')
    try {
      await renameOnlinePlayer(game.id, playerId, newName)
      setGame(fromOnlineSnapshot(await getOnlineSnapshot(game.id)))
    } catch (caught) {
      setError(errorMessage(caught))
    }
  }

  async function promotePlayer(playerId: string) {
    if (!game?.online || !me?.isOverlord || playerId === myPlayerId) return
    setBusy(true)
    setError('')
    try {
      await changeOnlineOverlord(game.id, playerId)
      setGame(fromOnlineSnapshot(await getOnlineSnapshot(game.id)))
      setSelected(null)
      setPinnedCardId(null)
      setNotice('Le rôle de Seigneur des Ténèbres a été transmis.')
    } catch (caught) {
      setError(errorMessage(caught))
    } finally {
      setBusy(false)
    }
  }

  if (screen === 'game' && game) {
    return (
      <main className="game-shell">
        <header className="topbar">
          <a className="brand" href="#" onClick={(event) => { event.preventDefault(); void leaveGame() }}>
            <span className="brand-mark">OS</span>
            <span>Oui, Seigneur des Ténèbres</span>
          </a>
          <div className="topbar-actions">
            <span className={`connection ${game.online ? 'is-online' : ''}`}>
              <i />{game.online ? 'En ligne' : 'Local'}
            </span>
            <span className="mode-pill">{GAME_MODES.find((mode) => mode.id === game.mode)?.title ?? 'Freeplay'}</span>
            {me && (!me.isOverlord || game.mode === 'yes_master') && <span className="watch-status" aria-label={`${me.watchCount} regard${me.watchCount === 1 ? '' : 's'} reçu${me.watchCount === 1 ? '' : 's'} sur trois`}>
              REGARDS <strong>{me.watchCount}/3</strong>
            </span>}
            {game.code && <button className="invite-code" onClick={() => void copyCode(game.code, setError, setNotice)}>
              Salle {game.code} <span aria-hidden="true">⧉</span>
            </button>}
            <button className="suggestion-trigger" onClick={() => { setRulesOpen(true); setError('') }} aria-label="Ouvrir les règles">
              <span aria-hidden="true">📖</span><span className="suggestion-trigger-label">Règles</span>
            </button>
            <SuggestionWidget nickname={me?.nickname || nickname.trim() || null} roomId={game.online ? game.id : null} onlineReady={onlineReady} />
            <button className="quiet-button" onClick={() => void leaveGame()}>Retour au menu</button>
          </div>
</header>
        {rulesOpen && <div className="suggestion-modal-backdrop" role="presentation" onClick={() => setRulesOpen(false)}>
          <section className="suggestion-modal" role="dialog" aria-modal="true" aria-labelledby="rules-modal-title" onClick={(event) => event.stopPropagation()}>
            <header><div><span className="eyebrow">OSDT · RÈGLES</span><h2 id="rules-modal-title">Règles du jeu</h2></div><button className="modal-close" onClick={() => setRulesOpen(false)} aria-label="Fermer">×</button></header>
            <p><strong>Mode en cours :</strong> {GAME_MODES.find((mode) => mode.id === game.mode)?.title ?? game.mode}</p>
            <p>Consulte le document complet des règles ici : <a href="https://docs.google.com/document/d/1FmSyd_Tt05JYVRhnyJqdIwiXAPaZmf-3-XBVw9LQ88U/edit" target="_blank" rel="noopener noreferrer">Ouvrir les règles</a></p>
          </section>
        </div>}

        {guidedLobby ? <section className="guided-lobby panel">
          <span className="eyebrow">MODE GUIDÉ · SALLE D’ATTENTE</span>
          <h1>{GAME_MODES.find((mode) => mode.id === game.mode)?.title}</h1>
          <p>Partage le code de salle, attends les autres joueurs, puis lance la partie.</p>
          <div className="guided-lobby-players">
            {game.players.map((player) => <span className="guided-lobby-player" key={player.id}>
              <i className={player.isConnected ? 'is-connected' : ''} />{player.nickname}{player.id === game.modeState.hostPlayerId && <small>CRÉATEUR</small>}
            </span>)}
          </div>
          {isGuidedHost
            ? <button className="primary-button guided-start-button" disabled={busy || game.players.length < 2} onClick={() => void startGuidedGame()}>
              {game.players.length < 2 ? 'En attente d’un autre joueur…' : 'Lancer la partie'}
            </button>
            : <p className="guided-lobby-hint">Le créateur lancera la partie dès que tout le monde sera prêt.</p>}
        </section> : <div className={`game-layout ${roomPanelOpen ? 'room-open' : roomPanelFoldedUp ? 'room-folded-up' : 'room-collapsed'}`}>
          <div className="room-column">
          <aside className={`players-panel panel ${roomPanelOpen ? '' : 'is-collapsed'}`}>
            {!roomPanelOpen && !roomPanelFoldedUp ? (
              <button className="room-toggle room-toggle-collapsed" onClick={() => setRoomPanelOpen(true)} aria-label={`Déplier la salle, ${game.players.length} joueurs`} aria-expanded={false}>
                <span aria-hidden="true">‹</span><span>La salle</span><span className="player-count">{game.players.length}</span>
              </button>
            ) : !roomPanelOpen ? (
              <button className="room-toggle room-toggle-collapsed room-toggle-folded" onClick={() => { setRoomPanelOpen(true); setRoomPanelFoldedUp(false) }} aria-label={`Déplier la salle, ${game.players.length} joueurs`} aria-expanded={false}>
                <span aria-hidden="true">⌄</span><span>La salle</span><span className="player-count">{game.players.length}</span>
              </button>
            ) : (
            <>
            <div className="panel-title">
              <div><span className="eyebrow">LA SALLE</span><h2>Les gobelins</h2></div>
              <div className="panel-actions">
                <span className="player-count">{game.players.length}</span>
                <button className="room-toggle" onClick={() => { setRoomPanelOpen(false); setRoomPanelFoldedUp(false) }} aria-label="Replier la salle sur le côté" title="Replier sur le côté" aria-expanded={true}>‹</button>
                <button className="room-toggle" onClick={() => { setRoomPanelOpen(false); setRoomPanelFoldedUp(true) }} aria-label="Replier la salle vers le haut" title="Replier vers le haut" aria-expanded={true}>⌃</button>
              </div>
            </div>
            <p className="panel-note">{game.mode === 'yes_master'
              ? 'Le rôle du Maître des Ténèbres change au fil des accusations.'
              : me?.isOverlord && game.online
                ? 'Clique sur un gobelin pour lui transmettre le rôle du Seigneur des Ténèbres.'
                : 'Les gobelins piochent librement ; le Seigneur des Ténèbres attribue les regards.'}</p>
            <div className="player-list">
              {game.players.map((player, index) => {
                const canPromote = Boolean(game.online && game.mode === 'freeplay' && me?.isOverlord && player.id !== myPlayerId)
                return <div className="player-row-wrap" key={player.id}>
                  <button
                    type="button"
                    className={`player-row ${player.id === myPlayerId ? 'is-you' : ''} ${canPromote ? 'is-promotable' : ''}`}
                    disabled={!canPromote || busy}
                    aria-label={canPromote ? `Nommer ${player.nickname} Seigneur des Ténèbres` : `${player.nickname}, ${player.isOverlord ? 'Seigneur des Ténèbres' : 'gobelin'}`}
                    onClick={() => void promotePlayer(player.id)}
                  >
                    <span className={`avatar avatar-${index % 5}`}>{player.nickname.slice(0, 1).toUpperCase()}
                      {player.watchCount > 0 && <span className="watch-badge" aria-label={`${player.watchCount} regard${player.watchCount === 1 ? '' : 's'} reçu${player.watchCount === 1 ? '' : 's'}`}>{player.watchCount}</span>}
                    </span>
                    <span className="player-name">{player.nickname}{player.id === myPlayerId && <small>TOI</small>}</span>
                    <i className={`presence-dot ${player.isConnected ? 'is-connected' : ''}`} title={player.isConnected ? 'En ligne' : 'Hors ligne'} />
                    <span className="player-role">{player.isOverlord ? game.mode === 'yes_master' ? 'MAÎTRE DES TÉNÈBRES' : 'SEIGNEUR DES TÉNÈBRES' : 'GOBELIN'}</span>
                  </button>
                  {game.online && game.mode === 'freeplay' && player.id !== myPlayerId && <button className="rename-button" onClick={() => void renamePlayer(player.id, player.nickname)} aria-label={`Renommer ${player.nickname}`} title="Renommer ce joueur">✎</button>}
                </div>
              })}
            </div>
            {!game.online && game.players.length === 1 && <div className="invite-hint">
              <span>✦</span><p>Invite tes amis en lançant une salle en ligne depuis le menu.</p>
            </div>}
            </>
            )}
          </aside>
          {(roomPanelOpen || roomPanelFoldedUp) && previewCard && <section className="card-preview panel" aria-live="polite">
            <button className="card-preview-image-button" onClick={() => setExpandedCard(previewCard)} aria-label={`Agrandir l’illustration de ${previewCard.title}`}>
              <CardArtwork card={previewCard} className="card-preview-artwork" size="large" />
            </button>
            <span className="eyebrow">
              {previewCard.deckKind === 'action' ? 'ACTION' : previewCard.deckKind === 'stare' ? 'REGARD QUI TUE' : previewCard.type.toUpperCase()}
              {previewCard.sourceDeck !== 'demo' && ` · SET ${previewCard.sourceDeck === 'red' ? 'ROUGE' : 'VERT'}`}
            </span>
            <h3>{previewCard.title}</h3>
            {previewCard.subtitle && <p className="card-preview-subtitle">{previewCard.subtitle}</p>}
            <label className="card-text-size">
              <span>Taille du texte <output>{cardTextSize}px</output></span>
              <input type="range" min="12" max="24" step="1" value={cardTextSize} onChange={(event) => setCardTextSize(Number(event.target.value))} aria-label="Taille du texte de la carte" />
            </label>
            <p className="card-preview-copy" style={{ '--card-preview-font-size': `${cardTextSize}px` } as CSSProperties}>{previewCard.description}</p>
          </section>}
          </div>

          <section className="table-area">
            <div className="table-heading">
              <div><span className="eyebrow">{game.mode === 'brief' ? 'EN BREF · RÉCIT COLLECTIF' : game.mode === 'yes_overlord' ? 'RÈGLES GUIDÉES · TOUR DES GOBELINS' : game.mode === 'yes_master' ? 'RÈGLES GUIDÉES · INTERROGATOIRE' : game.mode === 'no_overlord' ? 'RÈGLES GUIDÉES · NARRATION ET MISSION' : game.mode === 'i_am_overlord' ? 'RÈGLES GUIDÉES · DEUX CAMPAGNES' : 'PARTIE LIBRE · AUCUN TOUR IMPOSÉ'}</span><h1>{game.mode === 'brief' ? 'Les histoires' : game.mode === 'yes_overlord' ? 'La mission a échoué' : game.mode === 'yes_master' ? 'L’accusation du Maître' : game.mode === 'no_overlord' ? 'La mission des gobelins' : game.mode === 'i_am_overlord' ? 'Les deux camps' : 'La table des excuses'}</h1></div>
              <div className="table-heading-actions">
                {game.mode === 'freeplay' && me?.isOverlord && visibleBoardCards.length > 0 && <button className="archive-cards-button" onClick={() => void archivePlayedCards()} disabled={busy}>Empiler les cartes</button>}
                <span className="table-status"><i /> {game.mode === 'brief' && briefPhase === 'finished' ? 'Vote terminé' : 'Partie en cours'}</span>
              </div>
            </div>
            {game.mode === 'yes_overlord' && <section className="guided-mode-panel panel" aria-live="polite">
              <span className="eyebrow">OUI, SEIGNEUR DES TÉNÈBRES</span>
              {yesPhase === 'choose_first_turn' && <>
                <h2>Le Seigneur choisit le prochain gobelin</h2>
                {me?.isOverlord ? <div className="guided-action-row">
                  <select className="stare-target-select" value={stareTargetId || targetPlayers[0]?.id || ''} onChange={(event) => setStareTargetId(event.target.value)} aria-label="Gobelin qui commence son tour">
                    {targetPlayers.map((player) => <option key={player.id} value={player.id}>{player.nickname}</option>)}
                  </select>
                  <button className="play-button" disabled={busy || !targetPlayers.length} onClick={() => void playYesOverlordAction('choose_first_turn', stareTargetId || targetPlayers[0]?.id)}>Choisir le gobelin</button>
                </div> : <p>Le Seigneur des Ténèbres va désigner le premier gobelin.</p>}
              </>}
              {yesPhase === 'goblin_turn' && <>
                <h2>Tour de {game.players.find((player) => player.id === game.modeState.currentPlayerId)?.nickname ?? '…'}</h2>
                {game.modeState.currentPlayerId === myPlayerId ? <>
                  <p>Raconte la mésaventure avec au moins une carte Excuse, puis rejette la faute sur un autre gobelin.</p>
                  <div className="guided-action-row">
                    <select className="stare-target-select" value={activeAccusationTargetId ?? ''} onChange={(event) => setStareTargetId(event.target.value)} aria-label="Gobelin accusé" disabled={targetPlayers.length < 2}>
                      {targetPlayers.filter((player) => player.id !== myPlayerId).map((player) => <option key={player.id} value={player.id}>{player.nickname}</option>)}
                    </select>
                    {selectedCard?.deckKind === 'excuse' && <button className="play-button" disabled={busy} onClick={() => void playYesOverlordAction('play_excuse', undefined, selectedCard.id)}>Jouer cette excuse</button>}
                    {selectedCard?.deckKind === 'action' && ['doigt', 'main-doigt'].includes(selectedCard.effect ?? '') && <button className="play-button" disabled={busy || !activeAccusationTargetId} onClick={() => void playYesOverlordAction('accuse', activeAccusationTargetId, selectedCard.id)}>Accuser ce gobelin</button>}
                    <button className="secondary-button" disabled={busy || !activeAccusationTargetId} onClick={() => void playYesOverlordAction('accuse_without_card', activeAccusationTargetId)}>Accuser sans carte</button>
                  </div>
                  {selectedCard?.deckKind === 'action' && selectedCard.effect === 'pouce' && game.modeState.turnHasExcuse !== true
                    && <button className="secondary-button" disabled={busy || !activeAccusationTargetId} onClick={() => void playYesOverlordAction('swap_hands', activeAccusationTargetId, selectedCard.id)}>Échanger ma main avec ce gobelin</button>}
                </> : <p>Le gobelin raconte sa mésaventure. Le Seigneur peut lui attribuer un Regard qui tue à tout moment.</p>}
              </>}
              {yesPhase === 'goblin_turn' && !me?.isOverlord && game.modeState.currentPlayerId !== myPlayerId
                && selectedCard?.deckKind === 'action' && ['main', 'main-doigt'].includes(selectedCard.effect ?? '') && (me?.excuses.length ?? 0) > 0
                && <div className="guided-action-row">
                  <select className="stare-target-select" value={me?.excuses.includes(interruptExcuseId) ? interruptExcuseId : me?.excuses[0] ?? ''} onChange={(event) => setInterruptExcuseId(event.target.value)} aria-label="Excuse à jouer avec l’interruption">
                    {me?.excuses.map((id) => <option key={id} value={id}>{cardById.get(id)?.title ?? 'Excuse'}</option>)}
                  </select>
                  <button className="secondary-button" disabled={busy} onClick={() => void playYesOverlordAction('interrupt', undefined, selectedCard.id, me?.excuses.includes(interruptExcuseId) ? interruptExcuseId : me?.excuses[0])}>Interrompre avec cette excuse</button>
                </div>}
              {yesPhase === 'goblin_turn' && !me?.isOverlord && game.modeState.currentPlayerId !== myPlayerId
                && selectedCard?.deckKind === 'action' && selectedCard.effect === 'mains'
                && <button className="secondary-button" disabled={busy} onClick={() => void playYesOverlordAction('discard_actions', undefined, selectedCard.id)}>Jouer « Hors de question ! »</button>}
              {yesPhase === 'overlord_review' && <>
                <h2>Accusation sans excuse</h2>
                <p>{game.players.find((player) => player.id === game.modeState.currentPlayerId)?.nickname ?? 'Le gobelin'} veut accuser {game.players.find((player) => player.id === game.modeState.pendingTargetPlayerId)?.nickname ?? 'un autre gobelin'} sans avoir joué d’excuse.</p>
                {me?.isOverlord
                  ? <div className="guided-action-row">
                    <button className="secondary-button" disabled={busy} onClick={() => void playYesOverlordAction('review_continue')}>Faire continuer le tour</button>
                    <button className="play-button" disabled={busy} onClick={() => void playYesOverlordAction('review_allow')}>Autoriser l’accusation</button>
                  </div>
                  : <p>Le Seigneur des Ténèbres doit décider si l’accusation est autorisée.</p>}
              </>}
              {yesPhase === 'last_chance_offer' && <>
                <h2>Dernier Regard : une dernière chance ?</h2>
                <p>{game.players.find((player) => player.id === game.modeState.pendingLastChancePlayerId)?.nickname ?? 'Le gobelin'} peut demander la clémence du Seigneur.</p>
                {game.modeState.pendingLastChancePlayerId === myPlayerId
                  ? <div className="guided-action-row">
                    <button className="play-button" disabled={busy} onClick={() => void playYesOverlordAction('last_chance_ask')}>Demander une dernière chance</button>
                    <button className="secondary-button" disabled={busy} onClick={() => void playYesOverlordAction('last_chance_pass')}>Accepter mon sort</button>
                  </div>
                  : <p>Le gobelin concerné doit choisir s’il demande une dernière chance ou accepte son sort.</p>}
              </>}
              {yesPhase === 'last_chance_response' && <>
                <h2>Le Seigneur décide du sort du gobelin</h2>
                <p>En cas de clémence, une carte Action est révélée. Sans crânes, le gobelin est épargné.</p>
                {me?.isOverlord
                  ? <div className="guided-action-row">
                    <button className="secondary-button" disabled={busy} onClick={() => void playYesOverlordAction('last_chance_decline')}>Refuser la dernière chance</button>
                    <button className="play-button" disabled={busy} onClick={() => void playYesOverlordAction('last_chance_accept')}>Accorder et tirer une carte</button>
                  </div>
                  : <p>Le Seigneur des Ténèbres doit répondre.</p>}
              </>}
              {yesPhase === 'finished' && <>
                <h2>La partie est terminée</h2>
                <p>{game.players.find((player) => player.watchCount === 3)?.nickname ?? 'Le gobelin'} a reçu son troisième Regard qui tue.</p>
              </>}
              {me?.isOverlord && yesPhase !== 'finished' && yesPhase !== 'last_chance_offer' && yesPhase !== 'last_chance_response' && <>
                <div className="guided-action-row guided-stare-row">
                  <select className="stare-target-select" value={activeStareTargetId} onChange={(event) => { setStareTargetId(event.target.value); setSelected(null) }} disabled={!eligibleStareTargets.length} aria-label="Gobelin destinataire du Regard qui tue">
                    {eligibleStareTargets.length === 0 && <option value="" disabled>Aucun gobelin éligible</option>}
                    {targetPlayers.map((player) => <option key={player.id} value={player.id} disabled={player.watchCount >= 3}>
                      {player.nickname} · {player.watchCount >= 3 ? 'éliminé' : `Nv ${player.watchCount + 1}`}
                    </option>)}
                  </select>
                  {selectedCard?.deckKind === 'stare' && <button className="play-button" disabled={busy || !activeStareTargetId} onClick={() => void playYesOverlordAction('stare', activeStareTargetId, selectedCard.id)}>Attribuer ce Regard qui tue</button>}
                </div>
              </>}
            </section>}
            {game.mode === 'yes_master' && <section className="guided-mode-panel panel" aria-live="polite">
              <span className="eyebrow">OUI, MAÎTRE DES TÉNÈBRES</span>
              <h2>{yesMasterPhase === 'finished' ? 'La partie est terminée' : `Maître : ${currentMaster?.nickname ?? '…'}`}</h2>
              {yesMasterMissionCardIds.length > 0 && <p>Mission : {yesMasterMissionCardIds.map((id) => cardById.get(id)?.title ?? 'Excuse').join(' · ')}</p>}
              {yesMasterPhase === 'master_accuse' && me?.id === currentMaster?.id && <>
                {yesMasterMissionCardIds.length < 3
                  ? <button className="play-button" disabled={busy} onClick={() => void playYesMasterAction('start_mission')}>Piocher les trois cartes de mission</button>
                  : <div className="guided-action-row">
                    <select className="stare-target-select" value={yesMasterTargetId} onChange={(event) => setStareTargetId(event.target.value)} aria-label="Joueur accusé par le Maître">
                      {yesMasterPlayers.map((player) => <option key={player.id} value={player.id}>{player.nickname}</option>)}
                    </select>
                    <button className="play-button" disabled={busy || !yesMasterTargetId} onClick={() => void playYesMasterAction('accuse', yesMasterTargetId)}>Accuser ce joueur</button>
</div>}
              </>}
              {yesMasterPhase === 'master_accuse' && me?.id !== currentMaster?.id && <p>Le Maître prépare la mission ou désigne le prochain joueur.</p>}
              {yesMasterPhase === 'master_draw' && game.modeState.currentPlayerId === myPlayerId && <>
                <p>Choisis les cartes Action à défausser, puis complète ta main à 3 Actions et 5 Excuses.</p>
                <div className="master-discard-list">
                  {(me?.actions ?? []).map((id) => <label key={id}>
                    <input type="checkbox" checked={masterDiscardActionIds.includes(id)} onChange={() => setMasterDiscardActionIds((ids) => ids.includes(id) ? ids.filter((item) => item !== id) : [...ids, id])} />
                    {cardById.get(id)?.title ?? 'Action'}
                  </label>)}
                </div>
                <button className="play-button" disabled={busy} onClick={() => void playYesMasterAction('prepare_turn', undefined, undefined, undefined, masterDiscardActionIds)}>Refaire ma main</button>
              </>}
              {yesMasterPhase === 'master_draw' && game.modeState.currentPlayerId !== myPlayerId && <p>{game.players.find((player) => player.id === game.modeState.currentPlayerId)?.nickname ?? 'Le joueur'} complète sa main.</p>}
              {yesMasterPhase === 'master_response' && game.modeState.currentPlayerId === myPlayerId && <>
                <p>Réponds à la mission avec une carte Excuse{yesMasterRequiredExcuseType ? ` de type ${EXCUSE_TYPE_LABELS[yesMasterRequiredExcuseType]}` : ''}.</p>
                {selectedCard?.deckKind === 'excuse' && cardById.get(selectedCard.id)?.type === 'special' && !yesMasterRequiredExcuseType && <select className="stare-target-select" value={wildCardType} onChange={(event) => setWildCardType(event.target.value as ExcuseType)} aria-label="Type choisi pour l’excuse fantaisiste">
                  {Object.entries(EXCUSE_TYPE_LABELS).map(([type, label]) => <option key={type} value={type}>{label}</option>)}
                </select>}
                {selectedCard?.deckKind === 'excuse' && <button className="play-button" disabled={busy || !yesMasterSelectedExcuseFits} onClick={() => void playYesMasterAction('play_excuse', undefined, selectedCard.id, cardById.get(selectedCard.id)?.type === 'special' ? yesMasterRequiredExcuseType ?? wildCardType : undefined)}>Jouer cette excuse</button>}
              </>}
              {yesMasterPhase === 'master_response' && game.modeState.currentPlayerId !== myPlayerId && <p>{game.players.find((player) => player.id === game.modeState.currentPlayerId)?.nickname ?? 'Le joueur'} répond à la mission.</p>}
              {yesMasterPhase === 'master_interaction' && <>
                <p>Une excuse est posée. Le Maître peut la remettre en cause ; le joueur peut accuser à son tour.</p>
                {me?.id === currentMaster?.id && <div className="guided-action-row">
                  {selectedCard?.deckKind === 'action' && selectedCard.type === 'special' && ['doigt', 'main-doigt'].includes(selectedCard.effect ?? '') && <select className="stare-target-select" value={wildCardType} onChange={(event) => setWildCardType(event.target.value as ExcuseType)} aria-label="Type demandé par la carte fantaisiste">
                    {Object.entries(EXCUSE_TYPE_LABELS).map(([type, label]) => <option key={type} value={type}>{label}</option>)}
                  </select>}
                  {selectedCard?.deckKind === 'action' && ['doigt', 'main-doigt'].includes(selectedCard.effect ?? '') && <button className="secondary-button" disabled={busy} onClick={() => void playYesMasterAction('challenge', undefined, selectedCard.id, selectedCard.type === 'special' ? wildCardType : undefined)}>Demander des précisions</button>}
                  <select className="stare-target-select" value={yesMasterTargetId} onChange={(event) => setStareTargetId(event.target.value)} aria-label="Prochain joueur choisi par le Maître">
                    {yesMasterPlayers.map((player) => <option key={player.id} value={player.id}>{player.nickname}</option>)}
                  </select>
                  <button className="secondary-button" disabled={busy || !yesMasterTargetId} onClick={() => void playYesMasterAction('choose_next', yesMasterTargetId)}>Choisir le prochain joueur</button>
                </div>}
                {game.modeState.currentPlayerId === myPlayerId && <div className="guided-action-row">
                  <select className="stare-target-select" value={yesMasterAccuseTargets.find((player) => player.id === stareTargetId)?.id ?? yesMasterAccuseTargets[0]?.id ?? ''} onChange={(event) => setStareTargetId(event.target.value)} aria-label="Joueur accusé">
                    {yesMasterAccuseTargets.map((player) => <option key={player.id} value={player.id}>{player.nickname}</option>)}
                  </select>
                  {selectedCard?.deckKind === 'action' && selectedCard.type === 'special' && ['doigt', 'main-doigt'].includes(selectedCard.effect ?? '') && <select className="stare-target-select" value={wildCardType} onChange={(event) => setWildCardType(event.target.value as ExcuseType)} aria-label="Type demandé par la carte fantaisiste">
                    {Object.entries(EXCUSE_TYPE_LABELS).map(([type, label]) => <option key={type} value={type}>{label}</option>)}
                  </select>}
                  {selectedCard?.deckKind === 'action' && ['doigt', 'main-doigt'].includes(selectedCard.effect ?? '') && <button className="play-button" disabled={busy} onClick={() => void playYesMasterAction('player_accuse', yesMasterAccuseTargets.find((player) => player.id === stareTargetId)?.id ?? yesMasterAccuseTargets[0]?.id, selectedCard.id, selectedCard.type === 'special' ? wildCardType : undefined)}>Accuser ce joueur</button>}
                </div>}
                {me?.id !== currentMaster?.id && game.modeState.currentPlayerId !== myPlayerId && interruptibleActionIds.length > 0 && (me?.excuses.length ?? 0) > 0 && <div className="guided-action-row">
                  <select className="stare-target-select" value={activeMasterInterruptActionId} onChange={(event) => setMasterInterruptActionId(event.target.value)} aria-label="Carte Interruption">
                    {interruptibleActionIds.map((id) => <option key={id} value={id}>{cardById.get(id)?.title ?? 'Interruption'}</option>)}
                  </select>
                  <select className="stare-target-select" value={activeInterruptExcuseId} onChange={(event) => setInterruptExcuseId(event.target.value)} aria-label="Excuse à jouer avec l’interruption">
                    {me?.excuses.map((id) => <option key={id} value={id}>{cardById.get(id)?.title ?? 'Excuse'}</option>)}
                  </select>
                  <button className="secondary-button" disabled={busy || !activeInterruptExcuseId || !activeMasterInterruptActionId || !yesMasterInterruptExcuseMatches} onClick={() => void playYesMasterAction('interrupt', undefined, activeMasterInterruptActionId, cardById.get(activeInterruptExcuseId)?.type === 'special' ? yesMasterActiveExcuseType ?? undefined : undefined, [], activeInterruptExcuseId)}>Interrompre avec cette excuse</button>
                </div>}
              </>}
              {yesMasterPhase === 'master_interrupt_silence' && <>
                <p>{game.players.find((player) => player.id === game.modeState.pendingInterruptPlayerId)?.nickname ?? 'Un joueur'} a tenté d’interrompre. Le Maître peut faire taire cette interruption.</p>
                {me?.id === currentMaster?.id && selectedCard?.deckKind === 'action' && ['main', 'main-doigt'].includes(selectedCard.effect ?? '') && <button className="secondary-button" disabled={busy} onClick={() => void playYesMasterAction('silence', undefined, selectedCard.id)}>Faire taire l’interruption</button>}
                {game.modeState.pendingInterruptPlayerId === myPlayerId && <button className="play-button" disabled={busy} onClick={() => void playYesMasterAction('complete_interrupt')}>Continuer mon interruption</button>}
              </>}
              {yesMasterPhase === 'master_interruption_response' && game.modeState.currentPlayerId === myPlayerId && <>
                <p>Tu peux répondre à l’interruption avec une autre excuse du même type ou passer à l’ajustement au Regard.</p>
                {selectedCard?.deckKind === 'excuse' && <button className="play-button" disabled={busy || !yesMasterSelectedExcuseMatchesActive} onClick={() => void playYesMasterAction('counter_interrupt', undefined, selectedCard.id, cardById.get(selectedCard.id)?.type === 'special' ? yesMasterActiveExcuseType ?? undefined : undefined)}>Répondre à l’interruption</button>}
                <button className="secondary-button" disabled={busy} onClick={() => void playYesMasterAction('accept_interrupt')}>Accepter l’interruption</button>
              </>}
              {yesMasterPhase === 'master_challenge' && game.modeState.currentPlayerId === myPlayerId && <>
                <p>Réponds avec une excuse de type {yesMasterRequiredExcuseType ? EXCUSE_TYPE_LABELS[yesMasterRequiredExcuseType] : 'demandé'}.</p>
                {selectedCard?.deckKind === 'excuse' && <button className="play-button" disabled={busy || !yesMasterSelectedExcuseFits} onClick={() => void playYesMasterAction('answer_challenge', undefined, selectedCard.id, cardById.get(selectedCard.id)?.type === 'special' ? yesMasterRequiredExcuseType ?? undefined : undefined)}>Répondre au Maître</button>}
                {!yesMasterCanAnswerChallenge && <button className="secondary-button" disabled={busy} onClick={() => void playYesMasterAction('fail_challenge')}>Je n’ai pas d’excuse de ce type</button>}
              </>}
              {yesMasterPhase === 'master_challenge' && game.modeState.currentPlayerId !== myPlayerId && <p>Le joueur doit répondre au type demandé par le Maître.</p>}
              {yesMasterPhase === 'master_adjustment' && <>
                <p>{game.players.find((player) => player.id === game.modeState.currentPlayerId)?.nickname ?? 'Le joueur'} doit recevoir un Regard qui tue, sauf si le Maître accorde sa pitié.</p>
                {game.modeState.currentPlayerId === myPlayerId && selectedCard?.deckKind === 'action' && selectedCard.hasSkulls === false && <button className="secondary-button" disabled={busy} onClick={() => void playYesMasterAction('ask_mercy', undefined, selectedCard.id)}>Demander la pitié</button>}
                {me?.id === currentMaster?.id && <button className="play-button" disabled={busy} onClick={() => void playYesMasterAction('award_stare')}>Attribuer un Regard qui tue</button>}
              </>}
              {yesMasterPhase === 'master_mercy_response' && <>
                <p>Le Maître peut accepter la demande ou la refuser avec une carte Action sans crâne.</p>
                {me?.id === currentMaster?.id && <div className="guided-action-row">
                  <button className="secondary-button" disabled={busy} onClick={() => void playYesMasterAction('grant_mercy')}>Accorder la pitié</button>
                  {selectedCard?.deckKind === 'action' && selectedCard.hasSkulls === false && <button className="play-button" disabled={busy} onClick={() => void playYesMasterAction('deny_mercy', undefined, selectedCard.id)}>Refuser la pitié</button>}
                </div>}
              </>}
              {yesMasterPhase === 'finished' && <p>Gagnant(s) : {(Array.isArray(game.modeState.winnerPlayerIds) ? game.modeState.winnerPlayerIds : []).map((id) => game.players.find((player) => player.id === id)?.nickname ?? 'Joueur').join(', ') || 'Aucun survivant'}.</p>}
            </section>}
            {game.mode === 'brief' && <section className="brief-mode-panel panel" aria-live="polite">
              <span className="eyebrow">EN BREF, SEIGNEUR DES TÉNÈBRES</span>
              {briefPhase === 'story_selection' && (game.myGuidedStory ? (
                <>
                  <h2>Ton histoire est envoyée</h2>
                  <p>Ta sélection reste cachée aux autres joueurs jusqu’à la révélation.</p>
                  <div className="brief-story-cards brief-own-cards">
                    {game.myGuidedStory.cardIds.map((id, index) => {
                      const card = cardById.get(id)
                      return card ? <CardTile key={id} card={card} compact index={index} /> : null
                    })}
                  </div>
                  <p className="brief-progress">{briefSubmittedCount}/{game.players.length} histoires envoyées.</p>
                  <p className="brief-own-story">{game.myGuidedStory.storyText}</p>
                </>
              ) : (
                <>
                  <h2>Compose ton histoire avec six cartes</h2>
                  <p>Sélectionne six cartes dans ta main, écris ton histoire, puis envoie-la. Les histoires restent secrètes jusqu’à la révélation. {briefSubmittedCount}/{game.players.length} joueurs ont terminé.</p>
                  <label htmlFor="brief-story-text">Ton histoire</label>
                  <textarea id="brief-story-text" maxLength={1200} value={briefStoryText} onChange={(event) => setBriefStoryText(event.target.value)} />
                  <div className="brief-submit-row">
                    <span>{briefSelectionIds.length}/6 cartes · {briefStoryText.trim().length}/1200 caractères</span>
                    <button className="play-button" disabled={busy || briefSelectionIds.length !== 6 || !briefStoryText.trim()} onClick={() => void submitBriefStory()}>Envoyer mon histoire</button>
                  </div>
                </>
              ))}
              {briefPhase === 'story_vote' && <>
                <h2>Vote pour ton histoire préférée</h2>
                <div className="brief-story-list">
                  {game.guidedStories.map((story) => {
                    const author = game.players.find((player) => player.id === story.playerId)
                    return <article className="brief-story" key={story.playerId}>
                      <h3>{author?.nickname ?? 'Joueur'}</h3>
                      <p>{story.storyText}</p>
                      <div className="brief-story-cards">
                        {story.cardIds.map((id, index) => {
                          const card = cardById.get(id)
                          return card ? <CardTile key={id} card={card} compact index={index} /> : null
                        })}
                      </div>
                      {story.playerId !== myPlayerId && <button className="secondary-button" disabled={busy || briefHasVoted} onClick={() => void voteBriefStory(story.playerId)}>
                        {briefHasVoted ? 'Vote enregistré' : 'Voter pour cette histoire'}
                      </button>}
                    </article>
                  })}
                </div>
              </>}
              {briefPhase === 'finished' && <>
                <h2>Le vote est terminé</h2>
                <p>Histoire{briefWinners.length === 1 ? '' : 's'} gagnante{briefWinners.length === 1 ? '' : 's'} : {briefWinners.map((id) => game.players.find((player) => player.id === id)?.nickname ?? 'Joueur').join(', ') || 'aucune'}.</p>
                <div className="brief-story-list">
                  {game.guidedStories.filter((story) => briefWinners.includes(story.playerId)).map((story) => <article className="brief-story" key={story.playerId}>
                    <h3>{game.players.find((player) => player.id === story.playerId)?.nickname ?? 'Joueur'}</h3>
                    <p>{story.storyText}</p>
                    <div className="brief-story-cards">{story.cardIds.map((id, index) => {
                      const card = cardById.get(id)
                      return card ? <CardTile key={id} card={card} compact index={index} /> : null
                    })}</div>
                  </article>)}
                </div>
              </>}
            </section>}
            {game.mode === 'no_overlord' && <section className="guided-mode-panel panel" aria-live="polite">
              <span className="eyebrow">NON, SEIGNEUR DES TÉNÈBRES</span>
              <p>{noVariant === 'long' ? 'Variante longue : la partie se termine lorsque tous les gobelins sont morts.' : 'Variante courte : la partie se termine lorsque la mission est réussie.'}</p>
              <p className="brief-progress">Si le Maître n’a plus de Regard, le compte de surveillance d’un gobelin augmente quand même.</p>
              {noPhase === 'mission_choose' && <>
                <h2>Choisis la carte de mission</h2>
                <p>Les trois premières cartes Excuse sont retournées. Choisis-en une comme objectif de mission.</p>
                <div className="brief-story-cards">
                  {noMissionCandidates.map((id) => {
                    const card = cardById.get(id)
                    return card ? <CardTile key={id} card={card} compact selected={selectedCard?.id === id} onClick={() => selectHandCard(id, card.deckKind)} /> : null
                  })}
                </div>
                {selectedCard && noMissionCandidates.includes(selectedCard.id)
                  ? <button className="play-button" disabled={busy} onClick={() => void playNoOverlordAction('choose_mission', undefined, selectedCard.id)}>Choisir cette carte comme mission</button>
                  : <p>Sélectionne une carte parmi les trois pour lancer la mission.</p>}
              </>}
              {noPhase === 'alliances' && <>
                {me?.isOverlord ? <>
                  <h2>Alliés et ennemis</h2>
                  <p>Les gobelins choisissent un allié et un ennemi. La mission commence quand chacun a validé.</p>
                  <div className="no-alliance-list">
                    {noHeroIds.map((id) => {
                      const player = game.players.find((candidate) => candidate.id === id)
                      const alliance = isRecord(noAlliances[id]) ? noAlliances[id] : null
                      return <div key={id}><span>{player?.nickname ?? 'Gobelin'}</span><span>{alliance?.allyCardId && alliance?.enemyCardId
                        ? `${cardById.get(String(alliance.allyCardId))?.title ?? 'Allié'} / ${cardById.get(String(alliance.enemyCardId))?.title ?? 'Ennemi'}`
                        : 'En attente…'}</span></div>
                    })}
                  </div>
                  {noAllAlliesReady
                    ? <p className="brief-progress">Toutes les alliances sont prêtes.</p>
                    : <p>En attente des choix des gobelins…</p>}
                </> : myAlliance ? <>
                  <h2>Tes alliés</h2>
                  <p>Allié : {cardById.get(String(myAlliance.allyCardId))?.title ?? '…'} · Ennemi : {cardById.get(String(myAlliance.enemyCardId))?.title ?? '…'}</p>
                  <p>Tu peux utiliser ton allié pour garantir une action et remplir ta main d’excuses.</p>
                </> : <>
                  <h2>Choisis ton allié et ton ennemi</h2>
                  <p>Choisis une carte Action ou Excuse comme allié, et une autre carte comme ennemi.</p>
                  <div className="guided-action-row">
                    <select className="stare-target-select" value={allianceAllyId} onChange={(event) => setAllianceAllyId(event.target.value)} aria-label="Carte alliée">
                      <option value="">Allié…</option>
                      {game.cardIds.map((id) => {
                        const card = cardById.get(id)
                        return card ? <option key={id} value={id}>{card.title}</option> : null
                      })}
                    </select>
                    <select className="stare-target-select" value={allianceEnemyId} onChange={(event) => setAllianceEnemyId(event.target.value)} aria-label="Carte ennemie">
                      <option value="">Ennemi…</option>
                      {game.cardIds.map((id) => {
                        const card = cardById.get(id)
                        return card ? <option key={id} value={id}>{card.title}</option> : null
                      })}
                    </select>
                    <button className="play-button" disabled={busy || !allianceAllyId || !allianceEnemyId || allianceAllyId === allianceEnemyId} onClick={() => void playNoOverlordAction('choose_alliance', undefined, allianceAllyId, undefined, undefined, allianceEnemyId)}>Valider mes alliés</button>
                  </div>
                </>}
              </>}
              {noPhase === 'adventure' && <>
                {noGmCanAct || noHeroCanAct ? <>
                  <h2>{noGmCanAct ? 'Tour du Maître du jeu' : `Tour de ${game.players.find((player) => player.id === noCurrentPlayer)?.nickname ?? '…'}`}</h2>
                  {noGmCanAct ? <>
                    <p>Pose un piège, joue un ennemi, pioche trois excuses ou inflige un Regard qui tue.</p>
                    <div className="guided-action-row guided-stare-row">
                      {selectedCard?.deckKind === 'excuse' && <button className="play-button" disabled={busy} onClick={() => void playNoOverlordAction('gm_play_trap', undefined, selectedCard.id)}>Poser ce piège</button>}
                      <select className="stare-target-select" value={noGmEnemyTarget} onChange={(event) => setNoGmEnemyTarget(event.target.value)} aria-label="Gobelin dont l’ennemi est posé">
                        <option value="">Ennemi à poser…</option>
                        {noHeroIds.filter((id) => !noDead.includes(id)).map((id) => {
                          const alliance = isRecord(noAlliances[id]) ? noAlliances[id] : null
                          const player = game.players.find((candidate) => candidate.id === id)
                          return alliance?.enemyCardId ? <option key={id} value={id}>{player?.nickname ?? 'Gobelin'} — {cardById.get(String(alliance.enemyCardId))?.title ?? 'Ennemi'}</option> : null
                        })}
                      </select>
                      <button className="secondary-button" disabled={busy || !noGmEnemyTarget} onClick={() => void playNoOverlordAction('gm_play_enemy', noGmEnemyTarget)}>Poser cet ennemi</button>
                      <button className="secondary-button" disabled={busy} onClick={() => void playNoOverlordAction('gm_refill')}>Piocher 3 excuses</button>
                      <select className="stare-target-select" value={noGmStareTarget} onChange={(event) => setNoGmStareTarget(event.target.value)} aria-label="Gobelin destinataire d’un Regard">
                        <option value="">Regard à infliger…</option>
                        {game.players.filter((player) => !player.isOverlord && !noDead.includes(player.id)).map((player) => <option key={player.id} value={player.id}>{player.nickname} · Nv {player.watchCount + 1}</option>)}
                      </select>
                      <button className="secondary-button" disabled={busy || !noGmStareTarget} onClick={() => void playNoOverlordAction('gm_stare', noGmStareTarget)}>Infliger un Regard</button>
                      <button className="secondary-button" disabled={busy} onClick={() => void playNoOverlordAction('gm_pass')}>Passer</button>
                    </div>
                  </> : <>
                    <p>Raconte ta mésaventure. Tu peux jouer l’excuse sélectionnée, utiliser ton allié ou passer.</p>
                    <div className="guided-action-row">
                      {selectedCard?.deckKind === 'excuse' && <button className="play-button" disabled={busy} onClick={() => void playNoOverlordAction('hero_play_excuse', undefined, selectedCard.id)}>Jouer cette excuse</button>}
                      {Boolean(myAlliance?.allyCardId) && <button className="secondary-button" disabled={busy} onClick={() => void playNoOverlordAction('hero_use_ally')}>Utiliser mon allié</button>}
                      <button className="secondary-button" disabled={busy} onClick={() => void playNoOverlordAction('hero_pass')}>Passer</button>
                    </div>
                  </>}
                </> : <p>{noCurrentPlayer && game.players.find((player) => player.id === noCurrentPlayer)
                  ? `${game.players.find((player) => player.id === noCurrentPlayer)?.nickname} agit.`
                  : 'La partie attend le tour du joueur concerné.'}</p>}
              </>}
              {noPhase === 'resolution' && <>
                <h2>Résolution</h2>
                {noLastResult && <p>
                  {noLastResult.playerId === myPlayerId ? 'Tu as joué ton action.' : `${game.players.find((player) => player.id === noLastResult.playerId)?.nickname ?? 'Un joueur'} a joué son action.`}
                  {noLastResult.skipped ? ' Le tour a été passé.' : noLastResult.gmAction ? ' Le Maître du jeu a joué.' : noLastResult.success === false ? ' L’action a échoué : un Regard qui tue peut être infligé.' : ' L’action a réussi.'}
                </p>}
                {noCanContinue && <button className="play-button" disabled={busy} onClick={() => void playNoOverlordAction('resolution_continue')}>Continuer</button>}
              </>}
              {noPhase === 'finished' && <>
                <h2>La partie est terminée</h2>
                <p>{noReason === 'mission' ? 'Les gobelins ont accompli la mission.' : noReason === 'overlord' ? 'Tous les gobelins sont morts.' : 'La partie s’est terminée.'}</p>
                <p>{noWinners.length > 0 ? `Gagnant(s) : ${noWinners.map((id) => game.players.find((player) => player.id === id)?.nickname ?? 'Gobelin').join(', ')}.` : 'Le Maître du jeu remporte la partie.'}</p>
              </>}
            </section>}
            {game.mode === 'i_am_overlord' && <section className="guided-mode-panel panel" aria-live="polite">
              <span className="eyebrow">JE SUIS SEIGNEUR DES TÉNÈBRES</span>
              <p>Le camp qui épuise toutes ses cartes perd. Le Seigneur agit après tous les adversaires.</p>
              {iAmPhase === 'finished' ? <>
                <h2>La partie est terminée</h2>
                <p>{iAmReason === 'overlord_exhausted' ? 'Le Seigneur n’a plus de cartes : les adversaires gagnent.' : iAmReason === 'adversaries_exhausted' ? 'Les adversaires n’ont plus de cartes : le Seigneur gagne.' : 'La partie s’est terminée.'}</p>
                <p>{iAmWinners.length > 0 ? `Gagnant(s) : ${iAmWinners.map((id) => game.players.find((player) => player.id === id)?.nickname ?? 'Joueur').join(', ')}.` : 'Aucun.'}</p>
              </> : <>
                {iAmIsOverlordTurn ? <>
                  <h2>Tour du Seigneur</h2>
                  <p>Obstacles en jeu : {iAmObstacles.length}. Pioche restante : Seigneur {iAmOverlordDeckCount}, adversaires {iAmAdversaryDeckCount}.</p>
                  <div className="guided-action-row">
                    {selectedCard?.deckKind === 'excuse' && <button className="play-button" disabled={busy || iAmObstacles.length === 0} onClick={() => void playIAmOverlordAction('overlord_resolve', undefined, selectedCard.id)}>Résoudre l’obstacle</button>}
                    {selectedCard?.deckKind === 'action' && ['doigt', 'main-doigt'].includes(selectedCard.effect ?? '') && <button className="secondary-button" disabled={busy || iAmObstacles.length === 0} onClick={() => void playIAmOverlordAction('overlord_recover', undefined, selectedCard.id)}>Récupérer un obstacle</button>}
                    {selectedCard?.deckKind === 'action' && ['main', 'main-doigt'].includes(selectedCard.effect ?? '') && <>
                      <select className="stare-target-select" value={iAmInterruptExcuseId} onChange={(event) => setIAmInterruptExcuseId(event.target.value)} aria-label="Excuse à jouer avec l’interruption">
                        <option value="">Excuse…</option>
                        {(me?.excuses ?? []).map((id) => <option key={id} value={id}>{cardById.get(id)?.title ?? 'Excuse'}</option>)}
                      </select>
                      <button className="secondary-button" disabled={busy || !iAmInterruptExcuseValid || iAmObstacles.length === 0} onClick={() => void playIAmOverlordAction('overlord_interrupt', undefined, selectedCard.id, iAmInterruptExcuseId)}>Interrompre l’obstacle</button>
                    </>}
                    {selectedCard?.deckKind === 'stare' && <button className="secondary-button" disabled={busy} onClick={() => void playIAmOverlordAction('overlord_resurrect', undefined, selectedCard.id)}>Resusciter des excuses</button>}
                    {selectedCard?.deckKind === 'action' && selectedCard.effect === 'pouce' && <button className="secondary-button" disabled={busy} onClick={() => void playIAmOverlordAction('overlord_swap', undefined, selectedCard.id)}>Échanger les cartes des camps</button>}
                    <button className="secondary-button" disabled={busy} onClick={() => void playIAmOverlordAction('overlord_snoop')}>Jouer une carte adverse sans la regarder</button>
                    <button className="secondary-button" disabled={busy} onClick={() => void playIAmOverlordAction('overlord_pass')}>Passer</button>
                  </div>
                  <p className="brief-progress">Une interruption nécessite une Excuse (sans correspondance obligatoire). Résoudre ou récupérer une carte consomme le premier obstacle. Après une action, la main se complète depuis la pioche du camp. Snoop : le joueur choisit s'il pioche une carte Excuse ou Action dans la main adverse. Pouce : le Seigneur récupère toutes les cartes des joueurs, puis donne les siennes réparties aux adversaires.</p>
                  <p className="brief-progress">Le Snoop retire une carte Action adverse et la compte comme jouée sans appliquer son effet. L’échange redistribue les cartes restantes : 6 au Seigneur, 2 par adversaire, le reste aux pioches. Passer avec des obstacles en jeu termine le tour et conserve les obstacles.</p>
                </> : iAmIsAdversaryTurn ? <>
                  <h2>Ton tour d’adversaire</h2>
                  <p>Pose une carte Excuse comme obstacle ou passe.</p>
                  <div className="guided-action-row">
                    {selectedCard?.deckKind === 'excuse' && <button className="play-button" disabled={busy} onClick={() => void playIAmOverlordAction('adversary_create_obstacle', undefined, selectedCard.id)}>Poser cet obstacle</button>}
                    <button className="secondary-button" disabled={busy} onClick={() => void playIAmOverlordAction('adversary_pass')}>Passer</button>
                  </div>
                </> : <p>{iAmCurrent && game.players.find((player) => player.id === iAmCurrent)
                  ? `${game.players.find((player) => player.id === iAmCurrent)?.nickname} agit.`
                  : 'La partie attend le tour du joueur concerné.'}</p>}
                {iAmObstacles.length > 0 && <div className="no-alliance-list">
                  {iAmObstacles.map((obstacle, index) => {
                    const card = cardById.get(String(obstacle.cardId))
                    const owner = game.players.find((player) => player.id === String(obstacle.playerId))
                    return <div key={`${obstacle.playerId}-${index}`}><span>{owner?.nickname ?? 'Adversaire'}</span><span>{card?.title ?? 'Obstacle'}</span></div>
                  })}
                </div>}
                {iAmLastResult && <p><span className="brief-progress">Dernière action : {iAmLastResult.resurrected ? `${iAmLastResult.resurrected} excuse(s) ressuscitée(s)` : iAmLastResult.swapped ? 'Les cartes des camps ont été échangées.' : iAmLastResult.snooped ? 'Une carte adverse a été jouée.' : iAmLastResult.skipped ? 'Le tour a été passé.' : 'Action enregistrée.'}</span></p>}
              </>}
            </section>}
            <div
              className={`play-table ${isDragOverTable ? 'is-drop-target' : ''}`}
              onDragOver={(event) => { event.preventDefault(); setIsDragOverTable(true) }}
              onDragLeave={() => setIsDragOverTable(false)}
              onDrop={dropCard}
            >
              {archivedBoardCards.length > 0 && <button className="archived-stack" onClick={() => setArchivedCardsOpen(true)} aria-label={`Afficher les ${archivedBoardCards.length} cartes jouées empilées`}>
                <span className="archived-stack-fan" aria-hidden="true"><i /><i /><i /></span>
                <span>{archivedBoardCards.length} rangée{archivedBoardCards.length === 1 ? '' : 's'}</span>
              </button>}
              {visibleBoardCards.length === 0 ? (
                <div className="empty-table">
                  <span className="empty-symbol">✧</span>
                  <h3>{archivedBoardCards.length > 0 ? 'Toutes les cartes sont empilées' : 'La table est encore vierge'}</h3>
                  <p>{archivedBoardCards.length > 0 ? 'Clique sur la pile en haut à gauche pour les consulter.' : 'Pose une carte ou attribue un regard pour commencer le récit.'}</p>
                </div>
              ) : (
                <div className="played-cards" aria-label="Cartes jouées">
                  {visibleBoardCards.map((entry, index) => {
                    const card = cardById.get(entry.cardId)
                    const owner = game.players.find((player) => player.id === entry.playerId)
                    if (!card) return null
                    const previousCard = index > 0 ? cardById.get(visibleBoardCards[index - 1].cardId) : undefined
                    const stackOnPrevious = previousCard?.effect === 'main'
                      || (previousCard?.effect === 'doigt' && card.deckKind === 'excuse')
                    return <div className="played-card-wrap" key={entry.id}>
                      <CardTile card={card} compact index={index} stackOnPrevious={stackOnPrevious} selected={pinnedCardId === card.id} onHoverChange={setHoveredCardId} onClick={(event) => openPlayedCard(event, entry)} />
                      <span className="played-card-owner">{entry.deckKind === 'stare'
                        ? `${owner?.nickname ?? 'Seigneur des Ténèbres'} → ${game.players.find((player) => player.id === entry.targetPlayerId)?.nickname ?? 'Gobelin'}`
                        : owner?.nickname ?? 'Gobelin'}</span>
                    </div>
                  })}
                </div>
              )}
              <div className="table-caption"><span>LE RÉCIT SE CONSTRUIT ICI</span><span>{game.board.length} CARTE{game.board.length === 1 ? '' : 'S'} JOUÉE{game.board.length === 1 ? '' : 'S'}</span></div>
            </div>

            <section className="hand-section">
              <div className="hand-heading">
<div><span className="eyebrow">{overlordHandMode ? 'TES CARTES DU SEIGNEUR' : game.mode === 'brief' ? 'TES CARTES POUR L’HISTOIRE' : 'TES CARTES'}{me && (!me.isOverlord || game.mode === 'yes_master') && me.watchCount > 0 && ` · ${me.watchCount} ${me.watchCount === 1 ? 'Regard noir' : 'Regards noirs'}`}</span><h2>{overlordHandMode ? 'Main du Seigneur des Ténèbres' : 'Ta main'} <span>{overlordHandMode ? '∞' : handCardCount}</span></h2></div>
                {overlordHandMode ? (
                  <span className="overlord-hint">Sélectionne une carte et choisis une action dans le panneau.</span>
                ) : game.mode === 'brief' ? <span className="brief-hand-hint">Sélectionne 6 cartes pour ton histoire.</span> : game.mode === 'yes_overlord' ? <span className="brief-hand-hint">Joue uniquement pendant ton tour.</span> : game.mode === 'yes_master' ? <span className="brief-hand-hint">Joue tes cartes via les actions guidées.</span> : game.mode === 'no_overlord' || game.mode === 'i_am_overlord' ? <span className="brief-hand-hint">Ta main est gérée par les tours du mode.</span> : <>
                  <button className="draw-button action-draw" onClick={() => void draw('action')} disabled={busy || (deckCounts.actions === 0)}>
                    <img src={`https://lh3.googleusercontent.com/d/${ACTION_BACK_IMAGE_ID}=w80`} alt="" aria-hidden="true" /> Piocher action{deckCounts.actions !== undefined && <small>{deckCounts.actions}</small>}
                  </button>
                  <button className="draw-button excuse-draw" onClick={() => void draw('excuse')} disabled={busy || (deckCounts.excuses === 0)}>
                    <img src={`https://lh3.googleusercontent.com/d/${EXCUSE_BACK_IMAGE_ID}=w80`} alt="" aria-hidden="true" /> Piocher excuse{deckCounts.excuses !== undefined && <small>{deckCounts.excuses}</small>}
                  </button>
                </>}
              </div>
              <div className="hand-cards">
                {(me?.actions ?? []).map((id) => {
                  const card = cardById.get(id)
                  return card ? <CardTile key={id} card={card} selected={game.mode === 'brief' ? briefSelectionIds.includes(id) : selected?.cardId === id} dragging={draggingCardId === id} onHoverChange={setHoveredCardId} onDragStart={game.mode === 'freeplay' ? (event) => dragCard(event, id) : undefined} onDragEnd={game.mode === 'freeplay' ? () => setDraggingCardId(null) : undefined} onClick={() => game.mode === 'brief' ? toggleBriefCard(id) : selectHandCard(id, 'action')} /> : null
                })}
                {(me?.excuses ?? []).map((id) => {
                  const card = cardById.get(id)
                  return card ? <CardTile key={id} card={card} selected={game.mode === 'brief' ? briefSelectionIds.includes(id) : selected?.cardId === id} dragging={draggingCardId === id} onHoverChange={setHoveredCardId} onDragStart={game.mode === 'freeplay' ? (event) => dragCard(event, id) : undefined} onDragEnd={game.mode === 'freeplay' ? () => setDraggingCardId(null) : undefined} onClick={() => game.mode === 'brief' ? toggleBriefCard(id) : selectHandCard(id, 'excuse')} /> : null
                })}
                {renderStareCards.map((card) => {
                  const id = card.id
                  return <CardTile key={id} card={card} selected={selected?.cardId === id} dragging={draggingCardId === id} onHoverChange={setHoveredCardId} onClick={() => selectHandCard(id, 'stare')} />
                })}
                {(overlordHandMode ? renderStareCards.length === 0 : handCardCount === 0) && <p className="no-cards">{overlordHandMode
                  ? 'Aucun Regard disponible.'
                  : 'Ta main est vide. Pioche une carte pour continuer.'}</p>}
              </div>
              <div className="hand-footer">
                <span>{game.mode === 'brief'
                  ? game.myGuidedStory ? 'Ton histoire est envoyée ; attends la révélation.' : `${briefSelectionIds.length} carte${briefSelectionIds.length === 1 ? '' : 's'} sélectionnée${briefSelectionIds.length === 1 ? '' : 's'} sur 6.`
                  : overlordHandMode
                    ? 'Sélectionne une carte et choisis une action guidée.'
                    : game.mode === 'yes_master'
                      ? 'Sélectionne tes cartes puis choisis une action guidée.'
                      : game.mode === 'no_overlord' || game.mode === 'i_am_overlord'
                        ? 'Sélectionne une carte et utilise une action guidée.'
                        : 'Choisis une carte ou glisse-la sur le tapis pour la poser.'}</span>
                {(game.mode === 'freeplay' || (game.mode !== 'no_overlord' && game.mode !== 'i_am_overlord')) && (me?.isOverlord ? (
                  <div className="selected-actions overlord-actions">
                    <select className="stare-target-select" value={activeStareTargetId} onChange={(event) => { setStareTargetId(event.target.value); setSelected(null); setHoveredCardId(null) }} disabled={eligibleStareTargets.length === 0} aria-label="Gobelin destinataire du Regard qui tue">
                      {eligibleStareTargets.length === 0 && <option value="" disabled>Aucun niveau disponible</option>}
                      {targetPlayers.map((player) => <option key={player.id} value={player.id} disabled={player.watchCount >= 3}>
                        {player.nickname} · {player.watchCount >= 3 ? 'niveau maximal' : `Nv ${player.watchCount + 1} disponible`}
                      </option>)}
                    </select>
                    {selectedCard?.deckKind === 'stare' && <button className="play-button" onClick={() => void playOrDiscard(false)} disabled={!activeStareTargetId}>Attribuer le regard <span>↗</span></button>}
                  </div>
                ) : selectedCard && <div className="selected-actions">
                  {selectedCard.deckKind === 'stare' ? (
                    <>
                      <button className="play-button" onClick={() => void playOrDiscard(false)} disabled={!activeStareTargetId}>Attribuer le regard <span>↗</span></button>
                    </>
                  ) : (
                    <>
                      <button className="discard-button" onClick={() => void playOrDiscard(true)}>Défausser</button>
                      <button className="play-button" onClick={() => void playOrDiscard(false)}>Poser sur la table <span>↗</span></button>
                    </>
                  )}
                </div>)}
              </div>
            </section>
          </section>
        </div>}
        {archivedCardsOpen && <div className="archive-modal-backdrop" role="presentation" onClick={() => setArchivedCardsOpen(false)}>
          <section className="archive-modal" role="dialog" aria-modal="true" aria-labelledby="archive-modal-title" onClick={(event) => event.stopPropagation()}>
            <header><div><span className="eyebrow">LE RÉCIT</span><h2 id="archive-modal-title">Cartes jouées empilées</h2></div><button className="modal-close" onClick={() => setArchivedCardsOpen(false)} aria-label="Fermer">×</button></header>
            <div className="archive-card-grid">
              {archivedBoardCards.map((entry, index) => {
                const card = cardById.get(entry.cardId)
                const owner = game.players.find((player) => player.id === entry.playerId)
                if (!card) return null
                return <div className="archive-card-wrap" key={entry.id}>
                  <CardTile card={card} compact index={index} selected={pinnedCardId === card.id} onHoverChange={setHoveredCardId} onClick={(event) => openPlayedCard(event, entry)} />
                  <span>{owner?.nickname ?? 'Gobelin'}</span>
                </div>
              })}
            </div>
          </section>
        </div>}
        {boardCardMenu && contextualBoardEntry && <><button className="board-context-dismiss" onClick={() => setBoardCardMenu(null)} aria-label="Fermer le menu de la carte" />
          <div className="board-context-menu" role="menu" style={{ left: boardCardMenu.left, top: boardCardMenu.top }}>
            <span className="board-context-caption">{contextualBoardOwner?.nickname ?? 'Joueur'} · {cardById.get(contextualBoardEntry.cardId)?.title}</span>
            <button role="menuitem" onClick={() => void managePlayedCard('discard')} disabled={busy}>Supprimer du terrain</button>
            <button role="menuitem" onClick={() => void managePlayedCard('return')} disabled={busy || (contextualBoardEntry.deckKind !== 'stare' && contextualBoardOwner?.isOverlord)}>
              Renvoyer à {contextualBoardEntry.deckKind === 'stare' ? 'Seigneur des Ténèbres' : contextualBoardOwner?.nickname ?? 'son propriétaire'}
            </button>
          </div>
        </>}
        {expandedCard && <div className="card-lightbox" role="dialog" aria-modal="true" aria-label={`Illustration de ${expandedCard.title}`} onClick={() => setExpandedCard(null)}>
          <CardArtwork card={expandedCard} className="card-lightbox-artwork" size="large" />
        </div>}
        {(error || notice) && <div className={`toast ${error ? 'toast-error' : ''}`} role={error ? 'alert' : 'status'}>
          <span>{error ? '!' : '✦'}</span>{error || notice}<button onClick={() => { setError(''); setNotice('') }} aria-label="Fermer">×</button>
        </div>}
      </main>
    )
  }

  return (
    <main className="landing">
      <div className="landing-grain" />
      <header className="topbar landing-nav">
        <a className="brand" href="#"><span className="brand-mark">OS</span><span>Oui, Seigneur des Ténèbres</span></a>
        <span className="version-pill">VERSION MINIMALE · FREEPLAY</span>
<button className="suggestion-trigger" onClick={() => { setRulesOpen(true); setError('') }} aria-label="Ouvrir les règles">
          <span aria-hidden="true">📖</span><span className="suggestion-trigger-label">Règles</span>
        </button>
        <SuggestionWidget nickname={nickname.trim() || null} roomId={null} onlineReady={onlineReady} />
        </header>
        {rulesOpen && <div className="suggestion-modal-backdrop" role="presentation" onClick={() => setRulesOpen(false)}>
          <section className="suggestion-modal" role="dialog" aria-modal="true" aria-labelledby="rules-modal-title" onClick={(event) => event.stopPropagation()}>
            <header><div><span className="eyebrow">OSDT · RÈGLES</span><h2 id="rules-modal-title">Règles du jeu</h2></div><button className="modal-close" onClick={() => setRulesOpen(false)} aria-label="Fermer">×</button></header>
            <p>Consulte le document complet des règles ici : <a href="https://docs.google.com/document/d/1FmSyd_Tt05JYVRhnyJqdIwiXAPaZmf-3-XBVw9LQ88U/edit" target="_blank" rel="noopener noreferrer">Ouvrir les règles</a></p>
          </section>
</div>}
      {customCardOpen && <div className="suggestion-modal-backdrop" role="presentation" onClick={() => setCustomCardOpen(false)}>
        <section className="suggestion-modal" role="dialog" aria-modal="true" aria-labelledby="custom-card-modal-title" onClick={(event) => event.stopPropagation()}>
          <header><div><span className="eyebrow">OSDT · CARTE PERSONNALISÉE</span><h2 id="custom-card-modal-title">Créer une carte</h2></div><button className="modal-close" onClick={() => setCustomCardOpen(false)} aria-label="Fermer">×</button></header>
          <div className="custom-card-form">
            <label>Titre <input value={customCardTitle} onChange={(e) => setCustomCardTitle(e.target.value)} maxLength={60} placeholder="Titre de la carte" /></label>
            <label>Description <textarea value={customCardDescription} onChange={(e) => setCustomCardDescription(e.target.value)} maxLength={500} placeholder="Description de la carte" rows={3} /></label>
            <label>Type <select value={customCardType} onChange={(e) => setCustomCardType(e.target.value)}>
              {['item','place','character','monster','event','special'].map((t) => <option key={t} value={t}>{t}</option>)}
            </select></label>
            <label>URL de l'image <input value={customCardImageUrl} onChange={(e) => setCustomCardImageUrl(e.target.value)} placeholder="https://..." /></label>
            <div className="custom-card-preview">
              <div className="custom-card-blank">
                {customCardImageUrl && <img src={customCardImageUrl} alt="" className="custom-card-image" />}
                <span className="custom-card-symbol">{customCardType}</span>
                <span className="custom-card-title">{customCardTitle || 'Titre'}</span>
                <span className="custom-card-description">{customCardDescription || 'Description'}</span>
              </div>
            </div>
          </div>
        </section>
</div>}
      <section className="start-card">
        <div className="start-intro">
          <span className="eyebrow">QUE LE RÉCIT COMMENCE</span>
          <h2>Installez-vous à la table</h2>
          <p>Choisissez un pseudo puis créez une salle ou rejoignez vos compagnons.</p>
        </div>
        <fieldset className="mode-picker">
          <legend className="field-label">MODE DE RÈGLES</legend>
          <div className="mode-options">
            {GAME_MODES.map((mode) => <label className="mode-option" key={mode.id}>
              <input type="radio" name="game-mode" value={mode.id} checked={selectedMode === mode.id} onChange={() => setSelectedMode(mode.id)} />
              <span><strong>{mode.title}</strong><small>{mode.description}</small></span>
            </label>)}
          </div>
          {selectedMode === 'yes_overlord' && <label className="mode-setting">
            <span>Cartes excuse par main</span>
            <input type="number" min="1" max="10" value={excuseHandSize} onChange={(event) => setExcuseHandSize(Math.min(10, Math.max(1, Number(event.target.value) || 1)))} />
          </label>}
          {selectedMode === 'no_overlord' && <fieldset className="mode-variant">
            <legend>Version</legend>
            <label><input type="radio" name="non-overlord-variant" checked={nonOverlordVariant === 'short'} onChange={() => setNonOverlordVariant('short')} /> Courte · gobelins, mission réussie</label>
            <label><input type="radio" name="non-overlord-variant" checked={nonOverlordVariant === 'long'} onChange={() => setNonOverlordVariant('long')} /> Longue · personnages, tous morts</label>
          </fieldset>}
        </fieldset>
        <fieldset className="set-picker">
          <legend className="field-label">SETS DE CARTES</legend>
          <label className="set-option">
            <input type="checkbox" checked={selectedSets.red} onChange={() => setSelectedSets((current) => ({ ...current, red: !current.red }))} />
            <span>Set de base rouge</span><small>121 excuses · {redActionCount} actions</small>
          </label>
          <label className="set-option">
            <input type="checkbox" checked={selectedSets.green} onChange={() => setSelectedSets((current) => ({ ...current, green: !current.green }))} />
            <span>Set de base vert</span><small>121 excuses · {greenActionCount} actions</small>
          </label>
          {selectedSets.green && <label className="optional-actions-option">
            <input type="checkbox" checked={includeGreenSpecialActions} onChange={() => setIncludeGreenSpecialActions((value) => !value)} />
            <span>Inclure les cartes actions spéciales</span><small>12 cartes</small>
          </label>}
</fieldset>
          <button type="button" className="secondary-button" onClick={() => setCustomCardOpen(true)}>Créer une carte personnalisée</button>
          <label className="field-label" htmlFor="nickname">TON PSEUDO</label>
        <input id="nickname" className="text-input" value={nickname} maxLength={24} placeholder="Ex. Gobelin numéro 4" onChange={(event) => setNickname(event.target.value)} onKeyDown={(event) => { if (event.key === 'Enter' && !joinCode) void startLocal() }} />
        <div className="start-actions">
          <button className="primary-button" disabled={busy || selectedActionCards.length < 3 || selectedExcuseCards.length < 3} onClick={() => void createRoom()}><span>✦</span> Créer une salle en ligne</button>
          <div className="or-divider"><span>OU</span></div>
          <div className="join-row">
            <input className="text-input code-input" maxLength={10} placeholder="CODE DE SALLE" value={joinCode} onChange={(event) => setJoinCode(event.target.value.toUpperCase())} aria-label="Code de salle" onKeyDown={(event) => { if (event.key === 'Enter') void joinRoom() }} />
            <button className="secondary-button" disabled={busy} onClick={() => void joinRoom()}>Rejoindre <span>→</span></button>
          </div>
          <button className="local-button" disabled={busy || selectedMode !== 'freeplay' || selectedActionCards.length < 3 || selectedExcuseCards.length < 3} onClick={() => void startLocal()}>
            {selectedMode === 'freeplay' ? 'Jouer en local sur cet appareil' : 'Les modes guidés sont en ligne uniquement'} <span>↗</span>
          </button>
          {readLocalGame() && <button className="resume-button" onClick={resumeLocal}>Reprendre ma partie locale</button>}
        </div>
        <div className="online-note"><i className={onlineReady ? 'online-ready' : ''} />{onlineReady ? 'Connexion en ligne configurée · un compte par onglet' : 'Le jeu local est prêt. Pour jouer en ligne, configure Supabase (voir README).'}</div>
      </section>
      <footer className="landing-footer"><span>UNE HISTOIRE DE GOBELINS, DE CARTES ET DE MAUVAISES EXCUSES</span><span>© OSDT · FREEPLAY</span></footer>
      {(error || notice) && <div className={`toast ${error ? 'toast-error' : ''}`} role={error ? 'alert' : 'status'}>
        <span>{error ? '!' : '✦'}</span>{error || notice}<button onClick={() => { setError(''); setNotice('') }} aria-label="Fermer">×</button>
      </div>}
    </main>
  )
}

function CardTile({ card, selected, dragging = false, compact = false, index = 0, stackOnPrevious = false, onClick, onHoverChange, onDragStart, onDragEnd }: {
  card: Card
  selected?: boolean
  dragging?: boolean
  compact?: boolean
  index?: number
  stackOnPrevious?: boolean
  onClick?: (event: MouseEvent<HTMLButtonElement>) => void
  onHoverChange?: (cardId: string | null) => void
  onDragStart?: (event: DragEvent<HTMLButtonElement>) => void
  onDragEnd?: () => void
}) {
  const classes = `playing-card card-${card.deckKind} ${compact ? 'card-compact' : ''} ${stackOnPrevious ? 'stack-on-previous' : ''} ${onClick ? 'is-interactive' : ''} ${selected ? 'is-selected' : ''} ${dragging ? 'is-dragging' : ''}`
  if (onClick) return <button className={classes} onClick={onClick} onMouseEnter={() => onHoverChange?.(card.id)} onMouseLeave={() => onHoverChange?.(null)} onDragStart={onDragStart} onDragEnd={onDragEnd} draggable={Boolean(onDragStart) && card.deckKind !== 'stare'} style={{ '--card-index': index } as CSSProperties} aria-label={card.title} aria-pressed={selected}><CardArtwork card={card} className="card-artwork" /></button>
  return <article className={classes} onMouseEnter={() => onHoverChange?.(card.id)} onMouseLeave={() => onHoverChange?.(null)} style={{ '--card-index': index } as CSSProperties} aria-label={card.title}><CardArtwork card={card} className="card-artwork" /></article>
}

function CardArtwork({ card, className, size = 'small' }: { card: Card; className: string; size?: 'small' | 'large' }) {
  const [failedImage, setFailedImage] = useState<{ imageId: string; sourceIndex: number } | null>(null)
  const sourceIndex = failedImage && failedImage.imageId === card.imageId ? failedImage.sourceIndex : 0
  const width = size === 'large' ? 1600 : 600
  const imageUrls = card.imageId
    ? [
      `https://lh3.googleusercontent.com/d/${card.imageId}=w${width}`,
      `https://lh3.googleusercontent.com/d/${card.imageId}=w${size === 'large' ? 600 : 1600}`,
    ]
    : []
  if (!imageUrls[sourceIndex]) return <span className={`card-art-fallback ${className}`} aria-hidden="true">{card.symbol}</span>
  return <img
    className={className}
    src={imageUrls[sourceIndex]}
    alt={card.title}
    loading={size === 'small' ? 'lazy' : 'eager'}
    draggable={false}
    crossOrigin="anonymous"
    onError={() => {
      if (card.imageId) setFailedImage({ imageId: card.imageId, sourceIndex: sourceIndex + 1 })
    }}
  />
}

function SuggestionWidget({ nickname, roomId, onlineReady }: { nickname: string | null; roomId: string | null; onlineReady: boolean }) {
  const [open, setOpen] = useState(false)
  const [message, setMessage] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [success, setSuccess] = useState('')

  useEffect(() => {
    if (!open) return
    const closeOnEscape = (event: KeyboardEvent) => {
      if (event.key === 'Escape') setOpen(false)
    }
    window.addEventListener('keydown', closeOnEscape)
    return () => window.removeEventListener('keydown', closeOnEscape)
  }, [open])

  async function sendSuggestion(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!onlineReady) {
      setError('La boîte à suggestions nécessite une connexion en ligne configurée.')
      return
    }
    if (!message.trim()) {
      setError('Écris un message avant de l’envoyer.')
      return
    }
    setBusy(true)
    setError('')
    setSuccess('')
    try {
      await submitOnlineSuggestion(message, nickname, roomId)
      setMessage('')
      setSuccess('Merci, ta suggestion a bien été envoyée.')
    } catch (caught) {
      setError(errorMessage(caught))
    } finally {
      setBusy(false)
    }
  }

  return (
    <div className="suggestion-widget">
      <button className="suggestion-trigger" onClick={() => { setOpen(true); setError(''); setSuccess('') }} aria-label="Ouvrir la boîte à suggestion">
        <span aria-hidden="true">✉</span><span className="suggestion-trigger-label">Boîte à suggestion</span>
      </button>
      {open && <div className="suggestion-modal-backdrop" role="presentation" onClick={() => setOpen(false)}>
        <section className="suggestion-modal" role="dialog" aria-modal="true" aria-labelledby="suggestion-modal-title" onClick={(event) => event.stopPropagation()}>
          <header><div><span className="eyebrow">OSDT · FREEPLAY</span><h2 id="suggestion-modal-title">Boîte à suggestion</h2></div><button className="modal-close" onClick={() => setOpen(false)} aria-label="Fermer">×</button></header>
          <p>Une idée, un souci ou une amélioration ? Laisse-nous un message.</p>
          <form onSubmit={(event) => void sendSuggestion(event)}>
            <label htmlFor="suggestion-message">Ton message</label>
            <textarea id="suggestion-message" value={message} maxLength={2000} required rows={6} onChange={(event) => setMessage(event.target.value)} placeholder="Écris ta suggestion ici…" />
            <div className="suggestion-form-footer">
              <span>{message.length}/2000</span>
              <button className="play-button" type="submit" disabled={busy || !message.trim()}>{busy ? 'Envoi…' : 'Envoyer'}</button>
            </div>
          </form>
          {!onlineReady && <p className="suggestion-error">L’envoi sera disponible lorsque Supabase sera configuré.</p>}
          {error && <p className="suggestion-error" role="alert">{error}</p>}
          {success && <p className="suggestion-success" role="status">{success}</p>}
          <p className="suggestion-privacy">Les suggestions sont enregistrées pour l’équipe et ne sont pas visibles par les autres joueurs.</p>
        </section>
      </div>}
    </div>
  )
}

function errorMessage(error: unknown) {
  return error instanceof Error ? error.message : 'Une erreur inattendue est survenue.'
}

async function copyCode(code: string, setError: (message: string) => void, setNotice: (message: string) => void) {
  try {
    await navigator.clipboard.writeText(code)
    setNotice('Code de salle copié.')
    setError('')
  } catch {
    setError(`Code de salle : ${code}`)
  }
}

export default App
