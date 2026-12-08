#!/usr/bin/env node
// build-legacy-1x.mjs — Build or verify immutable content-addressed legacy 1.x
// effect catalogs and GLSL shaders for `shaders 1*` in noisemaker-for-love2d.
//
// Extracts pinned 1.x release trees from a noisemaker reference git repository
// and writes deduplicated JSON under noisemaker/legacy_1x/.
//
// Usage:
//   node tools/build-legacy-1x.mjs [--ref-repo <path>] [--check]

import { createHash } from 'node:crypto'
import { execFileSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, extname, join, relative, resolve } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const __dirname = dirname(fileURLToPath(import.meta.url))
const REPO_ROOT = resolve(__dirname, '..')
const OUT_DIR = join(REPO_ROOT, 'noisemaker', 'legacy_1x')

const EDITIONS = [
  { version: '1.5.48', tag: 'v1.5.48', revision: '8fe30fe6729f520fbb06951d0df7c2b86c2583c2' },
  { version: '1.0.359', tag: 'v1.0.359', revision: 'bd38cd7f91caab0914711022da72b24526640a16' },
  { version: '1.0.353', tag: 'v1.0.353', revision: '7c1ec2270057f89981b336aebad505fad351bc63' },
]

const LINE_MAP = {
  '1': '1.5.48',
  '1.5': '1.5.48',
  '1.5.48': '1.5.48',
  '1.0': '1.0.359',
  '1.0.359': '1.0.359',
  '1.0.353': '1.0.353',
}

function sha256Hex (data) {
  return createHash('sha256').update(data).digest('hex')
}

function filesUnder (dir, suffix) {
  if (!existsSync(dir)) return []
  return readdirSync(dir, { withFileTypes: true }).flatMap(entry => {
    const full = join(dir, entry.name)
    if (entry.isDirectory()) return filesUnder(full, suffix)
    if (!suffix || entry.name.endsWith(suffix)) return [full]
    return []
  }).sort()
}

function stableClone (value) {
  if (value === null || value === undefined || typeof value !== 'object') return value
  if (Array.isArray(value)) return value.map(stableClone)
  const out = {}
  for (const key of Object.keys(value)) {
    const child = value[key]
    if (child !== undefined && typeof child !== 'function') {
      out[key] = stableClone(child)
    }
  }
  return out
}

async function extractEdition (refRepo, revision) {
  const work = mkdtempSync(join(tmpdir(), 'nm-love2d-legacy1x-'))
  try {
    const tarBuf = execFileSync(
      'git',
      ['-C', refRepo, 'archive', '--format=tar', revision, '--', 'shaders/effects', 'shaders/src', 'share/palettes.json'],
      { maxBuffer: 256 * 1024 * 1024 }
    )
    execFileSync('tar', ['-xf', '-', '-C', work], { input: tarBuf })
    writeFileSync(join(work, 'package.json'), '{"type":"module"}\n', 'utf8')

    const effectsDir = join(work, 'shaders', 'effects')
    const digestHash = createHash('sha256')
    for (const full of filesUnder(effectsDir, '')) {
      const rel = relative(effectsDir, full).replace(/\\/g, '/')
      const raw = readFileSync(full)
      digestHash.update(`${rel}\0${raw.length}\0${sha256Hex(raw)}\n`)
    }
    const contentDigest = digestHash.digest('hex')

    const paths = filesUnder(effectsDir, 'definition.js')
    const effects = []
    const defBlobs = {}
    const shaderBlobs = {}

    for (const path of paths) {
      const relParts = relative(effectsDir, path).replace(/\\/g, '/').split('/')
      const ns = relParts[0]
      const name = relParts[1]
      const exported = (await import(pathToFileURL(path).href)).default
      const def = typeof exported === 'function' ? new exported() : exported
      if (!def) throw new Error(`empty definition: ${ns}/${name}`)
      if (!def.namespace) def.namespace = ns
      const func = def.func || name

      const glslDir = join(effectsDir, ns, name, 'glsl')
      const shaderRefs = {}
      for (const sp of filesUnder(glslDir, '')) {
        const ext = extname(sp).slice(1)
        if (!['glsl', 'vert', 'frag'].includes(ext)) continue
        const prog = sp.slice(sp.lastIndexOf('/') + 1, -(ext.length + 1))
        const src = readFileSync(sp, 'utf8').replace(/\r\n/g, '\n')
        const h = sha256Hex(src)
        shaderBlobs[h] = src
        shaderRefs[prog] ||= {}
        shaderRefs[prog][ext] = h
      }

      const plainDef = stableClone(def)
      delete plainDef.shaders
      const encodedDef = JSON.stringify(plainDef)
      const defHash = sha256Hex(encodedDef)
      defBlobs[defHash] = encodedDef

      effects.push({
        key: `${ns}/${name}`,
        namespace: ns,
        name,
        func,
        defHash,
        shaders: shaderRefs,
      })
    }

    return { contentDigest, effects, defBlobs, shaderBlobs }
  } finally {
    rmSync(work, { recursive: true, force: true })
  }
}

