/**
 * printerUtils.ts - Real printer and PDF export utilities for Apple //e virtual printer.
 *
 * Provides:
 *  - Native OS print integration via an isolated print frame (supports any real physical
 *    printer, AirPrint, CUPS, or system PDF printer).
 *  - Client-side, zero-dependency PDF 1.4 vector generator (paginated, Letter 8.5x11",
 *    Courier font, handling form feeds '\x0c' and line wrapping).
 *  - Client-side, zero-dependency PDF 1.4 image generator for dot-matrix canvases / Print Shop banners.
 *  - High-res PNG image export for continuous banners.
 */

/**
 * Strips or translates ESC/P control sequences to safe HTML/text for printing.
 */
export function formatPrinterHtml(rawText: string): string {
  // Normalize line endings
  let text = rawText.replace(/\r\n/g, '\n').replace(/\r/g, '\n')

  // Escape HTML entities
  text = text
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')

  // Handle ESC/P basic styles:
  // ESC E / ESC F : Bold on / off
  text = text.replace(/\x1bE/g, '<b>').replace(/\x1bF/g, '</b>')
  // ESC - 1 / ESC - 0 : Underline on / off
  text = text.replace(/\x1b-1/g, '<u>').replace(/\x1b-0/g, '</u>')
  // ESC 4 / ESC 5 : Italic on / off
  text = text.replace(/\x1b4/g, '<i>').replace(/\x1b5/g, '</i>')

  // Strip remaining control escape sequences: ESC followed by any single character or parameters
  text = text.replace(/\x1b[@A-Za-z0-9]/g, '')

  // Replace Form Feed (\x0c or visual marker) with CSS page-break div
  text = text.replace(/(\x0c|\n*--- FORM FEED ---\n*)/g, '<div class="page-break"></div>')

  return text
}

/**
 * Triggers the native operating system print dialog using an isolated iframe.
 * Supports plain text formatting or rasterized dot-matrix page canvases.
 */
export function printToRealPrinter(text: string, pages?: HTMLCanvasElement[]): void {
  if (typeof window === 'undefined') return
  if (!text && (!pages || pages.length === 0)) return

  const iframe = document.createElement('iframe')
  iframe.style.position = 'fixed'
  iframe.style.right = '0'
  iframe.style.bottom = '0'
  iframe.style.width = '0'
  iframe.style.height = '0'
  iframe.style.border = '0'
  document.body.appendChild(iframe)

  const doc = iframe.contentWindow?.document
  if (!doc) {
    document.body.removeChild(iframe)
    return
  }

  doc.open()

  if (pages && pages.length > 0) {
    // Multi-page dot matrix canvas printing
    const pageHtml = pages
      .map((canvas, idx) => {
        const url = canvas.toDataURL('image/png')
        return `<div class="dotmatrix-page"><img src="${url}" alt="Page ${idx + 1}" /></div>`
      })
      .join('\n')

    doc.write(`<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <title>Apple //e Dot Matrix Printout</title>
  <style>
    @page {
      size: letter portrait;
      margin: 6mm;
    }
    html, body {
      margin: 0;
      padding: 0;
      background: #fff;
    }
    .dotmatrix-page {
      page-break-after: always;
      break-after: page;
      width: 100%;
      box-sizing: border-box;
      display: flex;
      justify-content: center;
      align-items: center;
    }
    img {
      max-width: 100%;
      height: auto;
      display: block;
    }
  </style>
</head>
<body>
  ${pageHtml}
</body>
</html>`)
  } else {
    // Pure text printing
    const formattedHtml = formatPrinterHtml(text)
    doc.write(`<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <title>Apple //e Printout</title>
  <style>
    @page {
      size: letter portrait;
      margin: 15mm 15mm 15mm 15mm;
    }
    body {
      margin: 0;
      padding: 0;
      color: #000;
      background: #fff;
      font-family: "Courier New", Courier, monospace;
      font-size: 10pt;
      line-height: 1.3;
    }
    pre {
      margin: 0;
      white-space: pre-wrap;
      word-break: break-all;
      font-family: inherit;
      font-size: inherit;
    }
    .page-break {
      page-break-after: always;
      break-after: page;
      height: 0;
      margin: 0;
      padding: 0;
      border: 0;
    }
  </style>
</head>
<body>
  <pre>${formattedHtml}</pre>
</body>
</html>`)
  }
  doc.close()

  // Wait for images/resources to lay out before calling print
  setTimeout(() => {
    try {
      iframe.contentWindow?.focus()
      iframe.contentWindow?.print()
    } finally {
      setTimeout(() => {
        document.body.removeChild(iframe)
      }, 1000)
    }
  }, 250)
}

