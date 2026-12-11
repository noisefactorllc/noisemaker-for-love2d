import {execFileSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {mkdtempSync,mkdirSync,readFileSync,readdirSync,rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join,relative} from 'node:path'
import {legacyPin} from './fixture-route.mjs'

const cache=new Map()
process.once('exit',()=>{for(const value of cache.values())rmSync(value.cache,{recursive:true,force:true})})
export function legacyReference(version,{referenceRoot=process.env.NM_REFERENCE_ROOT,repository='https://github.com/noisefactorllc/noisemaker'}={}) {
  const pin=legacyPin(version)
  if(cache.has(pin.version))return cache.get(pin.version)
  const directory=mkdtempSync(join(tmpdir(),'nm-love-legacy-reference-'))
  try {
    let repo=referenceRoot
    if(!repo){repo=join(directory,'authority.git');execFileSync('git',['clone','--quiet','--bare',repository,repo],{stdio:'pipe'})}
    const roots=['package.json','shaders/src','shaders/effects','shaders/shared','share/palettes.json']
    const entries=execFileSync('git',['-C',repo,'ls-tree','-r','-z',pin.revision,'--',...roots],{encoding:'utf8',maxBuffer:32*1024*1024}).split('\0')
    if(entries.some(e=>e.startsWith('120000 ')))throw Error('Legacy reference contains a symbolic link')
    const filesInTree=entries.filter(Boolean).map(e=>e.slice(e.indexOf('\t')+1))
    const paths=roots.filter(root=>filesInTree.some(file=>file===root||file.startsWith(root+'/')))
    const root=join(directory,'source');mkdirSync(root)
    const bytes=execFileSync('git',['-c','core.autocrlf=false','-C',repo,'archive',pin.revision,...paths],{maxBuffer:256*1024*1024})
    execFileSync('tar',['-xf','-','-C',root],{input:bytes})
    const files={}
    const visit=dir=>{for(const entry of readdirSync(dir,{withFileTypes:true})){const p=join(dir,entry.name);if(entry.isDirectory())visit(p);else if(entry.isFile())files[relative(root,p).replaceAll('\\','/')]=createHash('sha256').update(readFileSync(p)).digest('hex');else throw Error('Legacy reference contains a non-regular file')}}
    visit(root)
    const digest=createHash('sha256');for(const path of Object.keys(files).sort())digest.update(`${path}\0${files[path]}\n`)
    const value={cache:directory,root,...pin,sourceSha256:digest.digest('hex'),files}
    cache.set(pin.version,value);return value
  }catch(error){rmSync(directory,{recursive:true,force:true});throw error}
}
