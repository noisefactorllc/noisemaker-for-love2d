import assert from 'node:assert/strict'
import test from 'node:test'
import { validateCapabilityReport } from '../tools/qualify-capabilities.mjs'

const required = [
  'solid', 'asymmetric_alpha_marker', 'float_target', 'mrt_two_outputs',
  'synth_remap_uniform_lowering', 'gl_VertexID_points', 'vertex_texelFetch',
  'volume_texture', 'state_restoration',
]
const sourceHashes = Object.fromEntries([
  'noisemaker/runtime/capabilities.lua',
  'parity/capabilities/main.lua',
  'parity/capabilities/conf.lua',
].map(name => [name, 'a'.repeat(64)]))

function report() {
  const probes = Object.fromEntries(required.map(name => [name, { status: 'pass' }]))
  probes.half_packing = {
    status: 'unsupported',
    reason: "shader compilation: 'packHalf2x16': no matching overloaded function found",
  }
  probes.gl_PointSize = {
    status: 'fail',
    reason: 'PIXEL MISMATCH: gl_PointSize requested widths 1 and 7; observed 1 and 1',
  }
  return {
    schema: 'noisemaker-love-capabilities-v1',
    host: { love: { major: 11, minor: 5 }, renderer: { vendor: 'Apple', device: 'Apple M4' } },
    probes, counts: { pass: 9, fail: 1, unsupported: 1 }, ok: false,
    sourceHashes: { ...sourceHashes },
  }
}

test('the measured M4 direct-API limits remain visible while fallbacks qualify', () => {
  assert.deepEqual(validateCapabilityReport(report()), {
    device: 'Apple M4', requiredPassed: 9, halfPacking: 'unsupported', shaderPointSize: 'fail',
  })
})

test('a host with all direct capabilities also qualifies', () => {
  const value = report()
  value.probes.half_packing = { status: 'pass' }
  value.probes.gl_PointSize = { status: 'pass' }
  value.counts = { pass: 11, fail: 0, unsupported: 0 }
  value.ok = true
  assert.equal(validateCapabilityReport(value).requiredPassed, 9)
})

test('a software or unrecognized renderer cannot enter the GPU lane', () => {
  const value = report()
  value.host.renderer = { vendor: 'Google', device: 'SwiftShader' }
  assert.throws(() => validateCapabilityReport(value), /Apple GPU/)
})

test('required pixel probes and other point-size failures remain blocking', () => {
  const value = report()
  value.probes.mrt_two_outputs = { status: 'fail', reason: 'wrong attachment' }
  value.counts = { pass: 8, fail: 2, unsupported: 1 }
  assert.throws(() => validateCapabilityReport(value), /mrt_two_outputs/)
  const changed = report()
  changed.probes.gl_PointSize.reason = 'PIXEL MISMATCH: gl_PointSize requested widths 1 and 7; observed 3 and 3'
  assert.throws(() => validateCapabilityReport(changed), /observed 1 and 1/)
})

test('an unrelated half-packing failure and missing source proof remain blocking', () => {
  const value = report()
  value.probes.half_packing = { status: 'fail', reason: 'wrong pixels' }
  value.counts = { pass: 9, fail: 2, unsupported: 0 }
  assert.throws(() => validateCapabilityReport(value), /direct GLSL builtin/)
  const changed = report()
  delete changed.sourceHashes['noisemaker/runtime/capabilities.lua']
  assert.throws(() => validateCapabilityReport(changed), /source hash/)
})

test('a malformed or fatal native report cannot qualify', () => {
  const malformed = [null, undefined, {}, 'report', [], { schema: 'noisemaker-love-capabilities-v1', ok: false, fatal: 'probe crashed' }]
  for (const value of malformed) assert.throws(() => validateCapabilityReport(value))
  const changed = report()
  changed.probes.solid = null
  assert.throws(() => validateCapabilityReport(changed))
  const partial = report()
  partial.counts = { pass: 9, fail: 1 }
  assert.throws(() => validateCapabilityReport(partial))
})

