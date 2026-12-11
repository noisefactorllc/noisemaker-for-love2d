import test from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {join,resolve} from 'node:path'
import {refusalCases,refusalSpec,legacyOriginalCases} from '../tools/refusal-cases.mjs'
import {routeFixtures} from '../tools/fixture-route.mjs'
import {resolveReference} from '../tools/reference.mjs'
const projectRoot=resolve(import.meta.dirname,'..')
const authority=await resolveReference({projectRoot,referenceRoot:process.env.NM_REFERENCE_ROOT})
for(const spec of refusalCases.values())test(`recorded refusal source: ${spec.id}`,()=>{
  const path=spec.id==='programs-solid'?'programs/solid.dsl':'coverage/'+spec.id.slice('coverage-'.length)+'.dsl'
  assert.equal(readFileSync(join(projectRoot,'parity',path),'utf8'),spec.source)
  assert.equal(refusalSpec(spec.id,spec.source),spec)
  assert.throws(()=>refusalSpec(spec.id,spec.source+'\n'),/source changed/)
})
test('legacy routing preserves every original byte and adds only its edition header',async()=>{
  const original=[...refusalCases.values()].map(({id,source})=>({id,source,effects:[]}))
  const legacy=legacyOriginalCases(original)
  const routed=await routeFixtures([...original,...legacy],authority)
  for(let i=0;i<original.length;i++){
    assert.equal(routed[i].qualification.status,'expected-refusal')
    const old=routed[i+original.length]
    assert.equal(old.qualification.status,'legacy-original')
    assert.equal(old.qualification.original.source,original[i].source)
    assert.equal(old.source.replace('shaders 1\n',''),original[i].source)
    assert.equal(old.qualification.edition.version,'1.5.48')
    assert.deepEqual(old.qualification.originalMigration.revision,refusalCases.get(original[i].id).revision)
    assert.deepEqual(old.qualification.migration.report.map(item=>item.kind),['pragma'])
  }
})
test('an unrecorded migration failure remains in the pixel gate',async()=>{
  const source=refusalCases.get('coverage-classicNoisedeck_cellNoise__texInfluence_add').source
  const [fixture]=await routeFixtures([{id:'new-unrecorded',source,effects:[]}],authority)
  assert.equal(fixture.qualification.migration.report[0].kind,'failed')
  assert.equal(fixture.qualification.status,'stable')
})
