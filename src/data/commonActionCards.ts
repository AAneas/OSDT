import type { Card } from './cards'

type CommonActionTemplate = Pick<Card, 'imageId' | 'type' | 'effect' | 'hasSkulls' | 'symbol'>

const COMMON_ACTION_TEMPLATES: CommonActionTemplate[] = [
  { imageId: '15-nw2y0vgSL1K3-prvBNqGqmG_-T94HP', type: 'place', effect: 'main', hasSkulls: false, symbol: '⌂' },
  { imageId: '1VuP37dZ9ghj8qIGxzh7DGSe9s9-SZMc-', type: 'place', effect: 'main', hasSkulls: true, symbol: '⌂' },
  { imageId: '18gYmH01MUJpkty93T_SCwHZaqP2zzT3O', type: 'character', effect: 'main', hasSkulls: false, symbol: '♙' },
  { imageId: '1Li8GZrN9k3LwMArMpeyz15x6AoGupRsZ', type: 'character', effect: 'main', hasSkulls: true, symbol: '♙' },
  { imageId: '1o8u-s6-6jvKI0xFcPxfKhRyGmMY0vY3u', type: 'monster', effect: 'main', hasSkulls: false, symbol: '♞' },
  { imageId: '1x9ue8DFYHLNxeNSoCGET1Pt-TZNZ6lf2', type: 'monster', effect: 'main', hasSkulls: true, symbol: '♞' },
  { imageId: '1e2CnxFmnhGnhcSCgnZ-CT1wH59eT4R61', type: 'item', effect: 'main', hasSkulls: false, symbol: '⚿' },
  { imageId: '13U5Ik8dtqcyAgGfRi2arrCuHE7y1d76x', type: 'item', effect: 'main', hasSkulls: true, symbol: '⚿' },
  { imageId: '1Q2y163oiZNy4-GKSQ4owGITQroEBTx1Y', type: 'event', effect: 'main', hasSkulls: false, symbol: '☂' },
  { imageId: '1ikp8fTJJ_CHHnBJ7HGYekO3OhnFoy_cP', type: 'event', effect: 'main', hasSkulls: true, symbol: '☂' },
  { imageId: '1HhTqLavMt4QV6kdQ4q3PQEkPTY2EWbAD', type: 'special', effect: 'main', hasSkulls: true, symbol: '✧' },
  { imageId: '1aU-RCaAmQU_4ddBUhpPdDo8U6PBu_2i6', type: 'special', effect: 'main', hasSkulls: true, symbol: '✧' },
  { imageId: '1cmOoWvtYthhvVAHJBtjI_yOfcoQlFzpK', type: 'place', effect: 'doigt', hasSkulls: true, symbol: '⌂' },
  { imageId: '1pprU_qgJLatSOHMazXL5SmrnfBoVXbdd', type: 'character', effect: 'doigt', hasSkulls: true, symbol: '♙' },
  { imageId: '1lHSJzavO203r18TIuUtplVfFCeJsEikD', type: 'monster', effect: 'doigt', hasSkulls: true, symbol: '♞' },
  { imageId: '1aTzAz_8M3ZkIrw41lIyYlHU-UNWRcU-I', type: 'event', effect: 'doigt', hasSkulls: true, symbol: '☂' },
  { imageId: '105tM8e6SgMfcJjRr8syx8NZYVY3hrsED', type: 'item', effect: 'doigt', hasSkulls: true, symbol: '⚿' },
  { imageId: '1g1pNjAHNumgOBZngQGME-M9-ed339Frg', type: 'special', effect: 'doigt', hasSkulls: true, symbol: '✧' },
  { imageId: '1JyXqObPpWW3JbTjD-CT-dGVKT4ZebCQN', type: 'special', effect: 'doigt', hasSkulls: true, symbol: '✧' },
  { imageId: '11wzj0GaLsiuPrlPEa4NcjYn89H-ya40z', type: 'special', effect: 'doigt', hasSkulls: true, symbol: '✧' },
  { imageId: '1oab02IYBg5LKmK5Iwi4P4BjU93wWi3Te', type: 'special', effect: 'doigt', hasSkulls: true, symbol: '✧' },
  { imageId: '1jHzdAqxXksKoPk7ayBQzu09mJ2nWroUM', type: 'special', effect: 'doigt', hasSkulls: false, symbol: '✧' },
  { imageId: '1mZpoL40Rd9vzwmOtJzmO9ikoE_HtaTYG', type: 'special', effect: 'doigt', hasSkulls: false, symbol: '✧' },
  { imageId: '1ijwIs2rIFpY7DNMaSFKL2z0BYZKTo-ZE', type: 'special', effect: 'doigt', hasSkulls: false, symbol: '✧' },
  { imageId: '1WlsMV9Bit2gIYYVzMg8lSqKfgkhVD7kI', type: 'special', effect: 'doigt', hasSkulls: false, symbol: '✧' },
]

const ACTION_TYPE_LABELS: Record<Card['type'], string> = {
  item: 'Objet',
  place: 'Lieu',
  character: 'Personnage',
  monster: 'Monstre',
  event: 'Action',
  special: 'Spécial',
}

function commonActionId(sourceDeck: 'red' | 'green', index: number) {
  const serial = (sourceDeck === 'red' ? 1 : 101) + index
  return `80000000-0000-4000-8000-${serial.toString().padStart(12, '0')}`
}

export const COMMON_ACTION_CARDS: Card[] = (['red', 'green'] as const).flatMap((sourceDeck) =>
  COMMON_ACTION_TEMPLATES.map((template, index) => {
    const typeLabel = ACTION_TYPE_LABELS[template.type]
    const actionName = template.effect === 'doigt' ? 'Rejeter la faute' : 'Interruption'
    const skullStatus = template.hasSkulls ? 'avec crânes' : 'sans crânes'
    const specialNote = template.type === 'special' ? ' Le type spécial peut remplacer n’importe quel type.' : ''
    return {
      ...template,
      id: commonActionId(sourceDeck, index),
      title: `${actionName} · ${typeLabel}`,
      subtitle: `${typeLabel} · ${skullStatus}`,
      description: template.effect === 'doigt'
        ? `Carte « Rejeter la faute » de type ${typeLabel.toLowerCase()}, à utiliser pour désigner un gobelin.${specialNote}`
        : `Carte « Interruption » de type ${typeLabel.toLowerCase()}, à jouer avec une excuse correspondante.${specialNote}`,
      deckKind: 'action',
      sourceDeck,
    }
  }),
)
