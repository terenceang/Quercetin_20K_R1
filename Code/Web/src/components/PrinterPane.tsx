import { useEffect, useRef, useState } from 'react'
import {
  printToRealPrinter,
  downloadPdf,
  downloadCanvasPdf,
  downloadCanvasImage,
} from '../printerUtils'
import {
  renderDotMatrix,
  sliceCanvasPages,
  hasDotMatrixGraphics,
} from '../dotmatrix'

interface Props {
  text: string
  raw?: string
  onClear: () => void
  onClose?: () => void
}

/**
 * Virtual Centronics / Grappler+ parallel printer output pane.
 * Features:
 *  - Epson ESC/P 9-Pin Dot Matrix Graphics & Banner Emulator
 *  - Authentic Continuous Fanfold Tractor-Feed Paper (Green-Bar & Plain Paper)
 *  - Real-time bit-image rendering for Broderbund The Print Shop banners & graphics
 *  - Sideways Horizontal Banner View mode
 *  - 1-Click Print to Physical Printer, Vector/Raster PDF, PNG Image, and Text Export
 */
export function PrinterPane({ text, raw = '', onClear, onClose }: Props) {
  const containerRef = useRef<HTMLDivElement>(null)
  const canvasRef = useRef<HTMLCanvasElement>(null)
  const textRef = useRef<HTMLDivElement>(null)

  const [copied, setCopied] = useState(false)
  const [viewMode, setViewMode] = useState<'dotmatrix' | 'text'>('dotmatrix')
  const [paperStyle, setPaperStyle] = useState<'greenbar' | 'plain'>('greenbar')
  const [bannerMode, setBannerMode] = useState(false) // Sideways horizontal banner view
  const [zoom, setZoom] = useState<'fit' | '50' | '100'>('fit')
  const [pageCount, setPageCount] = useState(1)

  const activeContent = raw || text

  // Automatically switch to dot matrix view if graphics commands are detected
  useEffect(() => {
    if (viewMode !== 'dotmatrix' && raw && hasDotMatrixGraphics(raw)) {
      setViewMode('dotmatrix')
    }
  }, [raw, viewMode])

  // Render dot matrix canvas whenever printer content or paper style updates (debounced during bursts)
  useEffect(() => {
    if (viewMode !== 'dotmatrix' || !canvasRef.current) return
    const timer = window.setTimeout(() => {
      if (!canvasRef.current) return
      const res = renderDotMatrix(canvasRef.current, activeContent, { paperStyle })
      setPageCount(res.pages)

      // Auto-scroll so the print head stays at the bottom of the printer window
      // (paper feeds upward as new lines are printed)
      if (containerRef.current && canvasRef.current) {
        if (bannerMode) {
          containerRef.current.scrollLeft = containerRef.current.scrollWidth
        } else {
          const canvasEl = canvasRef.current
          const scale = canvasEl.clientHeight / Math.max(1, res.height)
          const headPx = canvasEl.offsetTop + res.cursorY * scale
          const winH = containerRef.current.clientHeight
          containerRef.current.scrollTop = Math.max(0, headPx + 32 - winH)
        }
      }
    }, 60)
    return () => window.clearTimeout(timer)
  }, [activeContent, viewMode, paperStyle, bannerMode])

  // Auto-scroll plain text view
  useEffect(() => {
    if (viewMode === 'text' && textRef.current) {
      textRef.current.scrollTop = textRef.current.scrollHeight
    }
  }, [text, viewMode])

  const handleCopy = async () => {
    if (!text) return
    try {
      await navigator.clipboard.writeText(text)
      setCopied(true)
      setTimeout(() => setCopied(false), 2000)
    } catch {
      // ignore
    }
  }

  const getSlicedPages = () => {
    if (viewMode !== 'dotmatrix' || !canvasRef.current) return []
    return sliceCanvasPages(canvasRef.current, pageCount)
  }

  const handlePrint = () => {
    if (!activeContent) return
    const pages = getSlicedPages()
    if (pages.length > 0) {
      printToRealPrinter(text, pages)
    } else {
      printToRealPrinter(text)
    }
  }

  const handlePdf = () => {
    if (!activeContent) return
    const pages = getSlicedPages()
    if (pages.length > 0) {
      downloadCanvasPdf(pages)
    } else {
      downloadPdf(text)
    }
  }

  const handleDownloadPng = () => {
    if (canvasRef.current) {
      downloadCanvasImage(canvasRef.current)
    }
  }

  const handleDownloadTxt = () => {
    if (!text) return
    const blob = new Blob([text], { type: 'text/plain;charset=utf-8' })
    const url = URL.createObjectURL(blob)
    const a = document.createElement('a')
    a.href = url
    a.download = `printer_${new Date().toISOString().slice(0, 19).replace(/[:T]/g, '-')}.txt`
    a.click()
    URL.revokeObjectURL(url)
  }

  return (
    <section className="pane console-pane printer-pane">
      <header>
        <div className="pane-title-group">
          <h2>Printer</h2>
          <span className="hint">
            {viewMode === 'dotmatrix'
              ? `Epson FX-80 Dot Matrix • ${pageCount} Page${pageCount > 1 ? 's' : ''}`
              : 'Slot 1 Grappler+ Parallel Interface'}
          </span>
        </div>
        <div className="pane-header-actions">
          {/* View Mode Toggle: Dot Matrix vs Plain Text */}
          <div className="printer-btn-group" role="group" aria-label="View Mode">
            <button
              type="button"
              className={'printer-mode-btn' + (viewMode === 'dotmatrix' ? ' active' : '')}
              onClick={() => setViewMode('dotmatrix')}
              title="Dot Matrix Graphics & Banner Canvas"
            >
              🖨️ Matrix
            </button>
            <button
              type="button"
              className={'printer-mode-btn' + (viewMode === 'text' ? ' active' : '')}
              onClick={() => setViewMode('text')}
              title="Plain Text Monospace View"
            >
              📄 Text
            </button>
          </div>

          {/* Dot Matrix Specific Options */}
          {viewMode === 'dotmatrix' && (
            <>
              <button
                type="button"
                className={'printer-sub-btn' + (paperStyle === 'greenbar' ? ' active' : '')}
                onClick={() => setPaperStyle((s) => (s === 'greenbar' ? 'plain' : 'greenbar'))}
                title={paperStyle === 'greenbar' ? 'Paper: Green-Bar (Click for Plain)' : 'Paper: Plain (Click for Green-Bar)'}
              >
                {paperStyle === 'greenbar' ? '🟩 Green-Bar' : '⚪ Plain'}
              </button>

              <button
                type="button"
                className={'printer-sub-btn' + (bannerMode ? ' active' : '')}
                onClick={() => setBannerMode((b) => !b)}
                title="Rotate 90° for Horizontal Banner View (The Print Shop banners)"
              >
                {bannerMode ? '🔄 Banner (Horiz)' : '📜 Roll (Vert)'}
              </button>

              <div className="printer-btn-group" role="group" aria-label="Zoom Level">
                <button
                  type="button"
                  className={'printer-zoom-btn' + (zoom === 'fit' ? ' active' : '')}
                  onClick={() => setZoom('fit')}
                  title="Fit to Window"
                >
                  Fit
                </button>
                <button
                  type="button"
                  className={'printer-zoom-btn' + (zoom === '50' ? ' active' : '')}
                  onClick={() => setZoom('50')}
                  title="50% Zoom"
                >
                  50%
                </button>
                <button
                  type="button"
                  className={'printer-zoom-btn' + (zoom === '100' ? ' active' : '')}
                  onClick={() => setZoom('100')}
                  title="100% 1:1 Pixel Scale"
                >
                  100%
                </button>
              </div>
            </>
          )}

          {/* Action Buttons */}
          <button
            type="button"
            onClick={handlePrint}
            disabled={!activeContent}
            title="Print to physical printer via OS print dialog"
          >
            🖨️ Print
          </button>
          <button
            type="button"
            onClick={handlePdf}
            disabled={!activeContent}
            title={viewMode === 'dotmatrix' ? 'Download High-Res Dot Matrix PDF' : 'Download Vector Text PDF'}
          >
            📄 PDF
          </button>
          {viewMode === 'dotmatrix' && (
            <button
              type="button"
              onClick={handleDownloadPng}
              disabled={!activeContent}
              title="Download high-resolution continuous banner / roll image (PNG)"
            >
              🖼️ PNG
            </button>
          )}
          <button
            type="button"
            onClick={handleCopy}
            disabled={!text}
            title="Copy printed text to clipboard"
          >
            {copied ? 'Copied!' : 'Copy'}
          </button>
          <button
            type="button"
            onClick={handleDownloadTxt}
            disabled={!text}
            title="Download plain text file"
          >
            TXT
          </button>
          <button
            type="button"
            onClick={onClear}
            disabled={!activeContent}
            title="Clear printer paper roll"
          >
            Clear
          </button>
          {onClose && (
            <button
              type="button"
              className="pane-close-btn"
              onClick={onClose}
              aria-label="Close printer"
              title="Close printer"
            >
              &times;
            </button>
          )}
        </div>
      </header>

      {/* Main Content Area: Printer Window with upward paper feed */}
      {viewMode === 'dotmatrix' ? (
        <div className="printer-window">
          <div
            ref={containerRef}
            className={
              'printer-canvas-container' +
              (bannerMode ? ' banner-horizontal' : '') +
              ` zoom-${zoom}`
            }
          >
            <div className="printer-canvas-stage">
              <canvas
                ref={canvasRef}
                className={'dotmatrix-canvas' + (bannerMode ? ' rotated-banner' : '')}
              />
            </div>
          </div>
          {!bannerMode && <div className="printer-platen" aria-hidden="true" />}
        </div>
      ) : (
        <div className="printer-window">
          <div ref={textRef} className="printer-paper-window">
            <pre className="console printer-paper">
              {text || 'Ready. Output sent to Slot 1 (e.g. PR#1 in BASIC) appears here...'}
            </pre>
          </div>
          <div className="printer-platen" aria-hidden="true" />
        </div>
      )}
    </section>
  )
}