test('source hashes must be exact lowercase sha256 digests', () => {
  for (const bad of ['a'.repeat(63), 'a'.repeat(65), 'A'.repeat(64), 'a'.repeat(64) + '\n', 7, null]) {
    const changed = report()
    changed.sourceHashes['parity/capabilities/main.lua'] = bad
    assert.throws(() => validateCapabilityReport(changed), /source hash/)
  }
  const pinned = report()
  pinned.sourceHashes['parity/capabilities/main.lua'] = 'a'.repeat(64).replace(/a$/, 'b')
  assert.equal(validateCapabilityReport(pinned).device, 'Apple M4')
})

test('the reported device must be a single Apple Silicon line', () => {
  for (const device of ['Apple M4\n', 'Apple M4\r', 'Apple M4\u0000', ' Apple M4', 'Apple M4\nQUALIFIED entra', 'Apple M']) {
    const changed = report()
    changed.host.renderer.device = device
    assert.throws(() => validateCapabilityReport(changed), /Apple Silicon/, JSON.stringify(device))
  }
  const suffixed = report()
  suffixed.host.renderer.device = 'Apple M4 Pro'
  assert.equal(validateCapabilityReport(suffixed).device, 'Apple M4 Pro')
})

test('a half-packing opt-out must name only the missing builtin', () => {
  for (const reason of [
    'timed out while probing packHalf2x16',
    'probe crashed: packHalf2x16 timed out',
    "shader compilation: 'packHalf2x16': no matching overloaded function found; readback failed",
    "shader compilation: 'unpackHalf2x16': no matching overloaded function found",
    "canvas allocation: 'packHalf2x16': no matching overloaded function found",
    'packHalf2x16',
  ]) {
    const changed = report()
    changed.probes.half_packing = { status: 'unsupported', reason }
    assert.throws(() => validateCapabilityReport(changed), /half[- ]packing|builtin/, reason)
  }
})

test('prototype members never stand in for measured probes, counts, or proof', () => {
  const parsed = JSON.parse('{"__proto__":{"status":"pass"},"solid":{"status":"pass"}}')
  const changed = report()
  changed.probes = parsed
  assert.throws(() => validateCapabilityReport(changed), /every native probe must run/)
  const inherited = report()
  inherited.probes = Object.assign(Object.create({ gl_PointSize: { status: 'pass' } }), inherited.probes)
  delete inherited.probes.gl_PointSize
  assert.throws(() => validateCapabilityReport(inherited), /every native probe must run/)
  for (const key of ['noisemaker/runtime/capabilities.lua', 'parity/capabilities/conf.lua',
    'parity/capabilities/main.lua']) {
    const hashes = report()
    const inheritedHash = {}
    Object.setPrototypeOf(inheritedHash, { [key]: 'a'.repeat(64) })
    for (const name of Object.keys(hashes.sourceHashes)) {
      if (name !== key) inheritedHash[name] = hashes.sourceHashes[name]
    }
    hashes.sourceHashes = inheritedHash
    assert.throws(() => validateCapabilityReport(hashes), /source hash/, key)
  }
  const counts = report()
  counts.counts = Object.create({ pass: 9, fail: 1, unsupported: 1 })
  assert.throws(() => validateCapabilityReport(counts), /measured total/)
  const inheritedStatus = report()
  inheritedStatus.probes.solid = Object.create({ status: 'pass', reason: 'inherited' })
  assert.throws(() => validateCapabilityReport(inheritedStatus), /required native probe solid/)
  const inheritedOptOut = report()
  inheritedOptOut.probes.half_packing = Object.create({
    status: 'unsupported',
    reason: "shader compilation: 'packHalf2x16': no matching overloaded function found",
  })
  assert.throws(() => validateCapabilityReport(inheritedOptOut), /half packing may only lack/)
  assert.equal({}.status, undefined)
})
