/** The sections of the System & Device Control popup, and their order. */
export type ConfigTab =
  | 'profile'
  | 'update'
  | 'wifi'
  | 'rtc'
  | 'gamepad'
  | 'host'
  | 'boot'
  | 'speed'
  | 'video'
  | 'security'

export type ConfigGroupId = 'machine' | 'av' | 'network' | 'peripherals'

export interface ConfigSection {
  id: ConfigTab
  label: string
  group: ConfigGroupId
}

export const CONFIG_GROUPS: Array<{ id: ConfigGroupId; label: string }> = [
  { id: 'machine', label: 'Machine & Boot' },
  { id: 'av', label: 'Display & Audio' },
  { id: 'network', label: 'Network & Security' },
  { id: 'peripherals', label: 'Peripherals' },
]

/**
 * The sections, in menu order, grouped by subsystem. The ⚙ Config dropdown in
 * FlashBar renders these groups; clicking an item opens just that section's dialog.
 */
export const CONFIG_SECTIONS: ConfigSection[] = [
  { id: 'profile', label: 'Profile & Boot Splash', group: 'machine' },
  { id: 'boot', label: 'Presets & Boot', group: 'machine' },
  { id: 'speed', label: 'CPU Speed (Turbo)', group: 'machine' },
  { id: 'update', label: 'Firmware Update', group: 'machine' },

  { id: 'video', label: 'HDMI & Audio', group: 'av' },

  { id: 'wifi', label: 'Wi-Fi', group: 'network' },
  { id: 'rtc', label: 'Time & RTC', group: 'network' },
  { id: 'security', label: 'Web API Token', group: 'network' },

  { id: 'gamepad', label: 'Bluetooth / Gamepad', group: 'peripherals' },
  { id: 'host', label: 'USB Host', group: 'peripherals' },
]
