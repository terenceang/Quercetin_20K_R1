import type { SVGProps } from 'react'

type IconProps = SVGProps<SVGSVGElement> & { size?: number }

const base = (size = 13): SVGProps<SVGSVGElement> => ({
  width: size,
  height: size,
  viewBox: '0 0 16 16',
  fill: 'none',
  stroke: 'currentColor',
  strokeWidth: 1.6,
  strokeLinecap: 'round',
  strokeLinejoin: 'round',
  'aria-hidden': true,
  style: { flexShrink: 0, verticalAlign: '-0.15em' },
})

export function IconBolt({ size, ...p }: IconProps) {
  return (
    <svg {...base(size)} {...p}>
      <path d="M9 1.5L3.5 9H8l-1 5.5L12.5 7H8l1-5.5z" fill="currentColor" stroke="none" />
    </svg>
  )
}

export function IconGlobe({ size, ...p }: IconProps) {
  return (
    <svg {...base(size)} {...p}>
      <circle cx="8" cy="8" r="6" />
      <path d="M2 8h12M8 2c2 2 2 10 0 12M8 2c-2 2-2 10 0 12" />
    </svg>
  )
}

export function IconGear({ size, ...p }: IconProps) {
  return (
    <svg {...base(size)} {...p}>
      <circle cx="8" cy="8" r="2.3" />
      <path d="M8 1.5v1.6M8 12.9v1.6M1.5 8h1.6M12.9 8h1.6M3.4 3.4l1.1 1.1M11.5 11.5l1.1 1.1M12.6 3.4l-1.1 1.1M4.5 11.5l-1.1 1.1" />
    </svg>
  )
}

export function IconCamera({ size, ...p }: IconProps) {
  return (
    <svg {...base(size)} {...p}>
      <path d="M2.5 5h2l1.2-1.8h4.6L11.5 5h2A1.5 1.5 0 0 1 15 6.5v6A1.5 1.5 0 0 1 13.5 14h-11A1.5 1.5 0 0 1 1 12.5v-6A1.5 1.5 0 0 1 2.5 5z" />
      <circle cx="8" cy="9.2" r="2.5" />
    </svg>
  )
}

export function IconImage({ size, ...p }: IconProps) {
  return (
    <svg {...base(size)} {...p}>
      <rect x="2" y="2.5" width="12" height="11" rx="1.5" />
      <circle cx="5.5" cy="6" r="1.1" fill="currentColor" stroke="none" />
      <path d="M2.5 11.5l3.2-3.2 2.4 2.2 2.1-2.2 3.3 3.2" />
    </svg>
  )
}

export function IconClipboard({ size, ...p }: IconProps) {
  return (
    <svg {...base(size)} {...p}>
      <rect x="3" y="3" width="10" height="11.5" rx="1.3" />
      <path d="M5.8 3V2h4.4v1M5.5 7.5h5M5.5 10.5h3.5" />
    </svg>
  )
}

export function IconFloppy({ size, ...p }: IconProps) {
  return (
    <svg {...base(size)} {...p}>
      <path d="M2.5 2h9l2 2v9.5a.5.5 0 0 1-.5.5h-10a.5.5 0 0 1-.5-.5v-11A.5.5 0 0 1 2.5 2z" />
      <path d="M5 2v4h5.5V2M5 14v-4.5h6V14" />
    </svg>
  )
}

export function IconDrive({ size, ...p }: IconProps) {
  return (
    <svg {...base(size)} {...p}>
      <rect x="2" y="3" width="12" height="10" rx="1.3" />
      <path d="M2 7h12M2 10h12M11 5h.5M11 8.5h.5M11 11.5h.5" />
    </svg>
  )
}

export function IconGamepad({ size, ...p }: IconProps) {
  return (
    <svg {...base(size)} {...p}>
      <rect x="1.5" y="4.5" width="13" height="7" rx="3" />
      <path d="M5 6.5v3M3.5 8h3" />
      <circle cx="10.8" cy="7.3" r=".7" fill="currentColor" stroke="none" />
      <circle cx="12.3" cy="8.8" r=".7" fill="currentColor" stroke="none" />
    </svg>
  )
}

export function IconTarget({ size, ...p }: IconProps) {
  return (
    <svg {...base(size)} {...p}>
      <circle cx="8" cy="8" r="5" />
      <path d="M8 1.5v2M8 12.5v2M1.5 8h2M12.5 8h2" />
      <circle cx="8" cy="8" r="1.2" fill="currentColor" stroke="none" />
    </svg>
  )
}

