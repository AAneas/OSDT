import { BASE_ACTION_CARDS } from './actionCards'
import { COMMON_ACTION_CARDS } from './commonActionCards'
import { BASE_CARDS } from './baseCards'
import { STARE_CARDS } from './stareCards'

export type DeckKind = 'action' | 'excuse' | 'stare'

export type Card = {
  id: string
  title: string
  subtitle?: string
  description: string
  type: 'item' | 'place' | 'character' | 'monster' | 'event' | 'special'
  deckKind: DeckKind
  sourceDeck: 'demo' | 'red' | 'green'
  hasSkulls?: boolean
  level?: number
  effect?: 'main' | 'mains' | 'doigt' | 'pouce' | 'main-doigt'
  imageId?: string
  imageUrl?: string
  symbol: string
}

const LEGACY_ACTION_TEMPLATES: Card[] = [
  { id: '10000000-0000-4000-8000-000000000001', title: 'Rejeter la faute', description: 'Désigne le prochain responsable de cette catastrophe.', type: 'special', deckKind: 'action', sourceDeck: 'demo', effect: 'doigt', hasSkulls: false, symbol: '☞' },
  { id: '10000000-0000-4000-8000-000000000002', title: 'Interruption', description: 'Coupe la parole et change la version des faits.', type: 'special', deckKind: 'action', sourceDeck: 'demo', effect: 'main', hasSkulls: false, symbol: '✋' },
  { id: '10000000-0000-4000-8000-000000000003', title: 'J’étais le dernier dans la queue', description: 'Une permutation de mains qui sent mauvais.', type: 'special', deckKind: 'action', sourceDeck: 'demo', effect: 'pouce', hasSkulls: true, symbol: '☟' },
  { id: '10000000-0000-4000-8000-000000000004', title: 'Hors de question !', description: 'Une objection vigoureuse et très peu coopérative.', type: 'special', deckKind: 'action', sourceDeck: 'demo', effect: 'mains', hasSkulls: false, symbol: '🙌' },
  { id: '10000000-0000-4000-8000-000000000005', title: 'La preuve est là', description: 'Une action inattendue pour détourner les soupçons.', type: 'special', deckKind: 'action', sourceDeck: 'demo', effect: 'main-doigt', hasSkulls: true, symbol: '☠' },
  { id: '10000000-0000-4000-8000-000000000006', title: 'Silence dans les rangs', description: 'Tout le monde se tait. Enfin, presque.', type: 'special', deckKind: 'action', sourceDeck: 'demo', effect: 'main', hasSkulls: false, symbol: '🤫' },
]

const LEGACY_EXCUSE_TEMPLATES: Card[] = [
  { id: '20000000-0000-4000-8000-000000000001', title: 'La clé rouillée', description: 'Elle ouvrait sûrement la bonne porte. Sûrement.', type: 'item', deckKind: 'excuse', sourceDeck: 'demo', symbol: '⚿' },
  { id: '20000000-0000-4000-8000-000000000002', title: 'Le vieux moulin', description: 'Le vent a tourné juste au mauvais moment.', type: 'place', deckKind: 'excuse', sourceDeck: 'demo', symbol: '⌂' },
  { id: '20000000-0000-4000-8000-000000000003', title: 'Le marchand louche', description: 'Il avait juré que le raccourci était sûr.', type: 'character', deckKind: 'excuse', sourceDeck: 'demo', symbol: '♙' },
  { id: '20000000-0000-4000-8000-000000000004', title: 'La bête des marais', description: 'Elle n’était pas sur la carte. On a vérifié.', type: 'monster', deckKind: 'excuse', sourceDeck: 'demo', symbol: '♞' },
  { id: '20000000-0000-4000-8000-000000000005', title: 'Une pluie de grenouilles', description: 'La météo n’avait pourtant rien annoncé.', type: 'event', deckKind: 'excuse', sourceDeck: 'demo', symbol: '☂' },
  { id: '20000000-0000-4000-8000-000000000006', title: 'Le plan à l’envers', description: 'Quelqu’un tenait la carte dans le mauvais sens.', type: 'special', deckKind: 'excuse', sourceDeck: 'demo', symbol: '✧' },
  { id: '20000000-0000-4000-8000-000000000007', title: 'Le pont branlant', description: 'Il était là avant. Enfin, il nous semblait.', type: 'place', deckKind: 'excuse', sourceDeck: 'demo', symbol: '⌁' },
  { id: '20000000-0000-4000-8000-000000000008', title: 'Un héros trop pressé', description: 'Il est parti avant la fin des instructions.', type: 'character', deckKind: 'excuse', sourceDeck: 'demo', symbol: '♟' },
  { id: '20000000-0000-4000-8000-000000000009', title: 'Le tonneau suspect', description: 'On l’a suivi parce qu’il roulait tout seul.', type: 'item', deckKind: 'excuse', sourceDeck: 'demo', symbol: '◉' },
  { id: '20000000-0000-4000-8000-000000000010', title: 'Le corbeau messager', description: 'Il a livré la lettre au mauvais château.', type: 'character', deckKind: 'excuse', sourceDeck: 'demo', symbol: '♜' },
  { id: '20000000-0000-4000-8000-000000000011', title: 'Le brouillard épais', description: 'Même la boussole a demandé son chemin.', type: 'event', deckKind: 'excuse', sourceDeck: 'demo', symbol: '☁' },
  { id: '20000000-0000-4000-8000-000000000012', title: 'La porte secrète', description: 'Elle était secrète pour tout le monde.', type: 'place', deckKind: 'excuse', sourceDeck: 'demo', symbol: '▣' },
]

function makeDeckCopies(templates: Card[], copiesPerCard = 4) {
  return Array.from({ length: copiesPerCard }, (_, copyIndex) =>
    templates.map((card) => ({
      ...card,
      id: `${card.id.slice(0, -12)}${(Number.parseInt(card.id.slice(-12), 16) + copyIndex * 256).toString(16).padStart(12, '0')}`,
    })),
  ).flat()
}

export const LEGACY_ACTION_CARDS = makeDeckCopies(LEGACY_ACTION_TEMPLATES)
export const LEGACY_EXCUSE_CARDS = makeDeckCopies(LEGACY_EXCUSE_TEMPLATES)
export const ACTION_CARDS = [...COMMON_ACTION_CARDS, ...BASE_ACTION_CARDS]
export const EXCUSE_CARDS = BASE_CARDS
export { STARE_CARDS }
