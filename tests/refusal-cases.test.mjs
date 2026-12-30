import test from 'node:test'
import assert from 'node:assert/strict'
import {createHash} from 'node:crypto'
import {mkdirSync,mkdtempSync,readFileSync,rmSync,writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join,resolve} from 'node:path'
import {refusalCases,refusalSpec,legacyOriginalCases} from '../tools/refusal-cases.mjs'
import {legacyPin,legacyPins,routeFixtures} from '../tools/fixture-route.mjs'
import {resolveReference} from '../tools/reference.mjs'
const projectRoot=resolve(import.meta.dirname,'..')
// Resolved per test: a missing authority fails the routing tests it feeds instead of
// aborting the whole file at import time and hiding the recorded-source checks.
const resolveAuthority=()=>resolveReference({projectRoot,referenceRoot:process.env.NM_REFERENCE_ROOT})
for(const spec of refusalCases.values())test(`recorded refusal source: ${spec.id}`,()=>{
  const path=spec.id==='programs-solid'?'programs/solid.dsl':'coverage/'+spec.id.slice('coverage-'.length)+'.dsl'
  assert.equal(readFileSync(join(projectRoot,'parity',path),'utf8'),spec.source)
  assert.equal(refusalSpec(spec.id,spec.source),spec)
  assert.throws(()=>refusalSpec(spec.id,spec.source+'\n'),/source changed/)
})
test('legacy routing preserves every original byte and adds only its edition header',async t=>{
  const authority=await resolveAuthority()
  t.diagnostic(`authority ${authority.sourceIdentity.revision}`)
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
  const authority=await resolveAuthority()
  const source=refusalCases.get('coverage-classicNoisedeck_cellNoise__texInfluence_add').source
  const [fixture]=await routeFixtures([{id:'new-unrecorded',source,effects:[]}],authority)
  assert.equal(fixture.qualification.migration.report[0].kind,'failed')
  assert.equal(fixture.qualification.status,'stable')
})
test('the recorded cell-noise matrix covers every documented texInfluence mode',()=>{
  const modes=[...refusalCases.keys()].filter(id=>id.startsWith('coverage-classicNoisedeck_cellNoise__texInfluence_'))
    .map(id=>id.split('__texInfluence_')[1])
  assert.deepEqual(modes,['add','divide','max','min','mod','multiply','subtract'])
})
test('recorded refusal lookups reject byte-level drift and unknown ids',()=>{
  const spec=refusalCases.get('programs-solid')
  assert.equal(refusalSpec('programs-solid',spec.source).id,'programs-solid')
  assert.equal(refusalSpec('not-recorded',spec.source),undefined)
  for(const drift of [spec.source.replaceAll('\n','\r\n'),spec.source.replace('solid','solid '),spec.source.slice(1)])
    assert.throws(()=>refusalSpec('programs-solid',drift),/source changed/)
})
test('legacy pins resolve documented aliases and reject unknown editions',()=>{
  assert.equal(Object.isFrozen(legacyPins),true)
  assert.deepEqual(legacyPin('1'),{version:'1.5.48',revision:'8fe30fe6729f520fbb06951d0df7c2b86c2583c2'})
  assert.deepEqual(legacyPin('1.5'),legacyPin('1.5.48'))
  assert.equal(legacyPin('1.0').version,'1.0.359')
  for(const version of ['9','1.5.99','toString','constructor',''])
    assert.throws(()=>legacyPin(version),new RegExp(`No pinned reference for shaders ${version}`))
})
test('legacy originals keep every field, drop attribution and insert one header line',()=>{
  const spec=refusalCases.get('programs-solid')
  const input=[{id:'programs-solid',source:spec.source,effects:[{path:'a'}],attributionTarget:{path:'b'},capture:{frames:2}}]
  const [legacy,...rest]=legacyOriginalCases(input)
  assert.equal(rest.length,0)
  assert.equal(legacy.id,'legacy-original-programs-solid')
  assert.equal(legacy.originalRefusalId,'programs-solid')
  assert.equal(legacy.originalRefusalSource,spec.source)
  assert.ok('attributionTarget' in legacy)
  assert.equal(legacy.attributionTarget,undefined)
  assert.deepEqual(legacy.effects,input[0].effects)
  assert.deepEqual(legacy.capture,{frames:2})
  assert.deepEqual(legacy.source.split('\n'),[spec.source.split('\n')[0],'shaders 1',...spec.source.split('\n').slice(1)])
  assert.deepEqual(input,[{id:'programs-solid',source:spec.source,effects:[{path:'a'}],attributionTarget:{path:'b'},capture:{frames:2}}])
})
test('legacy expansion keeps recording order, skips unrecorded ids and rejects drifted bytes',()=>{
  const ids=[...refusalCases.keys()]
  assert.deepEqual(legacyOriginalCases([{id:'unrecorded',source:'search synth\nnoise(1).write(o0)\n'}]),[])
  assert.deepEqual(legacyOriginalCases([]),[])
  const expanded=legacyOriginalCases(ids.map(id=>({id,source:refusalCases.get(id).source,effects:[]})))
  assert.equal(expanded.length,refusalCases.size)
  assert.deepEqual(expanded.map(item=>item.originalRefusalId),ids)
  for(const legacy of expanded)assert.equal(legacy.source.split('\n')[1],'shaders 1')
  const solid=refusalCases.get('programs-solid')
  assert.throws(()=>legacyOriginalCases([{id:'programs-solid',source:solid.source.replaceAll('\n','\r\n')}]),/source changed/)
})

