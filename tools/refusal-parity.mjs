import {execFileSync} from 'node:child_process'
import {mkdtempSync,readFileSync,writeFileSync,rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
import {isDeepStrictEqual} from 'node:util'
import {exportReference} from './export-reference.mjs'
import {refusalCases} from './refusal-cases.mjs'

function referenceOutcome(row){
  return row.status==='compiled'?{status:'compiled'}:{status:'refused',stage:row.refusal.stage,
    codes:(row.refusal.diagnostics??row.refusal.errors??[]).map(d=>d.code)}
}
function nativeOutcome(row){
  return row.status==='compiled'?{status:'compiled'}:{status:'refused',stage:row.stage,
    codes:(row.diagnostics??row.errors??[]).map(d=>d.code)}
}
export async function verifyRefusalParity({cases,projectRoot,output,referenceRoot=process.env.NM_REFERENCE_ROOT}){
  if(!cases.length)return {pixels:[],checks:[]}
  const manifest={version:1,cases:cases.map((fixture,index)=>({id:'refusal-'+index,source:fixture.source,
    effects:fixture.effects,qualification:fixture.qualification}))}
  const reference=await exportReference({projectRoot,referenceRoot,manifest})
  const directory=mkdtempSync(join(tmpdir(),'nm-love-refusal-'))
  try{
    const input=join(directory,'input.json'),target=join(directory,'native.json')
    writeFileSync(input,JSON.stringify(cases.map(f=>({source:f.source,edition:f.qualification.edition,probeStates:reference.functionProbeStates}))))
    execFileSync(process.env.LOVE_BIN||'love',['tests/compiler'],{cwd:projectRoot,
      env:{...process.env,NM_GRAPH_INPUT:input,NM_GRAPH_OUTPUT:target},stdio:'inherit'})
    const native=JSON.parse(readFileSync(target,'utf8'))
    if(native.length!==cases.length)throw Error('Refusal runner omitted a case')
    const checks=[],pixels=[],evidence=[]
    let errors=0
    for(let i=0;i<cases.length;i++){
      const fixture=cases[i],q=fixture.qualification,spec=refusalCases.get(q.refusalContract)
      const expected=referenceOutcome(reference.cases[i]),actual=nativeOutcome(native[i])
      const migration=q.originalMigration??q.migration
      const migrationMatches=isDeepStrictEqual(migration.report.map(item=>item.kind),spec.kinds)&&isDeepStrictEqual(migration.revision,spec.revision)
      const expectedMatches=q.status==='legacy-original'||isDeepStrictEqual(expected,{status:'refused',stage:spec.stage,codes:spec.codes})
      const matches=isDeepStrictEqual(expected,actual)&&migrationMatches&&expectedMatches
      if(!matches){errors++;console.error('REFUSAL-MISMATCH '+JSON.stringify({id:fixture.id,expected,actual,migrationMatches,expectedMatches}))}
      evidence.push({id:fixture.id,lane:q.status==='legacy-original'?'legacy-original':'2.x',qualification:q,expected,actual,matches})
      if(q.status==='legacy-original'&&expected.status==='compiled')pixels.push({...fixture,qualification:{...q,status:'stable'}})
      else checks.push({id:fixture.id,bucket:'refusal-check',lane:q.status==='legacy-original'?'legacy-original':'2.x',stage:expected.stage,codes:expected.codes,matches})
    }
    writeFileSync(join(output,'refusal-parity.json'),JSON.stringify({reference:reference.authority,evidence,errors},null,2)+'\n')
    console.log('REFUSAL-PARITY '+JSON.stringify({cases:cases.length,checks:checks.length,legacyPixels:pixels.length,errors}))
    if(errors)throw Error('Refusal parity did not match the pinned contract')
    return {pixels,checks}
  }finally{rmSync(directory,{recursive:true,force:true})}
}
