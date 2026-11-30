import { useEffect, useMemo, useRef, useState } from 'react'
import type { DiskProgress, CardState, CardFile } from '../useApple'
import { fitsDrive, formatDiskTooltip } from '../card.js'
import { drivesIn, hasCard, PRESET_CARD } from '../cards.js'
import { blankWoz } from '../woz.js'
import { blankProdosHd } from '../disk.js'
import { PREF_DISK_SORT, getSavedString, setSavedString } from '../prefs.js'
import { IconDrive, IconFloppy } from './Icons'

// Every drive's disk is a file on the TF card: LOAD picks one (or copies one
// from this computer onto the card first), EJECT empties the drive.  There is
// no other way in, so without a FAT32 card the drives are empty.
interface Props {
  card: CardState | null
  cardBusy: boolean
  progress: DiskProgress | null
  error: string | null
  onCardRefresh: () => Promise<void>
  onCardUpload: (file: File) => Promise<CardFile | null>
  onCardDownload: (f: CardFile, asDsk?: boolean) => Promise<void>
  onCardDelete: (f: CardFile) => Promise<void>
  onCardMount: (d: number, f: CardFile | null) => Promise<void>
  onBootPreset?: (preset: string) => Promise<void>
  onClearError: () => void
  onClose: () => void
  disabled?: boolean
  /** /api/profile card_mask: drives whose card is not in the FPGA image are hidden (null = all). */
  cardMask?: number | null
}

/** Drives in the board's order: slot 6 drives 1-2, slot 7 drives 1-2. */
const LABEL = ['S6,D1', 'S6,D2', 'S7,D1', 'S7,D2']
const ACCEPT = '.dsk,.do,.po,.nib,.woz,.hdv,.2mg'
const kb = (n: number) => (n >= 1 << 20 ? `${(n / (1 << 20)).toFixed(1)} MB` : `${Math.round(n / 1024)} KB`)
const quiet = (p: Promise<unknown>) => void p.catch(() => {}) // the error banner shows it

type Ask =
  | { kind: 'drive'; d: number; file?: CardFile }   // pick a file for drive d, then confirm it
  | { kind: 'confirm_replace'; d: number; file: CardFile; currentName: string }
  | { kind: 'file'; file: CardFile }               // pick a drive for this file
  | { kind: 'delete'; file: CardFile }
  | { kind: 'post_upload_mount'; file: CardFile; targetDrive?: number | null }
  | { kind: 'new_hd' }

export type DiskSortMode = 'name-asc' | 'name-desc' | 'size-asc' | 'size-desc' | 'type' | 'mounted' | 'card'

