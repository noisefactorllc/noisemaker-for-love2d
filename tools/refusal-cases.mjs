import {createHash} from 'node:crypto'

const sha256=source=>createHash('sha256').update(source).digest('hex')
const specs=[{id:'programs-solid',source:'search synth\nsolid(0.2, 0.6, 0.9).write(o0)\nrender(o0)\n',
  kinds:[],revision:{from:0,to:10},stage:'validate',codes:['S002','S009']}]
specs.push({
  id:'coverage-classicNoisedeck_noise__colorMode_linearRgb',
  source:'search classicNoisedeck\nnoise(colorMode: linearRgb).write(o0)\nrender(o0)\n',
  kinds:['failed'],revision:{from:0,to:0},stage:'validate',codes:['S001','S005'],
})
for(const mode of ['add','divide','max','min','mod','multiply','subtract'])specs.push({
  id:`coverage-classicNoisedeck_cellNoise__texInfluence_${mode}`,
  source:`search classicNoisedeck\ncellNoise(texInfluence: ${mode}).write(o0)\nrender(o0)\n`,
  kinds:['failed'],revision:{from:0,to:0},stage:'validate',codes:['S001','S005'],
})
export const refusalCases=new Map(specs.map(spec=>[spec.id,{...spec,sha256:sha256(spec.source)}]))
export function refusalSpec(id,source){
  const spec=refusalCases.get(id)
  if(spec&&sha256(source)!==spec.sha256)throw Error(`Recorded refusal source changed: ${id}`)
  return spec
}
export function legacyOriginalCases(cases){
  return cases.flatMap(fixture=>{
    if(!refusalSpec(fixture.id,fixture.source))return []
    const split=fixture.source.indexOf('\n')+1
    if(split<1||!fixture.source.startsWith('search '))throw Error('Recorded legacy source has no search header')
    const source=fixture.source.slice(0,split)+'shaders 1\n'+fixture.source.slice(split)
    return [{...fixture,id:'legacy-original-'+fixture.id,source,
      originalRefusalId:fixture.id,originalRefusalSource:fixture.source,attributionTarget:undefined}]
  })
}
