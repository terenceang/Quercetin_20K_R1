import { test } from 'node:test'
import assert from 'node:assert/strict'
import { generateTextPdf, formatPrinterHtml } from '../src/printerUtils.ts'

test('formatPrinterHtml translates ESC/P basic styles and form feeds', () => {
  const input = 'Normal \x1bEBold\x1bF \x1b-1Underline\x1b-0 \x1b4Italic\x1b5\n\x0cPage 2'
  const html = formatPrinterHtml(input)
  assert.ok(html.includes('<b>Bold</b>'), 'Should convert ESC E / ESC F to bold tags')
  assert.ok(html.includes('<u>Underline</u>'), 'Should convert ESC - 1 / ESC - 0 to underline tags')
  assert.ok(html.includes('<i>Italic</i>'), 'Should convert ESC 4 / ESC 5 to italic tags')
  assert.ok(html.includes('<div class="page-break"></div>'), 'Should convert Form Feed to page-break div')
})

test('generateTextPdf produces a valid PDF 1.4 document', () => {
  const text = '10 PRINT "HELLO WORLD"\n20 GOTO 10'
  const pdfBytes = generateTextPdf(text)
  const dec = new TextDecoder('latin1')
  const pdfStr = dec.decode(pdfBytes)

  assert.ok(pdfStr.startsWith('%PDF-1.4'), 'Must start with PDF-1.4 header')
  assert.ok(pdfStr.includes('/Type /Catalog'), 'Must define Catalog')
  assert.ok(pdfStr.includes('/Type /Pages'), 'Must define Pages dictionary')
  assert.ok(pdfStr.includes('/BaseFont /Courier'), 'Must use standard Courier font')
  assert.ok(pdfStr.includes('HELLO WORLD'), 'Must contain printed text')
  assert.ok(pdfStr.includes('xref'), 'Must have cross-reference table')
  assert.ok(pdfStr.endsWith('%%EOF\n'), 'Must end with EOF marker')
})

test('generateTextPdf creates multiple pages when form feeds are present', () => {
  const multiPageText = 'Page 1 Header\nLine on page 1\n\x0cPage 2 Header\nLine on page 2'
  const pdfBytes = generateTextPdf(multiPageText)
  const dec = new TextDecoder('latin1')
  const pdfStr = dec.decode(pdfBytes)

  assert.ok(pdfStr.includes('/Count 2'), 'Must report 2 pages in Pages object')
  assert.ok(pdfStr.includes('Page 1 Header'), 'Page 1 text present')
  assert.ok(pdfStr.includes('Page 2 Header'), 'Page 2 text present')
})
