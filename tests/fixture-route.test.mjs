import test from 'node:test'
import assert from 'node:assert/strict'
import {resolve} from 'node:path'
import {createHash} from 'node:crypto'
import {resolveReference} from '../tools/reference.mjs'
import {routeFixtures} from '../tools/fixture-route.mjs'
const authority=await resolveReference({projectRoot:resolve(import.meta.dirname,'..'),referenceRoot:process.env.NM_REFERENCE_ROOT})
test('fixture migration retains original bytes and pins the existing legacy edition',async()=>{
  const source='search classicNoisedeck\ncaustic(seed: 1).write(o0)\nrender(o0)\n'
  const fixture={id:'retired',source,effects:[]}
  const [routed]=await routeFixtures([fixture],authority)
  assert.equal(fixture.source,source)
  assert.equal(routed.qualification.original.source,source)
  assert.equal(routed.qualification.original.sha256,createHash('sha256').update(source).digest('hex'))
  assert.equal(routed.source,routed.qualification.migration.source)
  assert.match(routed.source,/shaders 1\n/)
  assert.deepEqual(routed.qualification.edition,{version:'1.5.48',revision:'8fe30fe6729f520fbb06951d0df7c2b86c2583c2'})
  assert.equal(routed.qualification.status,'stable')
  assert.ok(routed.qualification.migration.report.some(item=>item.kind==='pragma'))
})
test('experimental original sources keep their exclusion after preparation',async()=>{
  const [fixture]=await routeFixtures([{id:'mixed',source:'search synth\nnoise(1, seed: 2).write(o0)',effects:[]}],authority)
  assert.equal(fixture.qualification.status,'excluded-experimental')
  assert.deepEqual(fixture.qualification.features,['lang.mixedArguments'])
})
test('a lexical defect remains a refusal candidate',async()=>{
  const [fixture]=await routeFixtures([{id:'invalid',source:'search synth\n@',effects:[]}],authority)
  assert.equal(fixture.qualification.status,'stable')
  assert.equal(fixture.qualification.original.source,'search synth\n@')
})
