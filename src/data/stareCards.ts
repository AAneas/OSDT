import type { Card } from './cards'

const STARE_ART: Record<'red' | 'green', string[]> = {
  green: [
    '1-hjcnHwGsowvUerJmt5fXQUpbMOtBY5Y',
    '1DKSJTTn5BdiZb9pF-sZ8JcbDcbCn_U-O',
    '1E-iv_VoRCD9OIZZOLnXusjFDnHhUKHns',
  ],
  red: [
    '1qUsHUhyKBBsStl4MJBKoYNePtD0VLfCf',
    '1kcfdqdvGhhGuO2YSn9DSL3Dh6zp4LefD',
    '1g4f_a92p3aVsOXFDeHAExVcrtUqc32Us',
  ],
}

function stareCardId(sourceDeck: 'red' | 'green', level: number) {
  const serial = (sourceDeck === 'red' ? 1 : 101) + level
  return `90000000-0000-4000-8000-${serial.toString().padStart(12, '0')}`
}

export const STARE_CARDS: Card[] = (['green', 'red'] as const).flatMap((sourceDeck) =>
  STARE_ART[sourceDeck].map((imageId, index) => {
    const level = index + 1
    return {
      id: stareCardId(sourceDeck, level),
      title: `Regard qui tue ${level}`,
      subtitle: `Niveau ${level}`,
      description: 'Carte réservée au Seigneur des Ténèbres, à attribuer à un gobelin.',
      type: 'special',
      deckKind: 'stare',
      sourceDeck,
      level,
      imageId,
      symbol: '☠',
    }
  }),
)