/**
 * Escapes characters for PDF literal strings (parentheses and backslashes).
 */
function escapePdfText(str: string): string {
  return str.replace(/\\/g, '\\\\').replace(/\(/g, '\\(').replace(/\)/g, '\\)')
}

/**
 * Minimal zero-dependency PDF 1.4 document generator for plain text.
 * Generates standard Letter (8.5x11 inch = 612x792 pt) pages using built-in Courier font.
 */
export function generateTextPdf(rawText: string): Uint8Array {
  const enc = new TextEncoder()

  // Page geometry in standard PDF points (1/72 inch)
  const PAGE_WIDTH = 612
  const PAGE_HEIGHT = 792
  const MARGIN_LEFT = 45 // ~0.625 inch
  const MARGIN_TOP = 45
  const FONT_SIZE = 10
  const LINE_HEIGHT = 12
  const MAX_LINES_PER_PAGE = Math.floor((PAGE_HEIGHT - MARGIN_TOP * 2) / LINE_HEIGHT) // ~58 lines

  // Pre-process text: split on Form Feed or natural line feeds
  const rawPages = rawText.split(/\x0c|\n*--- FORM FEED ---\n*/g)
  const pagesLines: string[][] = []

  for (const pageContent of rawPages) {
    const rawLines = pageContent.replace(/\r\n/g, '\n').replace(/\r/g, '\n').split('\n')
    let curPage: string[] = []

    for (const line of rawLines) {
      // Basic wrap at ~80 characters for standard Courier 10pt
      if (line.length > 80) {
        for (let i = 0; i < line.length; i += 80) {
          if (curPage.length >= MAX_LINES_PER_PAGE) {
            pagesLines.push(curPage)
            curPage = []
          }
          curPage.push(line.slice(i, i + 80))
        }
      } else {
        if (curPage.length >= MAX_LINES_PER_PAGE) {
          pagesLines.push(curPage)
          curPage = []
        }
        curPage.push(line)
      }
    }
    if (curPage.length > 0 || pagesLines.length === 0) {
      pagesLines.push(curPage)
    }
  }

  const numPages = pagesLines.length

  // Build PDF Objects
  const objects: Map<number, { header: string; data?: Uint8Array; footer?: string }> = new Map()

  // Object 1: Catalog
  objects.set(1, {
    header: '<< /Type /Catalog /Pages 2 0 R >>',
  })

  // Object 2: Pages root
  const pageObjIds: number[] = []
  for (let i = 0; i < numPages; i++) {
    pageObjIds.push(4 + i * 2)
  }
  objects.set(2, {
    header: `<< /Type /Pages /Kids [ ${pageObjIds.map((id) => `${id} 0 R`).join(' ')} ] /Count ${numPages} >>`,
  })

  // Object 3: Standard Base-14 Font (Courier)
  objects.set(3, {
    header: '<< /Type /Font /Subtype /Type1 /BaseFont /Courier /Encoding /WinAnsiEncoding >>',
  })

  // Per-page objects: (Page, ContentStream)
  for (let i = 0; i < numPages; i++) {
    const pageId = 4 + i * 2
    const contentId = pageId + 1

    objects.set(pageId, {
      header: `<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${PAGE_WIDTH} ${PAGE_HEIGHT}] /Resources << /Font << /F1 3 0 R >> >> /Contents ${contentId} 0 R >>`,
    })

    const lines = pagesLines[i]
    let streamText = 'BT\n/F1 ' + FONT_SIZE + ' Tf\n'
    let currentY = PAGE_HEIGHT - MARGIN_TOP

    for (const l of lines) {
      const cleanLine = escapePdfText(l.replace(/[\x00-\x08\x0b\x0e-\x1f\x7f-\xff]/g, ''))
      streamText += `1 0 0 1 ${MARGIN_LEFT} ${currentY} Tm (${cleanLine}) Tj\n`
      currentY -= LINE_HEIGHT
    }
    streamText += 'ET\n'

    const streamBytes = enc.encode(streamText)
    objects.set(contentId, {
      header: `<< /Length ${streamBytes.length} >>\nstream\n`,
      data: streamBytes,
      footer: '\nendstream',
    })
  }

  return assemblePdf(objects, 3 + numPages * 2)
}

