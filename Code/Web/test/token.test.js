// node --test test/token.test.js
// The board's code: taken from the QR link's #t=, asked for once on a refusal,
// and not asked again by requests that were waiting while it was typed.
import assert from 'node:assert/strict'
import { test } from 'node:test'

const CODE = 'K7PM3XQ9'
let prompts = 0
let answer = null
globalThis.window = { prompt: () => { prompts++; return answer } }
globalThis.location = { hash: '#t=k7pm-3xq9', pathname: '/', search: '' }
globalThis.history = { replaceState: () => { globalThis.location.hash = '' } }
globalThis.fetch = async (_url, opts) => {
  const ok = opts.headers['X-A2-Token'] === CODE
  return new Response(ok ? '{}' : 'no', { status: ok ? 200 : 401 })
}

const { getToken, setToken, httpApi } = await import('../src/api.js')

test('the QR link signs the browser in and leaves the address bar', () => {
  assert.equal(getToken(), CODE)
  assert.equal(location.hash, '')
})

test('a refusal asks once, then every waiting request uses the code', async () => {
  setToken('')
  answer = CODE.toLowerCase()
  const web = httpApi('http://board')
  const all = await Promise.all([1, 2, 3].map(() => web.call('GET', '/api/status')))
  assert.deepEqual(all.map((r) => r.status), [200, 200, 200])
  assert.equal(prompts, 1)
})

test('cancelled, it stops asking', async () => {
  setToken(''); prompts = 0; answer = null
  const web = httpApi('http://board')
  assert.equal((await web.call('GET', '/api/status')).status, 401)
  assert.equal((await web.call('GET', '/api/status')).status, 401)
  assert.equal(prompts, 1)
})