export function IconPower({ size, ...p }: IconProps) {
  return (
    <svg {...base(size)} {...p}>
      <path d="M8 2v5.5M4.6 4.2a5.5 5.5 0 1 0 6.8 0" />
    </svg>
  )
}

export function IconPuzzle({ size, ...p }: IconProps) {
  return (
    <svg {...base(size)} {...p}>
      <path d="M3 4.5h3a1.5 1.5 0 1 1 3 0h3.5v3a1.5 1.5 0 1 1 0 3v3H3v-9z" />
    </svg>
  )
}

export function IconRocket({ size, ...p }: IconProps) {
  return (
    <svg {...base(size)} {...p}>
      <path d="M9.5 2.5c2.2 0 4 1.8 4 4-1.5 3.5-4.5 6-8 7.5l-2.5-2.5c1.5-3.5 4-6.5 6.5-9z" />
      <circle cx="9.8" cy="6.2" r="1" fill="currentColor" stroke="none" />
      <path d="M3.5 12.5L2 14" />
    </svg>
  )
}

export function IconTv({ size, ...p }: IconProps) {
  return (
    <svg {...base(size)} {...p}>
      <rect x="2" y="3.5" width="12" height="8.5" rx="1.2" />
      <path d="M5.5 14h5M8 12v2" />
    </svg>
  )
}

export function IconSpeaker({ size, ...p }: IconProps) {
  return (
    <svg {...base(size)} {...p}>
      <polygon points="3,6 6.5,6 10,3.2 10,12.8 6.5,10 3,10" />
      <path d="M12.2 5.4a3.6 3.6 0 0 1 0 5.2" />
    </svg>
  )
}

export function IconWifi({ size, ...p }: IconProps) {
  return (
    <svg {...base(size)} {...p}>
      <path d="M2 6a9 9 0 0 1 12 0M4.5 8.8a5.5 5.5 0 0 1 7 0M7 11.6a2 2 0 0 1 2 0" />
      <circle cx="8" cy="13.5" r=".7" fill="currentColor" stroke="none" />
    </svg>
  )
}

export function IconClock({ size, ...p }: IconProps) {
  return (
    <svg {...base(size)} {...p}>
      <circle cx="8" cy="8" r="6" />
      <path d="M8 4.5V8l2.5 1.5" />
    </svg>
  )
}

export function IconPlug({ size, ...p }: IconProps) {
  return (
    <svg {...base(size)} {...p}>
      <path d="M6 2v3M10 2v3M4 5h8v3a4 4 0 0 1-8 0V5zM8 12v2.5" />
    </svg>
  )
}

export function IconKey({ size, ...p }: IconProps) {
  return (
    <svg {...base(size)} {...p}>
      <circle cx="5.5" cy="8" r="3" />
      <path d="M8.5 8H14M12 8v2.2M14 8v1.5" />
    </svg>
  )
}

export function IconRefresh({ size, ...p }: IconProps) {
  return (
    <svg {...base(size)} {...p}>
      <path d="M13.5 8a5.5 5.5 0 1 1-1.4-3.7" />
      <path d="M13.5 2.5v2.8h-2.8" />
    </svg>
  )
}

export function IconUpload({ size, ...p }: IconProps) {
  return (
    <svg {...base(size)} {...p}>
      <path d="M8 10.5V2.5M5 5.5L8 2.5l3 3" />
      <path d="M2.5 10.5v2a1.5 1.5 0 0 0 1.5 1.5h8a1.5 1.5 0 0 0 1.5-1.5v-2" />
    </svg>
  )
}

export function ConfigSectionIcon({ id, size }: { id: string; size?: number }) {
  switch (id) {
    case 'profile':
      return <IconPuzzle size={size} />
    case 'boot':
      return <IconRocket size={size} />
    case 'video':
      return <IconTv size={size} />
    case 'speed':
      return <IconBolt size={size} />
    case 'wifi':
      return <IconWifi size={size} />
    case 'rtc':
      return <IconClock size={size} />
    case 'gamepad':
      return <IconGamepad size={size} />
    case 'host':
      return <IconPlug size={size} />
    case 'security':
      return <IconKey size={size} />
    case 'update':
      return <IconUpload size={size} />
    default:
      return <IconGear size={size} />
  }
}
