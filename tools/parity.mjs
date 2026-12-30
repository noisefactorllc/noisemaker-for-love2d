#!/usr/bin/env node
import {readFileSync,writeFileSync,readdirSync,mkdirSync,existsSync,statSync} from 'node:fs'
import {join,resolve,relative} from 'node:path'
import {execFileSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {pathToFileURL} from 'node:url'
import {renderReference} from './render-reference.mjs'
import {gradePixels} from './grade.mjs'
import {resolveReference} from './reference.mjs'
import {authoredAttributionTarget,rgbContrast,effectEvidenceKind} from './attribution.mjs'
import {parseParityArguments,selectParityCases} from './parity-args.mjs'
import {boundaryCases} from './boundary.mjs'
import {authoredReplay} from './authored-replay.mjs'
import {isReviewed,reviewNearCase,validateNearPolicies} from './near-policy.mjs'
import {routeFixtures} from './fixture-route.mjs'
import {legacyOriginalCases} from './refusal-cases.mjs'
import {verifyRefusalParity} from './refusal-parity.mjs'
const root=resolve(import.meta.dirname,'..')
// Argument handling comes first: a bad option value stops the run before it reads the catalog or
// resolves the pinned authority, which needs the network. An unknown case ID can only be refused
// after the case list exists, and that case list comes from the authority.
const {tier,limit,out,ids}=parseParityArguments(process.argv.slice(2))
const definitions=JSON.parse(readFileSync(join(root,'noisemaker/catalog/definitions.json')))
const authority=await resolveReference()
// Reviewed per-case NEAR policies: each binds the case, the pinned authority, the capture
// protocol, a reviewed pair of reference and candidate bytes (or one of its listed `pairs`),
// and the measured bound. A near case passes only when its policy matches; any other near case
// fails the run (tools/near-policy.mjs).
const nearPolicies=validateNearPolicies(JSON.parse(readFileSync(join(root,'parity/near-policy.json'),'utf8')))
const effects=Object.keys(JSON.parse(readFileSync(join(authority.root,'shaders/effects/manifest.json'))))
if(effects.length!==Object.keys(definitions).length||effects.some(id=>!definitions[id]))throw Error('Candidate catalog differs from locked authority')
execFileSync(process.execPath,['tools/import-corpus.mjs','--check'],{cwd:root,stdio:'inherit'})
const output=resolve(out??join(root,'parity/out',new Date().toISOString().replaceAll(':','-')))
mkdirSync(output,{recursive:true});mkdirSync(join(output,'inputs'),{recursive:true})
const sha256=bytes=>createHash('sha256').update(bytes).digest('hex')
const sourceEffects=source=>effects.filter(id=>new RegExp('\\b'+definitions[id].func+'\\s*\\(').test(source))
const capture={backend:'webgl2',width:257,height:129,time:.25,deltaTime:0,frame:0,frames:8,seed:1,seedPolicy:'authored',reset:true,inputs:[]}
const {parseOBJ}=await import(pathToFileURL(join(authority.root,'shaders/src/runtime/obj-parser.js')).href)
const {MidiState}=await import(pathToFileURL(join(authority.root,'shaders/src/runtime/external-input.js')).href)
// Locked mesh files packed into the position, normal and UV textures that meshLoader reads.
const meshInputs=(meshes,id,where)=>{
 const inputs=[]
 for(const [index,mesh] of (meshes||[]).entries()){
  if(!/^share\/meshes\/[A-Za-z0-9_.-]+\.obj$/.test(mesh.path))throw Error(`${where}: invalid locked mesh path`)
  const bytes=readFileSync(join(authority.root,mesh.path))
  const parsed=parseOBJ(bytes.toString('utf8'))
  const packed=parsed.toPackedTextures(256,256)
  if(!packed.vertexCount)throw Error(`${where}: empty mesh`)
  for(const [component,data] of [['positions',packed.positionData],['normals',packed.normalData],['uvs',packed.uvData]]){
   const binary=Buffer.from(data.buffer,data.byteOffset,data.byteLength)
   const asset=`inputs/${id}-mesh${index}-${component}.f32`
   writeFileSync(join(output,asset),binary)
   inputs.push({kind:'mesh',mesh:mesh.mesh,component,binding:`global_${mesh.mesh}_${component}`,sourcePath:mesh.path,sourceSha256:sha256(bytes),vertexCount:packed.vertexCount,asset,assetRoot:'capture',width:256,height:256,format:'rgba32f',sha256:sha256(binary),origin:'bottom-left'})
  }
 }
 return inputs
}
// The synth/media coverage cases bind an asymmetric 97x61 image, so each flip and position mode
// shows structure: red runs left to right, green top to bottom, and a blue block marks the
// top-left corner.
const mediaInput=(()=>{
 const width=97,height=61,rgba=Buffer.alloc(width*height*4)
 for(let y=0;y<height;y++)for(let x=0;x<width;x++){
  const at=(y*width+x)*4
  rgba[at]=Math.round(255*x/(width-1));rgba[at+1]=Math.round(255*y/(height-1));rgba[at+2]=x<24&&y<15?255:48;rgba[at+3]=255
 }
 const asset='inputs/coverage-synth_media.rgba'
 writeFileSync(join(output,asset),rgba)
 return {binding:'imageTex',asset,assetRoot:'capture',width,height,sha256:sha256(rgba),origin:'top-left',format:'rgba8'}
})()
// The coverage meshLoader programs load mesh0; they take the cube that the authored
// render/meshRender case loads. meshRender's wireframe mode draws only where the interpolated
// normal changes by at least 0.1 per pixel, which the cube's flat faces never do, so the
// wireframe variant loads the locked torus.
const coverageMeshes=JSON.parse(readFileSync(join(root,'parity/upstream/render_meshRender.json'))).meshInputs
const wireframeMeshes=[{mesh:'mesh0',path:'share/meshes/torus.obj'}]
let cases=[]
// The boundary family is generated from the locked catalog (tools/boundary.mjs): one min and one
// max case for each bounded numeric parameter, on the effect's coverage default program.
const familyEntries=family=>family==='boundary'
 ?boundaryCases(root,definitions).map(item=>({file:item.id.slice('boundary-'.length)+'.dsl',source:item.source,path:'tools/boundary.mjs',attributionTarget:item.effect}))
 :readdirSync(join(root,'parity',family)).filter(x=>x.endsWith('.dsl')).sort().map(file=>{const path=join(root,'parity',family,file);return {file,path:relative(root,path),source:readFileSync(path,'utf8')}})
for(const family of tier==='defaults'?['coverage']:tier==='all'?['programs','coverage','portable','curated','timed','boundary']:[tier]){
 if(family==='upstream'||family==='supplemental')continue
 for(const entry of familyEntries(family)){
  const {file,source}=entry
  if(tier==='defaults'&&!effects.some(id=>file===id.replace('/','_')+'.dsl'))continue
  const path=join(root,entry.path),id=family+'-'+file.slice(0,-4)
  const fixture={id,source,effects:sourceEffects(source),path:entry.path,capture:{...capture}}
  if(family==='coverage')fixture.attributionTarget=effects.find(effect=>{
   const prefix=effect.replace('/','_')
   return file===prefix+'.dsl'||file.startsWith(prefix+'__')
  })
  if(family==='boundary')fixture.attributionTarget=entry.attributionTarget
  if(family==='timed'){fixture.capture.frames=30;fixture.capture.deltaTime=1/60;fixture.capture.time=0;fixture.capture.advanceTime=true}
  const portable=path.endsWith('.dsl')&&path.replace(/\.dsl$/,'.portable.json');if(portable&&existsSync(portable)){
   fixture.portable=JSON.parse(readFileSync(portable));fixture.portable.shaders={}
   for(const pass of fixture.portable.passes){const shader=fixture.portable.func==='rings'?'rings':fixture.portable.func+'-'+pass.program;fixture.portable.shaders[pass.program]={glsl:readFileSync(join(root,'noisemaker/shaders/portable',shader+'.glsl'),'utf8')}}
  }
  const bindings=fixture.effects.map(id=>definitions[id].externalTexture).filter(Boolean)
  const coverageBased=family==='coverage'||family==='boundary'
  fixture.capture.inputs=[...new Set(bindings)].map(binding=>coverageBased&&fixture.attributionTarget==='synth/media'&&binding==='imageTex'?{...mediaInput}:
   ({binding,asset:'parity/inputs/marker.rgba',width:17,height:13,sha256:createHash('sha256').update(readFileSync(join(root,'parity/inputs/marker.rgba'))).digest('hex'),origin:'top-left',format:'rgba8'}))
  if(coverageBased&&['render/meshLoader','render/meshRender'].includes(fixture.attributionTarget)&&/\bmeshLoader\(\s*\)/.test(source))
   fixture.capture.inputs.push(...meshInputs(/__wireframe_wireframe\.dsl$/.test(file)?wireframeMeshes:coverageMeshes,id,file))
  if(family==='timed'){for(const frames of [1,2,4,10,30])cases.push({...fixture,id:fixture.id+'-frame'+frames,capture:{...fixture.capture,frames}})}else cases.push(fixture)
 }
}
if(tier==='upstream'||tier==='all'||tier==='supplemental'){
 const appendAuthored=(authored,file,id,source=authored.dsl,target=authoredAttributionTarget(file,authored.effects,effects),declaredEffects=authored.effects)=>{
  const replay=authoredReplay(authored,MidiState)
  const inputs=[]
  for(const [index,texture] of (authored.textureInputs||[]).entries()){
   const bytes=Buffer.from(texture.data)
   if(bytes.length!==texture.width*texture.height*4)throw Error(`${file}: texture input has wrong byte count`)
   // Upstream's attestation uploads authored texture inputs through a Canvas2D, whose
   // premultiplied storage keeps no colour in a fully transparent texel. Both runners get
   // those texels; the reference canvas holds the same bytes either way.
   for(let i=0;i<bytes.length;i+=4)if(bytes[i+3]===0)bytes[i]=bytes[i+1]=bytes[i+2]=0
   const asset=`inputs/${id}-texture${index}.rgba`
   writeFileSync(join(output,asset),bytes)
   inputs.push({kind:'texture',effect:texture.effect,uniform:texture.uniform,binding:texture.uniform,asset,assetRoot:'capture',width:texture.width,height:texture.height,format:'rgba8',sha256:sha256(bytes),origin:'bottom-left',flipY:false,...(texture.afterFrame===undefined?{}:{afterFrame:texture.afterFrame})})
  }
  inputs.push(...meshInputs(authored.meshInputs,id,file))
  // An authored tiles plan renders the resolution as a grid of tiles (upstream setTileRegion).
  let tiles
  if(authored.tiles!==undefined){
   const [width,height]=authored.resolution,[tileWidth,tileHeight]=authored.tiles.size||[],renderScale=authored.tiles.renderScale??1
   if(![tileWidth,tileHeight].every(Number.isInteger)||tileWidth<1||tileHeight<1||width%tileWidth||height%tileHeight||(width/tileWidth)*(height/tileHeight)<2||!(renderScale>0))
    throw Error(`${file}: invalid tiles plan`)
   tiles={size:[tileWidth,tileHeight],renderScale}
  }
  const fixture={id,source,effects:declaredEffects,attributionTarget:target||undefined,authored:{schemaVersion:authored.schemaVersion,sourcePath:'parity/upstream/'+file,surface:authored.surface,settleMs:authored.settleMs||0,epsilon:authored.epsilon,requireColorVariation:authored.requireColorVariation===true,textureInputs:(authored.textureInputs||[]).length,meshInputs:(authored.meshInputs||[]).length,tiles:authored.tiles},capture:{...capture,width:authored.resolution[0],height:authored.resolution[1],frames:replay?.schedule.length||authored.frames||8,surface:authored.surface||'o0',settleMs:authored.settleMs||0,requireColorVariation:authored.requireColorVariation===true,inputs,...(replay||{}),...(tiles?{tiles}:{})}}
  cases.push(fixture)
  return fixture
 }
 if(tier==='upstream'||tier==='all')for(const file of readdirSync(join(root,'parity/upstream')).filter(x=>x.endsWith('.json')).sort()){
  const authored=JSON.parse(readFileSync(join(root,'parity/upstream',file)))
  const id='upstream-'+file.slice(0,-5),fixture=appendAuthored(authored,file,id)
  if(fixture.capture.timeline){
   fixture.causalControl=id+'-control'
   appendAuthored({...authored,requireColorVariation:false},file,fixture.causalControl,authored.control,null)
  }
 }
 if(tier==='supplemental'||tier==='all'){
  const file='render_meshRender.json',authored=JSON.parse(readFileSync(join(root,'parity/upstream',file)))
  appendAuthored(authored,file,'supplemental-render_meshLoader-preview','search render\nmeshLoader().write(o0)\nrender(o0)','render/meshLoader',['render/meshLoader'])
  cases.at(-1).capture.width=31;cases.at(-1).capture.height=13
  const width=64,height=64,rgba=Buffer.alloc(width*height*4)
  const glyphs=[['10001','10001','10001','11111','10001','10001','10001'],['11111','00100','00100','00100','00100','00100','11111']]
  for(let letter=0;letter<glyphs.length;letter++)for(let row=0;row<7;row++)for(let column=0;column<5;column++){
   if(glyphs[letter][row][column]!=='1')continue
   for(let dy=0;dy<5;dy++)for(let dx=0;dx<5;dx++){
    const x=3+letter*32+column*5+dx,y=14+row*5+dy,at=(y*width+x)*4
    rgba[at]=255;rgba[at+1]=255;rgba[at+2]=255;rgba[at+3]=255
   }
  }
  const id='supplemental-filter_text-glyph',asset='inputs/'+id+'.rgba'
  writeFileSync(join(output,asset),rgba)
  cases.push({id,source:'search synth, filter\ntestPattern(pattern: colorBars).text(matteColor: #000000, matteOpacity: 0).write(o0)\nrender(o0)',effects:['synth/testPattern','filter/text'],attributionTarget:'filter/text',
   authored:{schemaVersion:1,sourcePath:'shaders/effects/filter/text/definition.js',textureInputs:1,meshInputs:0,requireColorVariation:true},
   capture:{...capture,width,height,surface:'o0',requireColorVariation:true,inputs:[{kind:'texture',effect:'filter/text',uniform:'textTex',binding:'textTex',asset,assetRoot:'capture',width,height,format:'rgba8',sha256:sha256(rgba),origin:'bottom-left',flipY:false}]}})
  const activeFrames={...capture,time:0,deltaTime:1/60,frames:12,advanceTime:true}
  cases.push({id:'supplemental-filter_motionBlur-active',
   source:'search synth, filter\nnoise(seed: 1, speed: 40, scaleX: 50, scaleY: 50).motionBlur(amount: 80).write(o0)\nrender(o0)\n',
   effects:['synth/noise','filter/motionBlur'],attributionTarget:'filter/motionBlur',capture:{...activeFrames}})
  cases.push({id:'supplemental-filter_temporalAberration-active',
   source:readFileSync(join(root,'parity/coverage/filter_temporalAberration.dsl'),'utf8'),
   effects:['synth/noise','filter/temporalAberration'],attributionTarget:'filter/temporalAberration',capture:{...activeFrames}})
  const loopSource='search synth, filter, render\nnoise(seed: 1, speed: 40, scaleX: 50, scaleY: 50).loopBegin(alpha: 100).blur().loopEnd().write(o0)\nrender(o0)\n'
  cases.push({id:'supplemental-render_loopEnd-active',source:loopSource,
   effects:['synth/noise','render/loopBegin','filter/blur','render/loopEnd'],attributionTarget:'render/loopEnd',
   causalControl:'supplemental-render_loopEnd-control',capture:{...activeFrames}})
  cases.push({id:'supplemental-render_loopEnd-control',source:loopSource.replace('.loopEnd()',''),
   effects:['synth/noise','render/loopBegin','filter/blur'],capture:{...activeFrames}})
  const midi={clockCount:24,notes:[{channel:1,key:60,velocity:127},{channel:1,key:64,velocity:96},{channel:9,key:72,velocity:110}]}
  cases.push({id:'supplemental-synth_roll-midi',
   source:readFileSync(join(root,'parity/coverage/synth_roll.dsl'),'utf8'),effects:['synth/roll'],attributionTarget:'synth/roll',
   capture:{...capture,time:.25,deltaTime:1/60,frames:8,advanceTime:true,midi}})
  const physicalSource=readFileSync(join(root,'parity/coverage/points_physical.dsl'),'utf8')
  if(!physicalSource.includes('.physical()'))throw Error('Physical coverage source no longer has the default physics step')
  const forcedPhysical=physicalSource.replace('.physical()',
   '.physical(gravity: 2, wind: 2, energy: 2, drag: 0, deviation: 0, wander: 0)')
  cases.push({id:'supplemental-points_physical-forced',source:forcedPhysical,
   effects:sourceEffects(forcedPhysical),attributionTarget:'points/physical',capture:{...capture}})
  const squareSource='search synth, render\nnoise(seed: 1, scaleX: 50, scaleY: 50).pointsEmit(stateSize: 64).pointsBillboardRender(shapeMode: square, pointSize: 6, density: 100, intensity: 100, inputIntensity: 0).write(o0)\nrender(o0)\n'
  cases.push({id:'supplemental-render_pointsBillboardRender-square',source:squareSource,
   effects:sourceEffects(squareSource),attributionTarget:'render/pointsBillboardRender',capture:{...capture}})
  const heightGridSource=readFileSync(join(root,'parity/coverage/points_heightGrid.dsl'),'utf8')
  cases.push({id:'supplemental-points_heightGrid-first-state',source:heightGridSource,
   effects:sourceEffects(heightGridSource),attributionTarget:'points/heightGrid',
   capture:{...capture,frames:1}})
  const authoredViewCases=cases.filter(fixture=>fixture.attributionTarget&&fixture.id==='upstream-'+fixture.attributionTarget.replace('/','_'))
  for(const fixture of await routeFixtures(authoredViewCases,authority)){
   if(!fixture.qualification.features.includes('scene'))continue
   const effect=fixture.attributionTarget
   const authoredPath=fixture.authored.sourcePath
   const authoredBytes=readFileSync(join(root,authoredPath))
   const authored=JSON.parse(authoredBytes)
   if((fixture.source.match(/^camera\([^\n]*\)\r?$/gm)||[]).length!==1)throw Error('Default-view witness requires one separate camera statement')
   let source=fixture.source.replace(/^camera\([^\n]*\)\r?\n/m,'')
   if(effect==='points/heightGrid')source=source.replace('gridScale: 80, heightScale: 25','gridScale: 80, heightScale: 25, heightOffset: -12.5')
    .replace(/\.pointsBillboardRender\([^\n]*\)\.write/,
     '.pointsRender(density: 100, intensity: 100, inputIntensity: 0, viewMode: perspective, rotation: vec3(30, 0, 0), zoom: 1).write')
   if(effect==='render/pointsBillboardRender')source=squareSource.replace('search synth, render\n','search synth, render\nmigration 9\n')
   const id='supplemental-default-view-'+effect.replace('/','_')
   cases.push({...fixture,id,source,authored:undefined,qualification:undefined,
    supplementalFrom:{path:authoredPath,sha256:sha256(authoredBytes),source:authored.dsl,migration:fixture.qualification.migration,
     changes:effect==='points/heightGrid'?['removed camera statement','centered height offset and used pointsRender at the default camera']:
      effect==='render/pointsBillboardRender'?['used the default-camera square-emitter witness']:['removed camera statement'],
     ...(effect==='render/pointsBillboardRender'?{replacementBase:squareSource}:{})},
    capture:{...fixture.capture}})
  }
 }
}
cases.push(...legacyOriginalCases(cases))
cases=selectParityCases(cases,ids)
const routed=await routeFixtures(cases,authority)
writeFileSync(join(output,'qualification.json'),JSON.stringify(routed.map(({id,qualification})=>({id,...qualification})),null,2)+'\n')
const excluded=routed.filter(fixture=>fixture.qualification.status==='excluded-experimental')
const refusal=await verifyRefusalParity({cases:routed.filter(f=>['expected-refusal','legacy-original'].includes(f.qualification.status)),projectRoot:root,output})
cases=[...routed.filter(fixture=>fixture.qualification.status==='stable'),...refusal.pixels]
const expected=cases.length;cases=cases.slice(0,limit)
mkdirSync(join(output,'reference'));mkdirSync(join(output,'candidate'))
const nativeCapabilitiesPath=join(output,'native-capabilities.json')
execFileSync(process.env.LOVE_BIN||'love',['parity/runner'],{cwd:root,env:{...process.env,NM_PARITY_CAPS_OUTPUT:nativeCapabilitiesPath},stdio:'inherit'})
const {maxTextureSize:nativeMaxTextureSize}=JSON.parse(readFileSync(nativeCapabilitiesPath,'utf8'))
if(!Number.isSafeInteger(nativeMaxTextureSize)||nativeMaxTextureSize<1)throw Error('Invalid native texture limit probe')
let sourceFiles={}
function hashTree(directory){for(const entry of readdirSync(directory,{withFileTypes:true})){const path=join(directory,entry.name);if(entry.isDirectory())hashTree(path);else if(entry.isFile())sourceFiles[relative(root,path)]=createHash('sha256').update(readFileSync(path)).digest('hex')}}
for(const directory of ['noisemaker','tools','parity/runner'])hashTree(join(root,directory))
writeFileSync(join(output,'candidate-source.json'),JSON.stringify(sourceFiles,null,2)+'\n')
const reference=await renderReference({cases,output:join(output,'reference'),nativeMaxTextureSize,onProgress:r=>console.error('reference '+r.id+': '+r.status+(r.message?' '+r.message:''))})
const capabilities=reference.capabilities
if(capabilities.nativeMaxTextureSize!==nativeMaxTextureSize||
   capabilities.commonMaxTextureSize!==Math.min(capabilities.browserMaxTextureSize,nativeMaxTextureSize))throw Error('Invalid common texture limit negotiation')
for(const fixture of cases)fixture.volumeSizeChanges=reference.cases.find(item=>item.id===fixture.id)?.volumeSizeChanges??null
writeFileSync(join(output,'cases.json'),JSON.stringify({version:1,capabilities,cases},null,2)+'\n')
execFileSync(process.env.LOVE_BIN||'love',['parity/runner'],{cwd:root,env:{...process.env,NM_PARITY_INPUT:join(output,'cases.json'),NM_PARITY_OUTPUT:join(output,'candidate')},stdio:'inherit'})
const candidate=JSON.parse(readFileSync(join(output,'candidate/candidate.json')))
if(candidate.capabilities?.nativeMaxTextureSize!==nativeMaxTextureSize||
   candidate.capabilities?.commonMaxTextureSize!==capabilities.commonMaxTextureSize)throw Error('Native runner did not honor negotiated texture limit')
const results=[...excluded.map(fixture=>({id:fixture.id,bucket:'excluded-experimental',features:fixture.qualification.features})),...refusal.checks],evidenced=new Set()
const summary={total:expected+excluded.length+refusal.checks.length,expected,executed:cases.length,refusalChecks:refusal.checks.length,excludedExperimental:excluded.length,exact:0,strict:0,near:0,defer:0,skip:0,fail:0,missing:expected-cases.length,uninformative:0,effects:effects.length,effects_evidenced:0}
const consumedKeys=items=>(Array.isArray(items)?items:Object.values(items||{})).flatMap(item=>item.kind==='mesh'&&item.components?item.components.map(part=>part.binding+':'+part.sha256):[item.binding+':'+item.sha256]).sort()
const volumeChangeTuples=changes=>(changes||[]).map(change=>[change.passIndex,change.key,change.requested,change.effective])
const midiMessages=messages=>(messages||[]).map(({afterFrame,data})=>({afterFrame,data}))
for(const fixture of cases){
 const oracle=reference.cases.find(x=>x.id===fixture.id),actual=candidate.cases.find(x=>x.id===fixture.id)
 const expectedInputs=consumedKeys(fixture.capture.inputs)
 let result
 if(!oracle||!actual)result={bucket:'missing',reason:'runner omitted case'}
 else if(oracle.status!=='rendered'||actual.status!=='rendered')result={bucket:'fail',reason:'render failed',reference:oracle,candidate:actual}
 else if(oracle.width!==actual.width||oracle.height!==actual.height)result={bucket:'fail',reason:'dimensions differ'}
 else if(fixture.capture.surface&&(oracle.captureSurface!==fixture.capture.surface||actual.captureSurface!==fixture.capture.surface))result={bucket:'fail',reason:'authored surface was not captured'}
 else if(fixture.capture.settleMs&&(!oracle.settled||!actual.settled))result={bucket:'fail',reason:'authored settling requirement failed'}
 else if(JSON.stringify(midiMessages(fixture.capture.midiMessages))!==JSON.stringify(oracle.consumedMidiMessages||[])||
         JSON.stringify(midiMessages(fixture.capture.midiMessages))!==JSON.stringify(actual.consumedMidiMessages||[]))
  result={bucket:'fail',reason:'scheduled MIDI messages were not consumed',reference:oracle.consumedMidiMessages,candidate:actual.consumedMidiMessages}
 else if(JSON.stringify(fixture.capture.midi||null)!==JSON.stringify(oracle.midiSnapshot||null)||
         JSON.stringify(fixture.capture.midi||null)!==JSON.stringify(actual.midiSnapshot||null))
  result={bucket:'fail',reason:'captured MIDI state differs',expected:fixture.capture.midi||null,reference:oracle.midiSnapshot||null,candidate:actual.midiSnapshot||null}
 else if(JSON.stringify(volumeChangeTuples(oracle.volumeSizeChanges))!==JSON.stringify(volumeChangeTuples(actual.volumeSizeChanges)))result={bucket:'fail',reason:'volume size capability clamp differs',referenceChanges:oracle.volumeSizeChanges,candidateChanges:actual.volumeSizeChanges}
 else if(JSON.stringify(expectedInputs)!==JSON.stringify(consumedKeys(oracle.consumed))||JSON.stringify(expectedInputs)!==JSON.stringify(consumedKeys(actual.consumed)))result={bucket:'fail',reason:'fixture input was not consumed',expectedInputs,referenceInputs:consumedKeys(oracle.consumed),candidateInputs:consumedKeys(actual.consumed)}
 else result=gradePixels(readFileSync(join(output,'reference',fixture.id+'.rgba')),readFileSync(join(output,'candidate',fixture.id+'.rgba')),oracle.width,oracle.height)
 if(result.bucket==='near'){
  const policy=nearPolicies.cases[fixture.id]
  const referenceBytes=readFileSync(join(output,'reference',fixture.id+'.rgba')),candidateBytes=readFileSync(join(output,'candidate',fixture.id+'.rgba'))
  const protocol={width:fixture.capture.width,height:fixture.capture.height,time:fixture.capture.time,frames:fixture.capture.frames,seedPolicy:fixture.capture.seedPolicy}
  const checks=reviewNearCase(policy,{authority:authority.lock.commit,protocol,referenceSha256:sha256(referenceBytes),
   candidateSha256:sha256(candidateBytes),max:result.max,ssim:result.ssim})
  result.nearPolicy=isReviewed(checks)?'reviewed':{unreviewed:checks||'no policy',referenceSha256:sha256(referenceBytes),candidateSha256:sha256(candidateBytes),protocol}
  console.error('PARITY-NEAR '+JSON.stringify({id:fixture.id,max:result.max,ssim:result.ssim,policy:result.nearPolicy}))
 }
 summary[result.bucket]++
 if(result.uninformative&&(result.bucket==='exact'||result.bucket==='strict')){summary[result.bucket]--;summary.uninformative++;result.pixelBucket=result.bucket;result.bucket='uninformative'}
 const target=oracle?.targetEvidence
 results.push({id:fixture.id,contributingEffects:oracle?.contributingEffects||[],targetEvidence:target||null,volumeSizeChanges:oracle?.volumeSizeChanges??null,...result})
}
const byId=new Map(results.map(result=>[result.id,result]))
const pixelMatch=result=>result&&['exact','strict'].includes(result.pixelBucket||result.bucket)
for(const fixture of cases){
 const result=byId.get(fixture.id)
 if(!pixelMatch(result)||(result.uninformative&&!fixture.capture.timeline))continue
 let control
 if(fixture.causalControl){
  const comparison=byId.get(fixture.causalControl)
  const oracle=reference.cases.find(item=>item.id===fixture.id)
  const referenceControl=reference.cases.find(item=>item.id===fixture.causalControl)
  const nativeControl=candidate.cases.find(item=>item.id===fixture.causalControl)
  const matched=Boolean(pixelMatch(comparison)&&referenceControl?.width===oracle.width&&
    referenceControl?.height===oracle.height&&nativeControl?.width===oracle.width&&nativeControl?.height===oracle.height)
  control={id:fixture.causalControl,matched}
  if(matched)for(const side of ['reference','candidate'])control[side]=rgbContrast(
   readFileSync(join(output,side,fixture.id+'.rgba')),
   readFileSync(join(output,side,fixture.causalControl+'.rgba')))
  result.causalControlEvidence=control
  if(fixture.capture.timeline&&(!matched||!['reference','candidate'].every(side=>control[side]?.changedRgbPixels>0&&control[side]?.maxRgbDelta>2))){
   summary[result.bucket]--;summary.fail++
   result.pixelBucket=result.bucket;result.bucket='fail';result.reason='authored timeline control did not produce a matched, different frame'
   continue
  }
 }
 if(result.uninformative)continue
 const kind=effectEvidenceKind(result.targetEvidence,result.contributingEffects,control)
 if(kind){result.effectEvidenceKind=kind;evidenced.add(result.targetEvidence.target)}
}
summary.effects_evidenced=evidenced.size
const capturedSource=sourceFiles;sourceFiles={}
for(const directory of ['noisemaker','tools','parity/runner'])hashTree(join(root,directory))
const sourceStable=JSON.stringify(capturedSource)===JSON.stringify(sourceFiles)
if(!sourceStable)console.error('Candidate source changed during parity run; evidence is diagnostic only')
writeFileSync(join(output,'results.json'),JSON.stringify({summary,sourceStable,capabilities,unevidenced:effects.filter(x=>!evidenced.has(x)),cases:results},null,2)+'\n')
console.log('PARITY-SUMMARY '+JSON.stringify(summary))
console.log('PARITY-RESULT '+output)
const requiredEffects=ids?[...new Set(cases.map(item=>item.attributionTarget).filter(Boolean))]:effects
const unreviewedNear=results.filter(result=>result.bucket==='near'&&result.nearPolicy!=='reviewed').length
if(!sourceStable||unreviewedNear+summary.defer+summary.skip+summary.fail+summary.missing>0||requiredEffects.some(effect=>!evidenced.has(effect)))process.exitCode=1