function dataUrlToBytes(dataUrl: string): Uint8Array {
  const b64 = dataUrl.split(',')[1]
  const binary = atob(b64)
  const bytes = new Uint8Array(binary.length)
  for (let i = 0; i < binary.length; i++) {
    bytes[i] = binary.charCodeAt(i)
  }
  return bytes
}

/**
 * Zero-dependency PDF 1.4 generator for rendered dot-matrix canvas pages.
 * Embeds full-fidelity raster graphics using standard /DCTDecode (JPEG) images.
 */
export function generateCanvasPdf(pages: HTMLCanvasElement[]): Uint8Array {
  const enc = new TextEncoder()
  const numPages = pages.length

  const PAGE_WIDTH = 612 // Letter width in pt
  const PAGE_HEIGHT = 792 // Letter height in pt
  const PRINT_WIDTH = 576 // 8.0 inches in pt
  const PRINT_HEIGHT = 756 // 10.5 inches in pt
  const OFFSET_X = 18 // 0.25 inch margin
  const OFFSET_Y = 18

  const objects: Map<number, { header: string; data?: Uint8Array; footer?: string }> = new Map()

  // Object 1: Catalog
  objects.set(1, {
    header: '<< /Type /Catalog /Pages 2 0 R >>',
  })

  // Object 2: Pages root
  const pageObjIds: number[] = []
  for (let i = 0; i < numPages; i++) {
    pageObjIds.push(3 + i * 3)
  }
  objects.set(2, {
    header: `<< /Type /Pages /Kids [ ${pageObjIds.map((id) => `${id} 0 R`).join(' ')} ] /Count ${numPages} >>`,
  })

  // For each page:
  // Page obj: 3 + 3*i
  // Content obj: 4 + 3*i
  // Image obj: 5 + 3*i
  for (let i = 0; i < numPages; i++) {
    const pageObjId = 3 + i * 3
    const contentObjId = 4 + i * 3
    const imageObjId = 5 + i * 3
    const imgName = `Img${i + 1}`

    objects.set(pageObjId, {
      header: `<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${PAGE_WIDTH} ${PAGE_HEIGHT}] /Resources << /XObject << /${imgName} ${imageObjId} 0 R >> >> /Contents ${contentObjId} 0 R >>`,
    })

    const contentText = `q ${PRINT_WIDTH} 0 0 ${PRINT_HEIGHT} ${OFFSET_X} ${OFFSET_Y} cm /${imgName} Do Q\n`
    const contentBytes = enc.encode(contentText)
    objects.set(contentObjId, {
      header: `<< /Length ${contentBytes.length} >>\nstream\n`,
      data: contentBytes,
      footer: '\nendstream',
    })

    const canvas = pages[i]
    const dataUrl = canvas.toDataURL('image/jpeg', 0.92)
    const jpegBytes = dataUrlToBytes(dataUrl)

    objects.set(imageObjId, {
      header: `<< /Type /XObject /Subtype /Image /Width ${canvas.width} /Height ${canvas.height} /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length ${jpegBytes.length} >>\nstream\n`,
      data: jpegBytes,
      footer: '\nendstream',
    })
  }

  return assemblePdf(objects, 2 + numPages * 3)
}

