import {createHash} from 'node:crypto'
import {readFileSync} from 'node:fs'
import {join} from 'node:path'
import {pathToFileURL} from 'node:url'
import {experimentalSource} from './stable-scope.mjs'
import {refusalSpec} from './refusal-cases.mjs'

export const legacyPins = Object.freeze({
  '1.5.48': '8fe30fe6729f520fbb06951d0df7c2b86c2583c2',
  '1.0.359': 'bd38cd7f91caab0914711022da72b24526640a16',
  '1.0.353': '7c1ec2270057f89981b336aebad505fad351bc63',
})
const aliases={'1':'1.5.48','1.5':'1.5.48','1.0':'1.0.359'}
export function legacyPin(version) {
  const edition=aliases[version]??version
  if(!legacyPins[edition])throw Error(`No pinned reference for shaders ${version}`)
  return {version:edition,revision:legacyPins[edition]}
}
const hash=source=>createHash('sha256').update(source).digest('hex')
export async function routeFixtures(cases,authority) {
  const [{lex},{migrate}]=await Promise.all([
    import(pathToFileURL(join(authority.root,'shaders/src/lang/lexer.js'))),
    import(pathToFileURL(join(authority.root,'shaders/src/lang/migration.js'))),
  ])
  const catalog=JSON.parse(readFileSync(join(authority.root,'shaders/effects/manifest.json'),'utf8'))
  return cases.map(fixture=>{
    const original=fixture.originalRefusalSource??fixture.source
    const contract=refusalSpec(fixture.originalRefusalId??fixture.id,original)
    let migration
    try{migration=migrate(fixture.source)}catch(error){
      migration={source:fixture.source,report:[],changed:false,error:{name:error.name,message:error.message,...(error.diagnostic?{diagnostic:error.diagnostic}:{})}}
    }
    const features=[...new Set([...experimentalSource(fixture.source,lex),...experimentalSource(migration.source,lex)])].sort()
    let tokens=[]
    try{tokens=lex(migration.source)}catch{}
    const pragma=tokens.find((t,i)=>t.type==='IDENT'&&t.lexeme==='shaders'&&tokens[i+1]?.type==='NUMBER')
    const version=pragma?migration.source.split(/\r?\n/)[pragma.line-1].slice(pragma.col-1).match(/^shaders\s+([0-9.]+)/)?.[1]:null
    const edition=version?legacyPin(version):null
    const called=new Set(tokens.filter((t,i)=>tokens[i+1]?.type==='LPAREN').map(t=>t.lexeme))
    const effects=edition?fixture.effects:[...new Set([...fixture.effects,...Object.entries(catalog).filter(([id,entry])=>called.has(entry.func??id.split('/')[1])).map(([id])=>id)])]
    const qualification={status:features.length?'excluded-experimental':contract?(fixture.originalRefusalId?'legacy-original':'expected-refusal'):'stable',features,
      authority:authority.sourceIdentity.revision,original:{source:original,sha256:hash(original)},
      migration,edition,...(fixture.supplementalFrom?{supplementalFrom:fixture.supplementalFrom}:{}),
      ...(contract?{refusalContract:contract.id}:{}),
      ...(fixture.originalRefusalId?{hostRoute:{kind:'legacy-original',addedDirective:'shaders 1',source:fixture.source},originalMigration:migrate(original)}:{})}
    return {...fixture,effects,source:migration.source,qualification}
  })
}