function checkExisting () {
  const editionsPath = join(OUT_DIR, 'editions.json')
  const catalogPath = join(OUT_DIR, 'catalog.json')
  const shadersPath = join(OUT_DIR, 'shaders.json')
  for (const p of [editionsPath, catalogPath, shadersPath]) {
    if (!existsSync(p)) {
      console.error(`Missing legacy 1.x artifact: ${p}`)
      process.exit(1)
    }
  }
  const editionsDoc = JSON.parse(readFileSync(editionsPath, 'utf8'))
  const catalog = JSON.parse(readFileSync(catalogPath, 'utf8'))
  const shaders = JSON.parse(readFileSync(shadersPath, 'utf8'))

  const editions = editionsDoc.editions || {}
  const lineMap = editionsDoc.lineMap || {}
  for (const [alias, target] of Object.entries(lineMap)) {
    if (!editions[target]) {
      console.error(`lineMap[${alias}] -> '${target}' missing from editions`)
      process.exit(1)
    }
  }
  for (const expected of EDITIONS) {
    const ed = editions[expected.version]
    if (!ed) {
      console.error(`Missing bundled edition ${expected.version}`)
      process.exit(1)
    }
    if (ed.revision !== expected.revision || ed.tag !== expected.tag) {
      console.error(`Edition ${expected.version} revision/tag mismatch`)
      process.exit(1)
    }
    for (const eff of ed.effects) {
      const rawDef = catalog[eff.defHash]
      if (typeof rawDef !== 'string' || sha256Hex(rawDef) !== eff.defHash) {
        console.error(`Corrupt definition blob ${eff.defHash} for ${eff.key} in ${expected.version}`)
        process.exit(1)
      }
      for (const [prog, stages] of Object.entries(eff.shaders || {})) {
        for (const [ext, h] of Object.entries(stages)) {
          const src = shaders[h]
          if (typeof src !== 'string' || sha256Hex(src) !== h) {
            console.error(`Corrupt shader blob ${h} for ${eff.key}/${prog}.${ext} in ${expected.version}`)
            process.exit(1)
          }
        }
      }
    }
  }
  console.log(
    `Verified ${Object.keys(editions).length} immutable legacy 1.x editions ` +
    `(${Object.keys(catalog).length} unique definitions, ${Object.keys(shaders).length} unique GLSL shaders)`
  )
}

async function main () {
  const args = process.argv.slice(2)
  if (args.includes('--check')) {
    checkExisting()
    return
  }
  let refRepo = resolve(REPO_ROOT, '..', 'noisemaker-2.x')
  const idx = args.indexOf('--ref-repo')
  if (idx !== -1 && args[idx + 1]) refRepo = resolve(args[idx + 1])

  const allCatalog = {}
  const allShaders = {}
  const editionsOut = {}

  for (const ed of EDITIONS) {
    console.log(`[legacy-1x] extracting ${ed.tag} (${ed.revision.slice(0, 8)})...`)
    const extracted = await extractEdition(refRepo, ed.revision)
    Object.assign(allCatalog, extracted.defBlobs)
    Object.assign(allShaders, extracted.shaderBlobs)
    const shaderCount = extracted.effects.reduce(
      (n, e) => n + Object.values(e.shaders).reduce((m, s) => m + Object.keys(s).length, 0),
      0
    )
    console.log(`[legacy-1x] ${ed.version}: ${extracted.effects.length} effects, ${shaderCount} GLSL files`)
    editionsOut[ed.version] = {
      version: ed.version,
      tag: ed.tag,
      revision: ed.revision,
      contentDigest: extracted.contentDigest,
      effects: extracted.effects,
    }
  }

  const sortObj = obj => Object.fromEntries(Object.keys(obj).sort().map(k => [k, obj[k]]))
  mkdirSync(OUT_DIR, { recursive: true })
  writeFileSync(
    join(OUT_DIR, 'editions.json'),
    JSON.stringify({ schemaVersion: 1, lineMap: LINE_MAP, editions: editionsOut }, null, 2) + '\n',
    'utf8'
  )
  writeFileSync(join(OUT_DIR, 'catalog.json'), JSON.stringify(sortObj(allCatalog), null, 2) + '\n', 'utf8')
  writeFileSync(join(OUT_DIR, 'shaders.json'), JSON.stringify(sortObj(allShaders), null, 2) + '\n', 'utf8')
  checkExisting()
}

main().catch(err => {
  console.error(err)
  process.exit(1)
})
