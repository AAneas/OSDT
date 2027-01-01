export const GAME_MODES = [
  { id: 'freeplay', title: 'Freeplay', description: 'Jouez librement, sans tours ni validations imposées.' },
  { id: 'yes_overlord', title: 'Oui, Seigneur des Ténèbres', description: 'Les gobelins se défendent et se rejettent la faute devant le Seigneur.' },
  { id: 'yes_master', title: 'Oui, Maître des Ténèbres', description: 'Un Maître accuse les joueurs, qui répondent par des excuses du bon type.' },
  { id: 'no_overlord', title: 'Non, Seigneur des Ténèbres', description: 'Une aventure narrative avec un maître du jeu, des alliés et des obstacles.' },
  { id: 'brief', title: 'En bref, Seigneur des Ténèbres', description: 'Composez une histoire avec six cartes, puis votez pour votre préférée.' },
  { id: 'i_am_overlord', title: 'Je suis Seigneur des Ténèbres', description: 'Le Seigneur surmonte les obstacles posés par le camp adverse.' },
] as const

export type GameMode = (typeof GAME_MODES)[number]['id']
export type NonOverlordVariant = 'short' | 'long'

export type GameModeSettings = {
  excuseHandSize: number
  nonOverlordVariant: NonOverlordVariant
}

export type GameModeState = Record<string, unknown>
