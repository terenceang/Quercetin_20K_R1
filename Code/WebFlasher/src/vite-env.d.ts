declare module '*.css' {}

interface SerialOptions {
  baudRate: number
  dataBits?: 7 | 8
  stopBits?: 1 | 2
  parity?: 'none' | 'even' | 'odd'
  bufferSize?: number
  flowControl?: 'none' | 'hardware'
}

interface SerialOutputSignals {
  dataTerminalReady?: boolean
  requestToSend?: boolean
  break?: boolean
}

interface SerialPort {
  readonly readable: ReadableStream<Uint8Array> | null
  readonly writable: WritableStream<Uint8Array> | null
  open(options: SerialOptions): Promise<void>
  close(): Promise<void>
  setSignals(signals?: SerialOutputSignals): Promise<void>
  getInfo(): { usbVendorId?: number; usbProductId?: number }
}

interface SerialPortFilter {
  usbVendorId?: number
  usbProductId?: number
}

interface Navigator {
  serial: {
    requestPort(options?: { filters?: SerialPortFilter[] }): Promise<SerialPort>
    getPorts(): Promise<SerialPort[]>
  }
}