export function DiskPane(p: Props) {
  const { card, cardBusy, disabled = false } = p
  const busy = disabled || cardBusy
  const drives = drivesIn(p.cardMask)   // the drives this image has
  const hasS6 = hasCard(p.cardMask, 'disk2')
  const hasS7 = hasCard(p.cardMask, 'prodos_hd')
  const onCard = Boolean(card?.status.fsOk)
  const [ask, setAsk] = useState<Ask | null>(null)
  const dlg = useRef<HTMLDialogElement>(null)
  const pickFile = useRef<HTMLInputElement>(null)
  const pickFor = useRef<number | null>(null) // drive the next picked file goes into (null: the shelf)

  const store = typeof localStorage !== 'undefined' ? localStorage : null
  const [sortMode, setSortMode] = useState<DiskSortMode>(() =>
    (getSavedString(store, PREF_DISK_SORT, 'name-asc') as DiskSortMode)
  )
  const [filterQuery, setFilterQuery] = useState('')
  const [hdName, setHdName] = useState('NEW.HD')
  const [hdBlocks, setHdBlocks] = useState(1600)

  const changeSortMode = (m: DiskSortMode) => {
    setSortMode(m)
    setSavedString(store, PREF_DISK_SORT, m)
  }

  useEffect(() => {
    const el = dlg.current
    if (!el) return
    if (ask && !el.open) el.showModal()
    if (!ask && el.open) el.close()
  }, [ask])

  /** What a drive holds: its card file, or a file the config names but cannot use. */
  const inDrive = (d: number) => {
    const f = card?.drives[d] ?? null
    if (card?.status.present[d] && f) return { name: f.name, file: f, failed: false }
    if (card?.status.fail[d]) return { name: f ? `${f.name}: cannot load` : 'file not on the card', file: null, failed: true }
    return null
  }
  /** A genuinely mounted disk (a missing/failed entry is empty and does not need replacing). */
  const mountedInDrive = (d: number) => {
    const h = inDrive(d)
    return h && !h.failed ? h : null
  }
  const mountedOn = (f: CardFile) =>
    [0, 1, 2, 3].filter((d) => {
      if (!card?.status.present[d]) return false
      const drv = card?.drives[d]
      if (!drv) return false
      if (drv.name && f.name) return drv.name.toLowerCase() === f.name.toLowerCase()
      return drv.short === f.short
    })

  const diskTooltip = (f: CardFile) => {
    const on = mountedOn(f).map((d) => LABEL[d])
    return formatDiskTooltip(f, on)
      .split('\n')
      .filter((line) => !line.startsWith('FAT 8.3: '))
      .join('\n')
  }

  const sortedFiles = useMemo(() => {
    if (!card?.files) return []
    let list = [...card.files]
    if (filterQuery.trim()) {
      const q = filterQuery.trim().toLowerCase()
      list = list.filter((f) => f.name.toLowerCase().includes(q))
    }
    switch (sortMode) {
      case 'name-asc':
        return list.sort((a, b) => a.name.localeCompare(b.name, undefined, { numeric: true, sensitivity: 'base' }))
      case 'name-desc':
        return list.sort((a, b) => b.name.localeCompare(a.name, undefined, { numeric: true, sensitivity: 'base' }))
      case 'size-asc':
        return list.sort((a, b) => a.size - b.size || a.name.localeCompare(b.name))
      case 'size-desc':
        return list.sort((a, b) => b.size - a.size || a.name.localeCompare(b.name))
      case 'type':
        return list.sort((a, b) => {
          const aFloppy = fitsDrive(a, 0) ? (a.wozVersion ?? 2) : 10
          const bFloppy = fitsDrive(b, 0) ? (b.wozVersion ?? 2) : 10
          if (aFloppy !== bFloppy) return aFloppy - bFloppy
          return a.name.localeCompare(b.name)
        })
      case 'mounted':
        return list.sort((a, b) => {
          const aMounted = mountedOn(a).length > 0 ? 0 : 1
          const bMounted = mountedOn(b).length > 0 ? 0 : 1
          if (aMounted !== bMounted) return aMounted - bMounted
          return a.name.localeCompare(b.name)
        })
      case 'card':
      default:
        return list
    }
  }, [card?.files, sortMode, filterQuery, card?.status.present, card?.drives])

  const openDrive = (d: number) => setAsk({ kind: 'drive', d })
  const eject = (d: number) => quiet(p.onCardMount(d, null))
  const fromComputer = (d: number | null) => {
    setAsk(null)
    pickFor.current = d
    pickFile.current?.click()
  }
  const picked = async (file: File) => {
    const d = pickFor.current
    const f = await p.onCardUpload(file)
    if (f) {
      setAsk({ kind: 'post_upload_mount', file: f, targetDrive: d })
    }
  }
  const createBlank = async () => {
    const file = new File([blankWoz() as unknown as BlobPart], `New disk ${Date.now() % 10000}.woz`)
    const f = await p.onCardUpload(file)
    if (f) {
      setAsk({ kind: 'post_upload_mount', file: f, targetDrive: null })
    }
  }
  const createBlankHd = async (blocks: number, volName: string) => {
    const { name, data } = blankProdosHd(blocks, volName)
    const file = new File([data as unknown as BlobPart], name)
    const f = await p.onCardUpload(file)
    if (f) {
      setAsk({ kind: 'post_upload_mount', file: f, targetDrive: null })
    }
  }

  const led = (d: number) => {
    const h = inDrive(d)
    const working = cardBusy || card?.status.loading
    return 'dd-led' + (working && (h || cardBusy) ? ' on' : h && !h.failed ? ' idle' : '')
  }

  const driveButtons = (d: number, h: ReturnType<typeof inDrive>, downloadTitle?: string) => (
    <div className="dd-buttons">
      {h && !h.failed ? (
        <button
          type="button"
          className="dd-select dd-replace"
          onClick={() => openDrive(d)}
          disabled={busy || !onCard}
          title={`Replace ${h.name} with another disk image`}
        >
          REPLACE
        </button>
      ) : (
        <button
          type="button"
          className="dd-select"
          onClick={() => openDrive(d)}
          disabled={busy || !onCard}
          title="Load disk image into drive"
        >
          LOAD
        </button>
      )}
      <button
        type="button"
        className="dd-select"
        onClick={() => eject(d)}
        disabled={busy || !h}
        title={h ? `Eject ${h.name}` : undefined}
      >
        EJECT
      </button>
      {h?.file && (
        <details className="dd-more">
          <summary title="More">⋯</summary>
          <div className="dd-menu">
            <button
              type="button"
              onClick={() => openDrive(d)}
              disabled={busy || !onCard}
            >
              Replace disk…
            </button>
            <button
              type="button"
              onClick={() => quiet(p.onCardDownload(h.file!))}
              disabled={busy}
              title={downloadTitle}
            >
              Download
            </button>
          </div>
        </details>
      )}
    </div>
  )

  const floppy = (d: number) => {
    const h = inDrive(d)
    return (
      <div className="disk-drive" key={d}>
        <div className="dd-top">
          <span className="dd-name">DISK <i>][</i></span>
          <span className="dd-num">{d + 1}</span>
          <span className={led(d)} title="IN USE" />
        </div>
        <div className="dd-slot">
          {h && (
            <span className={'dd-label' + (h.failed ? ' failed' : '')} title={h.file ? diskTooltip(h.file) : h.name}>
              <span className="dd-label-text">{h.name}</span>
              <button
                type="button"
                className="dd-eject-btn"
                onClick={(e) => { e.stopPropagation(); eject(d) }}
                title={`Eject ${h.name}`}
                aria-label={`Eject ${h.name}`}
              >
                &times;
              </button>
            </span>
          )}
        </div>
        {driveButtons(d, h, "The card's copy: the board writes a track back about a second after the drive goes quiet")}
      </div>
    )
  }

  const hardDisk = (d: number) => {
    const h = inDrive(d)
    return (
      <div className="hd-unit" key={d}>
        <div className="hd-face">
          <span className={led(d)} title="IN USE" />
          <span className="hd-name">PRODOS {LABEL[d]}</span>
        </div>
        <div className={'hd-volume' + (h?.failed ? ' failed' : '')} title={h?.file ? diskTooltip(h.file) : h?.name}>
          <span className="hd-volume-text">{h ? h.name : 'empty'}</span>
          {h && (
            <button
              type="button"
              className="dd-eject-btn"
              onClick={(e) => { e.stopPropagation(); eject(d) }}
              title={`Eject ${h.name}`}
              aria-label={`Eject ${h.name}`}
            >
              &times;
            </button>
          )}
        </div>
        {driveButtons(d, h)}
      </div>
    )
  }

  const dialog = () => {
    if (!ask) return null
    const cancel = <button type="button" className="btn-disk-action secondary" onClick={() => setAsk(null)}>Cancel</button>
    if (ask.kind === 'new_hd') {
      return (
        <>
          <h3>Create new ProDOS hard disk</h3>
          <p className="disk-meta">
            Creates a formatted, empty ProDOS volume (<code>.hdv</code>) and uploads it to the TF card.
          </p>
          <div style={{ display: 'flex', flexDirection: 'column', gap: '10px', margin: '12px 0' }}>
            <label style={{ display: 'flex', flexDirection: 'column', gap: '4px', fontSize: '12px' }}>
              <span>Volume name (A–Z, 0–9, ., up to 15 chars)</span>
              <input
                type="text"
                maxLength={15}
                value={hdName}
                onChange={(e) => setHdName(e.target.value.toUpperCase().replace(/[^A-Z0-9.]/g, ''))}
                className="shelf-search-input"
              />
            </label>
            <label style={{ display: 'flex', flexDirection: 'column', gap: '4px', fontSize: '12px' }}>
              <span>Volume size</span>
              <select
                value={hdBlocks}
                onChange={(e) => setHdBlocks(Number(e.target.value))}
                className="shelf-sort-select"
              >
                <option value={1600}>800 KB (1,600 blocks)</option>
                <option value={4096}>2 MB (4,096 blocks)</option>
                <option value={8192}>4 MB (8,192 blocks)</option>
                <option value={16384}>8 MB (16,384 blocks)</option>
                <option value={32768}>16 MB (32,768 blocks)</option>
                <option value={65535}>32 MB max (65,535 blocks)</option>
              </select>
            </label>
          </div>
          <div className="dlg-actions">
            <button
              type="button"
              className="btn-disk-action"
              onClick={() => {
                const name = hdName.trim() || 'NEW.HD'
                const blocks = hdBlocks
                setAsk(null)
                quiet(createBlankHd(blocks, name))
              }}
            >
              Create &amp; Upload
            </button>
            {cancel}
          </div>
        </>
      )
    }
    if (ask.kind === 'post_upload_mount') {
      const { file, targetDrive } = ask
      if (targetDrive !== null && targetDrive !== undefined) {
        const cur = mountedInDrive(targetDrive)
        return (
          <>
            <h3>Mount uploaded disk?</h3>
            <p className="disk-meta">
              <strong>{file.name}</strong> ({kb(file.size)}) was uploaded to the TF card.
            </p>
            <p className="disk-meta">
              Mount it into <strong>{LABEL[targetDrive]}</strong>
              {cur ? ` (replacing ${cur.name})` : ''}?
            </p>
            {cur && (
              <p className="disk-meta" style={{ color: '#d08c2a', marginTop: '6px' }}>
                The current disk will be unmounted and replaced.
              </p>
            )}
            <div className="dlg-actions">
              <button
                type="button"
                className="btn-disk-action"
                onClick={() => {
                  setAsk(null)
                  quiet(p.onCardMount(targetDrive, file))
                }}
              >
                {cur ? 'Replace and mount' : `Mount into ${LABEL[targetDrive]}`}
              </button>
              <button
                type="button"
                className="btn-disk-action secondary"
                onClick={() => setAsk(null)}
              >
                Don't mount (keep in library)
              </button>
            </div>
          </>
        )
      }

      const fit = drives.filter((d) => fitsDrive(file, d))
      return (
        <>
          <h3>Mount uploaded disk?</h3>
          <p className="disk-meta">
            <strong>{file.name}</strong> ({kb(file.size)}) was uploaded to the TF card library.
          </p>
          <p className="disk-meta">
            {fit.length > 0 ? 'Would you like to mount it into a drive now?' : 'No compatible drive fits this disk image.'}
          </p>
          <div className="dlg-actions">
            {fit.map((d) => {
              const cur = mountedInDrive(d)
              return (
                <button
                  key={d}
                  type="button"
                  className="btn-disk-action"
                  onClick={() => {
                    if (cur) {
                      setAsk({ kind: 'confirm_replace', d, file, currentName: cur.name })
                    } else {
                      setAsk(null)
                      quiet(p.onCardMount(d, file))
                    }
                  }}
                >
                  Mount into {LABEL[d]}{cur ? ` (replace ${cur.name})` : ''}
                </button>
              )
            })}
            <button
              type="button"
              className="btn-disk-action secondary"
              onClick={() => setAsk(null)}
            >
              Don't mount
            </button>
          </div>
        </>
      )
    }
    if (ask.kind === 'delete') {
      return (
        <>
          <h3>Delete {ask.file.name}?</h3>
          <p className="disk-meta">It is removed from the TF card. This cannot be undone.</p>
          <div className="dlg-actions">
            <button type="button" className="btn-disk-action danger"
              onClick={() => { setAsk(null); quiet(p.onCardDelete(ask.file)) }}>Delete</button>
            {cancel}
          </div>
        </>
      )
    }
    const renderReplaceConfirm = (d: number, currentName: string, file: CardFile) => (
      <>
        <h3>Replace disk in {LABEL[d]}?</h3>
        <p className="disk-meta">
          Replace <strong>{currentName}</strong> with <strong>{file.name}</strong> ({kb(file.size)}) in {LABEL[d]}?
        </p>
        <p className="disk-meta" style={{ color: '#d08c2a', marginTop: '6px' }}>
          The current disk will be unmounted and replaced.
        </p>
        <div className="dlg-actions">
          <button
            type="button"
            className="btn-disk-action"
            onClick={() => {
              setAsk(null)
              quiet(p.onCardMount(d, file))
            }}
          >
            Replace
          </button>
          {cancel}
        </div>
      </>
    )
    if (ask.kind === 'confirm_replace') {
      return renderReplaceConfirm(ask.d, ask.currentName, ask.file)
    }
    if (ask.kind === 'file') {
      const fit = drives.filter((d) => fitsDrive(ask.file, d))
      return (
        <>
          <h3>Load {ask.file.name} into…</h3>
          <p className="disk-meta">{kb(ask.file.size)}. A drive that holds another disk swaps it out.</p>
          <div className="dlg-actions">
            {fit.map((d) => {
              const cur = mountedInDrive(d)
              return (
                <button
                  key={d}
                  type="button"
                  className="btn-disk-action"
                  onClick={() => {
                    if (cur) {
                      setAsk({ kind: 'confirm_replace', d, file: ask.file, currentName: cur.name })
                    } else {
                      setAsk(null)
                      quiet(p.onCardMount(d, ask.file))
                    }
                  }}
                >
                  {LABEL[d]}{cur ? ` (replace ${cur.name})` : ''}
                </button>
              )
            })}
            {cancel}
          </div>
        </>
      )
    }
    // a drive: choose its file, then confirm
    if (ask.file) {
      const cur = mountedInDrive(ask.d)
      if (cur) return renderReplaceConfirm(ask.d, cur.name, ask.file)
      return (
        <>
          <h3>Load {ask.file.name} into {LABEL[ask.d]}?</h3>
          <div className="dlg-actions">
            <button
              type="button"
              className="btn-disk-action"
              onClick={() => {
                setAsk(null)
                quiet(p.onCardMount(ask.d, ask.file!))
              }}
            >
              Load
            </button>
            {cancel}
          </div>
        </>
      )
    }
    const cur = mountedInDrive(ask.d)
    const fit = card?.files.filter((f) => fitsDrive(f, ask.d)) ?? []
    const sortedFit = [...fit].sort((a, b) => {
      if (sortMode === 'name-desc') return b.name.localeCompare(a.name, undefined, { numeric: true, sensitivity: 'base' })
      if (sortMode === 'size-asc') return a.size - b.size || a.name.localeCompare(b.name)
      if (sortMode === 'size-desc') return b.size - a.size || a.name.localeCompare(b.name)
      return a.name.localeCompare(b.name, undefined, { numeric: true, sensitivity: 'base' })
    })
    return (
      <>
        <h3>{cur ? `Replace disk in ${LABEL[ask.d]}` : `Load into ${LABEL[ask.d]}`}</h3>
        {cur && <p className="disk-meta">Current disk: <strong>{cur.name}</strong></p>}
        <div className="dlg-list">
          {sortedFit.length === 0 && <span className="disk-meta">No image on the card fits this drive.</span>}
          {sortedFit.map((f) => (
            <button key={f.name} type="button" className="dlg-file" onClick={() => setAsk({ ...ask, file: f })} title={diskTooltip(f)}>
              <span>{f.name}</span><span className="disk-meta">{kb(f.size)}{f.wozVersion ? ` · WOZ ${f.wozVersion}` : ''}</span>
            </button>
          ))}
        </div>
        <div className="dlg-actions">
          <button type="button" className="btn-disk-action secondary" onClick={() => fromComputer(ask.d)}>From this computer…</button>
          {cancel}
        </div>
      </>
    )
  }

  const status = card?.status
  return (
    <section className="pane disk-pane" aria-label="Disks">
      <header>
        <div className="pane-title-group">
          <h2>Disks</h2>
          <span className="hint" title="Manage 5.25&quot; floppy disks (Slot 6) and ProDOS hard disks (Slot 7)">
            {[hasS6 && 'Slot 6 Floppy', hasS7 && 'Slot 7 SmartPort'].filter(Boolean).join(' & ')}
          </span>
        </div>
        <div className="pane-header-actions">
          <button
            type="button"
            className="pane-close-btn"
            onClick={p.onClose}
            aria-label="Close disks"
            title="Close disks"
          >
            &times;
          </button>
        </div>
      </header>

      {p.error && (
        <div className="disk-error-banner" role="alert">
          <span>⚠️ {p.error}</span>
          <button type="button" onClick={p.onClearError} title="Dismiss">×</button>
        </div>
      )}
      {card?.configError && <div className="disk-error-banner" role="alert"><span>⚠️ {card.configError}</span></div>}
      {p.progress && (
        <div className="disk-progress-bar-container">
          <div className="disk-progress-labels"><span className="progress-detail">{p.progress.detail}</span></div>
          <div className="progress-track"><div className="progress-fill" style={{ width: `${p.progress.percent}%` }} /></div>
        </div>
      )}

      {status && !status.fsOk && (
        <div className="disk-error-banner" role="status">
          <span>Every drive loads from a FAT32 TF card, and there is none in the board. Insert one (formatted FAT32
            on a PC, 32 GB or smaller) and press ↻.</span>
        </div>
      )}
      <div className="card-row">
        {hasS6 && (
          <div className="io-card">
            <div className="io-card-title">SLOT 6 · DISK II</div>
            <div className="disk-drives">{floppy(0)}{floppy(1)}</div>
          </div>
        )}
        {hasS7 && (
          <div className="io-card">
            <div className="io-card-title">SLOT 7 · PRODOS HARD DISK</div>
            <div className="disk-drives">{hardDisk(2)}{hardDisk(3)}</div>
          </div>
        )}
      </div>

      <div className="shelf">
        <div className="shelf-head">
          <div className="shelf-title-wrap">
            <span className="io-card-title" title="Disk Library: Mainboard MicroSD (/sdcard/Disks via ESP32)">
              DISK LIBRARY · ESP32 MICROSD
            </span>
            <span
              className="shelf-info-icon"
              tabIndex={0}
              role="note"
              aria-label="Disk library information"
              title={
                'Disk Library (ESP32 Mainboard MicroSD)\n\n' +
                'Supported Formats:\n' +
                '• Slot 6 (Disk II 5.25" Floppy):\n' +
                '   .woz, .dsk, .do, .po, .nib\n' +
                '• Slot 7 (SmartPort ProDOS Hard Disk):\n' +
                '   .hdv, .po, .2mg (up to 32 MB)\n\n' +
                'Storage:\n' +
                '• Mainboard MicroSD socket J_SD1 on ESP32-S3\n' +
                '• Managed natively by ESP32 FATFS at /sdcard/Disks\n\n' +
                'Usage:\n' +
                '• Click any disk tile to mount into a drive\n' +
                '• "＋ Add disk" to upload from computer'
              }
            >
              ⓘ
            </span>
            <span className="disk-meta">
              {!status ? 'not read yet' : status.fsOk ? `${card!.files.length} image${card!.files.length === 1 ? '' : 's'}${filterQuery ? ` (${sortedFiles.length} shown)` : ''}`
                : 'no FAT32 card'}
            </span>
          </div>
          <div className="shelf-actions">
            {p.onBootPreset && (
              <div style={{ display: 'flex', gap: '4px', alignItems: 'center', marginRight: '8px' }}>
                <span style={{ fontSize: '11px', color: 'var(--text-subtle)' }}>Boot:</span>
                {([['dos33', 'DOS 3.3', 'Instant Boot DOS 3.3'],
                   ['prodos', 'ProDOS', 'Instant Boot ProDOS'],
                   ['totalreplay', 'Total Replay', 'Instant Boot Total Replay HD']] as const)
                  .filter(([id]) => hasCard(p.cardMask, PRESET_CARD[id]))
                  .map(([id, label, title]) => (
                    <button key={id} type="button" className="btn-disk-action secondary" style={{ padding: '2px 7px', fontSize: '11px' }} onClick={() => quiet(p.onBootPreset!(id))} title={title}>{label}</button>
                  ))}
              </div>
            )}
            {card?.files && card.files.length > 1 && (
              <label className="shelf-sort-label" title="Sort disk library">
                <span className="sort-icon" aria-hidden>↕</span>
                <select
                  className="shelf-sort-select"
                  value={sortMode}
                  onChange={(e) => changeSortMode(e.target.value as DiskSortMode)}
                  aria-label="Sort disks by"
                >
                  <option value="name-asc">Name (A–Z)</option>
                  <option value="name-desc">Name (Z–A)</option>
                  <option value="size-asc">Size (Smallest)</option>
                  <option value="size-desc">Size (Largest)</option>
                  <option value="type">Type (Floppy first)</option>
                  <option value="mounted">Mounted first</option>
                  <option value="card">Card order</option>
                </select>
              </label>
            )}
            {card?.files && card.files.length > 4 && (
              <div className="shelf-search-wrap">
                <input
                  type="search"
                  className="shelf-search-input"
                  placeholder="Filter..."
                  value={filterQuery}
                  onChange={(e) => setFilterQuery(e.target.value)}
                  aria-label="Filter disk images"
                />
                {filterQuery && (
                  <button
                    type="button"
                    className="shelf-search-clear"
                    onClick={() => setFilterQuery('')}
                    title="Clear filter"
                    aria-label="Clear filter"
                  >
                    ×
                  </button>
                )}
              </div>
            )}
            <button
              type="button"
              className="shelf-btn-icon"
              onClick={() => fromComputer(null)}
              disabled={busy || !onCard}
              title="Add disk image from computer (.dsk, .do, .po, .nib, .woz, .hdv, .2mg) to TF card library"
              aria-label="Add disk"
            >
              <span className="icon">＋</span> Add disk
            </button>
            <button
              type="button"
              className="shelf-btn-icon"
              disabled={busy || !onCard}
              onClick={() => quiet(createBlank())}
              title="Create new blank 140K floppy (.woz) in TF card library"
              aria-label="New blank floppy"
            >
              <span className="icon">＋</span> New blank
            </button>
            {hasS7 && (
              <button
                type="button"
                className="shelf-btn-icon"
                disabled={busy || !onCard}
                onClick={() => setAsk({ kind: 'new_hd' })}
                title="Create new formatted ProDOS hard disk (.hdv) in TF card library"
                aria-label="New ProDOS hard disk"
              >
                <span className="icon">＋</span> New HD
              </button>
            )}
            <button
              type="button"
              className="shelf-btn-icon refresh"
              onClick={() => quiet(p.onCardRefresh())}
              disabled={busy}
              title="Refresh TF card disk library"
              aria-label="Refresh files"
            >
              ↻
            </button>
          </div>
        </div>
        <div className="shelf-tiles">
          {sortedFiles.length > 0 ? (
            sortedFiles.map((f) => {
              const on = mountedOn(f)
              return (
                <div key={f.name} className={'tile' + (on.length ? ' mounted' : '')} title={diskTooltip(f)}>
                  <button type="button" className="tile-main" onClick={() => setAsk({ kind: 'file', file: f })} disabled={busy}
                    title={diskTooltip(f)}>
                    <span className="tile-icon" aria-hidden>{fitsDrive(f, 0) ? <IconFloppy size={15} /> : <IconDrive size={15} />}</span>
                    <span className="tile-name">{f.name}</span>
                    <span className="disk-meta">{kb(f.size)}{f.wozVersion ? ` · WOZ ${f.wozVersion}` : ''}{on.length ? ` · in ${on.map((d) => LABEL[d]).join(', ')}` : ''}</span>
                  </button>
                  <details className="dd-more tile-more">
                    <summary title="More options">⋯</summary>
                    <div className="dd-menu">
                      <button type="button" onClick={() => quiet(p.onCardDownload(f))} disabled={busy}
                        title={`Download copy of ${f.name}`}>
                        Download
                      </button>
                      {/\.woz$/i.test(f.name) && (
                        <button type="button" onClick={() => quiet(p.onCardDownload(f, true))} disabled={busy}
                          title="Decoded to DOS-order sectors; only a standard (unprotected) disk decodes">
                          Download as .dsk
                        </button>
                      )}
                      <button type="button" onClick={() => setAsk({ kind: 'delete', file: f })} disabled={busy || on.length > 0}
                        title={on.length ? `Mounted in ${on.map((d) => LABEL[d]).join(', ')}. Eject it first before deleting.` : `Delete ${f.name} from TF card`}>
                        Delete
                      </button>
                    </div>
                  </details>
                </div>
              )
            })
          ) : filterQuery ? (
            <div className="shelf-empty">
              <span>No disk images match &ldquo;{filterQuery}&rdquo;.</span>
              <button
                type="button"
                className="btn-disk-action secondary"
                onClick={() => setFilterQuery('')}
                style={{ marginTop: '8px' }}
              >
                Clear filter
              </button>
            </div>
          ) : (
            <div className="shelf-empty" title="Insert a FAT32 card or upload images to populate the disk library">
              <span>{onCard ? 'No disk images found on card. Click "＋ Add disk" above to upload.' : 'Insert FAT32 card to view images.'}</span>
            </div>
          )}
        </div>
      </div>

      <input ref={pickFile} type="file" accept={ACCEPT} hidden
        onChange={(e) => {
          const f = e.target.files?.[0]
          e.target.value = ''
          if (f) quiet(picked(f))
        }} />

      <dialog ref={dlg} className="disk-dialog" onClose={() => setAsk(null)}>{dialog()}</dialog>
    </section>
  )
}