const LEXER=`export function lex(source){
  if(source.includes('LEXFAIL'))throw Error('lexical failure')
  const pattern=/"[^"\\n]*"|\\/\\/[^\\n]*|[A-Za-z_][A-Za-z_0-9]*|[0-9]+(?:\\.[0-9]+)?|[()\\[\\]{},:]/g
  const types={'(':'LPAREN',')':'RPAREN','[':'LBRACKET',']':'RBRACKET','{':'LBRACE','}':'RBRACE',',':'COMMA',':':'COLON'}
  const tokens=[]
  source.split(/\\r?\\n/).forEach((line,index)=>{
    for(const match of line.matchAll(pattern)){
      const lexeme=match[0]
      const type=lexeme.startsWith('//')?'COMMENT':lexeme.startsWith('"')?'STRING':types[lexeme]??(/^[0-9]/.test(lexeme)?'NUMBER':'IDENT')
      tokens.push({type,lexeme,line:index+1,col:match.index+1})
    }
  })
  return tokens
}`
const MIGRATION=`export function migrate(source){
  if(source.includes('MIGFAIL'))throw Object.assign(Error('unsupported directive'),{diagnostic:{code:'M001',line:1}})
  if(/^shaders [0-9.]+$/m.test(source))return {source,report:[],changed:false}
  const split=source.indexOf('\\n')+1
  return {source:source.slice(0,split)+'shaders 1\\n'+source.slice(split),report:[{kind:'pragma'}],changed:true}
}`
function fakeAuthority(t){
  const root=mkdtempSync(join(tmpdir(),'nm-refusal-authority-'))
  t.after(()=>rmSync(root,{recursive:true,force:true}))
  mkdirSync(join(root,'shaders/src/lang'),{recursive:true});mkdirSync(join(root,'shaders/effects'),{recursive:true})
  writeFileSync(join(root,'package.json'),'{"type":"module"}')
  writeFileSync(join(root,'shaders/src/lang/lexer.js'),LEXER)
  writeFileSync(join(root,'shaders/src/lang/migration.js'),MIGRATION)
  writeFileSync(join(root,'shaders/effects/manifest.json'),JSON.stringify({'effects/noise':{func:'noise'},'effects/caustic':{}}))
  return {root,sourceIdentity:{revision:'test-authority'}}
}
test('a failed migration keeps the bytes, leaves the edition unpinned and unions catalog effects',async t=>{
  const source='search synth\nnoise(seed: 1).write(o0)\ncaustic(seed: 1).write(o1)\nMIGFAIL\n'
  const cases=[{id:'kept',source,effects:['effects/noise']}]
  const [fixture]=await routeFixtures(cases,fakeAuthority(t))
  assert.deepEqual(fixture.qualification.migration.error,{name:'Error',message:'unsupported directive',diagnostic:{code:'M001',line:1}})
  assert.equal(fixture.source,source)
  assert.equal(fixture.qualification.status,'stable')
  assert.equal(fixture.qualification.edition,null)
  assert.equal(fixture.qualification.original.sha256,createHash('sha256').update(source).digest('hex'))
  // declared effects are kept, noise() is deduplicated and caustic is discovered from its id segment
  assert.deepEqual(fixture.effects,['effects/noise','effects/caustic'])
})
test('a migrated pragma pins the edition and suppresses the catalog union',async t=>{
  const [fixture]=await routeFixtures([{id:'pinned',source:'search synth\nnoise(seed: 1).write(o0)\n',effects:[]}],fakeAuthority(t))
  assert.deepEqual(fixture.qualification.edition,{version:'1.5.48',revision:legacyPins['1.5.48']})
  assert.deepEqual(fixture.effects,[])
  assert.deepEqual(fixture.qualification.migration.report,[{kind:'pragma'}])
})
test('experimental features outrank both the recorded contract and the legacy route',async t=>{
  const spec=refusalCases.get('coverage-classicNoisedeck_cellNoise__texInfluence_add')
  const authority=fakeAuthority(t)
  const [recorded]=await routeFixtures([{id:spec.id,source:spec.source,effects:[]}],authority)
  assert.equal(recorded.qualification.status,'expected-refusal')
  assert.equal(recorded.qualification.refusalContract,spec.id)
  const [legacy]=await routeFixtures([{id:'legacy-original-mixed',source:'search classicNoisedeck\nshaders 1\ncellNoise(texInfluence: add, 1).write(o0)\n',
    effects:[],originalRefusalId:spec.id,originalRefusalSource:spec.source}],authority)
  assert.equal(legacy.qualification.status,'excluded-experimental')
  assert.deepEqual(legacy.qualification.features,['lang.mixedArguments'])
  assert.equal(legacy.qualification.hostRoute.kind,'legacy-original')
})
test('an unpinned edition aborts routing instead of being graded',async t=>{
  await assert.rejects(routeFixtures([{id:'future',source:'search synth\nshaders 9\nnoise(1).write(o0)\n',effects:[]}],fakeAuthority(t)),
    /No pinned reference for shaders 9/)
})
test('a lexical failure after migration still grades stable without pinning an edition',async t=>{
  const [fixture]=await routeFixtures([{id:'lexfail',source:'search synth\nshaders 1\nLEXFAIL\n',effects:['effects/lex']}],fakeAuthority(t))
  assert.deepEqual(fixture.qualification.features,[])
  assert.equal(fixture.qualification.status,'stable')
  // without tokens the pragma cannot be located, so no edition is pinned and the catalog union applies
  assert.equal(fixture.qualification.edition,null)
  assert.deepEqual(fixture.effects,['effects/lex'])
  assert.equal(fixture.source.split('\n')[1],'shaders 1')
})