function assemblePdf(objects: Map<number, { header: string; data?: Uint8Array; footer?: string }>, totalObjs: number): Uint8Array {
  const enc = new TextEncoder()
  const chunks: Uint8Array[] = []
  const xrefOffsets = new Map<number, number>()
  let currentOffset = 0

  function appendStr(s: string) {
    const b = enc.encode(s)
    chunks.push(b)
    currentOffset += b.length
  }

  function appendBytes(b: Uint8Array) {
    chunks.push(b)
    currentOffset += b.length
  }

  appendStr('%PDF-1.4\n%\xe2\xe3\xcf\xd3\n')

  for (let objId = 1; objId <= totalObjs; objId++) {
    xrefOffsets.set(objId, currentOffset)
    appendStr(`${objId} 0 obj\n`)
    const obj = objects.get(objId)!
    appendStr(obj.header)
    if (obj.data) {
      appendBytes(obj.data)
    }
    if (obj.footer) {
      appendStr(obj.footer)
    }
    appendStr('\nendobj\n')
  }

  const xrefPos = currentOffset
  appendStr(`xref\n0 ${totalObjs + 1}\n0000000000 65535 f \n`)
  for (let objId = 1; objId <= totalObjs; objId++) {
    const offStr = String(xrefOffsets.get(objId)!).padStart(10, '0')
    appendStr(`${offStr} 00000 n \n`)
  }

  appendStr(`trailer\n<< /Size ${totalObjs + 1} /Root 1 0 R >>\nstartxref\n${xrefPos}\n%%EOF\n`)

  const totalLength = chunks.reduce((sum, c) => sum + c.length, 0)
  const result = new Uint8Array(totalLength)
  let offset = 0
  for (const c of chunks) {
    result.set(c, offset)
    offset += c.length
  }
  return result
}

/**
 * Downloads printer text as a PDF document.
 */
export function downloadPdf(text: string, filename?: string): void {
  if (!text || typeof window === 'undefined') return
  const pdfBytes = generateTextPdf(text)
  const blob = new Blob([pdfBytes as unknown as BlobPart], { type: 'application/pdf' })
  const url = URL.createObjectURL(blob)
  const a = document.createElement('a')
  a.href = url
  const defaultName = `apple2_printout_${new Date().toISOString().slice(0, 19).replace(/[:T]/g, '-')}.pdf`
  a.download = filename || defaultName
  a.click()
  URL.revokeObjectURL(url)
}

/**
 * Downloads rendered dot-matrix canvas pages as a high-resolution PDF document.
 */
export function downloadCanvasPdf(pages: HTMLCanvasElement[], filename?: string): void {
  if (!pages || pages.length === 0 || typeof window === 'undefined') return
  const pdfBytes = generateCanvasPdf(pages)
  const blob = new Blob([pdfBytes as unknown as BlobPart], { type: 'application/pdf' })
  const url = URL.createObjectURL(blob)
  const a = document.createElement('a')
  a.href = url
  const defaultName = `apple2_dotmatrix_${new Date().toISOString().slice(0, 19).replace(/[:T]/g, '-')}.pdf`
  a.download = filename || defaultName
  a.click()
  URL.revokeObjectURL(url)
}

/**
 * Downloads the complete continuous banner or roll as a PNG image.
 */
export function downloadCanvasImage(canvas: HTMLCanvasElement, filename?: string): void {
  if (!canvas || typeof window === 'undefined') return
  const url = canvas.toDataURL('image/png')
  const a = document.createElement('a')
  a.href = url
  const defaultName = `apple2_banner_${new Date().toISOString().slice(0, 19).replace(/[:T]/g, '-')}.png`
  a.download = filename || defaultName
  a.click()
}
