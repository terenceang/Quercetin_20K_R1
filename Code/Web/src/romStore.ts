const DB_NAME = 'q2e_roms_v1'
const STORE_NAME = 'files'

function openRomDb(): Promise<IDBDatabase> {
  return new Promise((resolve, reject) => {
    const req = indexedDB.open(DB_NAME, 1)
    req.onupgradeneeded = () => {
      if (!req.result.objectStoreNames.contains(STORE_NAME)) {
        req.result.createObjectStore(STORE_NAME, { keyPath: 'name' })
      }
    }
    req.onsuccess = () => resolve(req.result)
    req.onerror = () => reject(req.error)
  })
}

export function isRomFileName(name: string): boolean {
  const lower = name.toLowerCase()
  return lower.endsWith('.bin') || lower.endsWith('.rom') || lower.endsWith('.hex')
}

export async function loadSavedRoms(): Promise<Map<string, File>> {
  const map = new Map<string, File>()
  if (typeof indexedDB === 'undefined') return map
  try {
    const db = await openRomDb()
    const rows = await new Promise<Array<{ name: string; data: ArrayBuffer }>>((resolve, reject) => {
      const tx = db.transaction(STORE_NAME, 'readonly')
      const req = tx.objectStore(STORE_NAME).getAll()
      req.onsuccess = () => resolve(req.result ?? [])
      req.onerror = () => reject(req.error)
    })
    db.close()
    for (const r of rows) {
      map.set(r.name, new File([r.data], r.name))
    }
  } catch {
    // Ignore IndexedDB errors in private mode
  }
  return map
}

export async function saveRoms(files: Map<string, File>): Promise<void> {
  if (typeof indexedDB === 'undefined') return
  const entries = await Promise.all(
    Array.from(files.entries()).map(async ([name, f]) => ({
      name,
      data: await f.arrayBuffer(),
    })),
  )
  try {
    const db = await openRomDb()
    await new Promise<void>((resolve, reject) => {
      const tx = db.transaction(STORE_NAME, 'readwrite')
      const store = tx.objectStore(STORE_NAME)
      for (const e of entries) store.put(e)
      tx.oncomplete = () => resolve()
      tx.onerror = () => reject(tx.error)
    })
    db.close()
  } catch {
    // Ignore IndexedDB errors
  }
}

export async function clearSavedRoms(): Promise<void> {
  if (typeof indexedDB === 'undefined') return
  try {
    const db = await openRomDb()
    await new Promise<void>((resolve, reject) => {
      const tx = db.transaction(STORE_NAME, 'readwrite')
      tx.objectStore(STORE_NAME).clear()
      tx.oncomplete = () => resolve()
      tx.onerror = () => reject(tx.error)
    })
    db.close()
  } catch {
    // Ignore IndexedDB errors
  }
}
