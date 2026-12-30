import test from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {join} from 'node:path'
import {pathToFileURL} from 'node:url'
import {resolveReference} from '../tools/reference.mjs'
import {authoredReplay,feedMidiMessage} from '../tools/authored-replay.mjs'

const authority=await resolveReference()
const {MidiState}=await import(pathToFileURL(join(authority.root,'shaders/src/runtime/external-input.js')))
const fixture=name=>JSON.parse(readFileSync(new URL('../parity/upstream/'+name+'.json',import.meta.url)))

test('authored timelines retain their grid and repeat the final time for capture',()=>{
 for(const name of ['filter_motionBlur','filter_temporalAberration','synth_roll']){
  const authored=fixture(name),replay=authoredReplay(authored,MidiState)
  const n=Math.max(1,Math.round(60*(authored.timeline.loopSeconds??10)))
  assert.deepEqual(replay.timeline.frames,authored.timeline.frames)
  assert.equal(replay.timeline.loopSeconds,authored.timeline.loopSeconds??10)
  assert.deepEqual(replay.schedule.slice(0,-2).map(x=>[x.time,x.afterFrame]),authored.timeline.frames.map(f=>[f/n,f]))
  assert.deepEqual(replay.schedule.slice(-2).map(x=>x.time),Array(2).fill(authored.timeline.frames.at(-1)/n))
  assert.ok(replay.schedule.slice(-2).every(x=>x.afterFrame===undefined))
 }
 assert.equal(authoredReplay(fixture('filter_convolutionFeedback'),MidiState),undefined)
})

test('scheduled note bytes become host snapshots only after their stated frame',()=>{
 const authored=fixture('synth_roll'),replay=authoredReplay(authored,MidiState)
 assert.deepEqual(replay.midiMessages.map(({afterFrame,data})=>({afterFrame,data})),authored.midiMessages)
 const [first,last]=replay.midiMessages
 assert.equal(first.snapshot.channels[1].keys[48],110)
 assert.equal(first.snapshot.channels[3].keys[67],0)
 assert.equal(last.snapshot.channels[3].keys[67],75)
 assert.equal(last.snapshot.channels[1].time,0)
 assert.equal(last.snapshot.channels[1].heldNotes[48].time,0)
 assert.deepEqual(last.snapshot.mpeZones,{})
})

test('message snapshots use the reference parser for controllers, pressure, clock and note off',()=>{
 const authored={timeline:{frames:[0,1]},control:'different',dsl:'source',midiMessages:
  [[0x90,60,100],[0xb0,1,64],[0xa0,60,70],[0xd0,72],[0xe0,1,65],[0xf8],[0x90,60,0]].map(data=>({afterFrame:0,data}))}
 const messages=authoredReplay(authored,MidiState).midiMessages
 assert.equal(messages[0].snapshot.channels[1].keys[60],100)
 const last=messages.at(-1).snapshot
 assert.equal(last.channels[1].keys[60],0)
 assert.equal(last.channels[1].cc[1],64)
 assert.equal(last.channels[1].pressure,72)
 assert.equal(last.channels[1].pitchBend,8321)
 assert.equal(last.clockCount,1)
 const now=Date.now
 assert.throws(()=>feedMidiMessage({handleMessage(){throw Error('input failure')}},[0xf8]),/input failure/)
 assert.equal(Date.now,now)
})

test('invalid timed metadata fails before rendering',()=>{
 const valid={timeline:{frames:[0,1]},control:'control',dsl:'source'}
 for(const timeline of [{frames:[1,2]},{frames:[0,0]},{frames:[0,31]},{frames:[0,1],loopSeconds:Infinity},{frames:[0,1],loopSeconds:null},{frames:[0,1],unknown:true}])
  assert.throws(()=>authoredReplay({...valid,timeline},MidiState),/timeline/)
 assert.throws(()=>authoredReplay({...valid,control:'source'},MidiState),/control/)
 assert.throws(()=>authoredReplay({...valid,midiMessages:[{afterFrame:2,data:[0x90,48,110]}]},MidiState),/MIDI/)
 assert.throws(()=>authoredReplay({...valid,midiMessages:[{afterFrame:0,data:[0x90,48,255]}]},MidiState),/MIDI/)
 assert.throws(()=>authoredReplay({...valid,textureInputs:[{afterFrame:2}]},MidiState),/texture/)
})

// Contracts below run against a stub parser: they cover authored-replay's own scheduling,
// validation and snapshot rules rather than the reference MIDI implementation.
const stubParser=()=>class{
 constructor(){
  this.clockCount=0
  this.channels={1:{keys:new Map([[60,110]]),cc:new Map(),pressure:0,time:0,_private:'hidden'}}
  this.mpeZones=new Map([['zone',{bend:4321}]])
 }
 handleMessage(bytes){this.seen=(this.seen||[]).concat([[...bytes]]);this.clockCount+=1}
}
const timelineAt=(frames,loopSeconds)=>({timeline:{frames,loopSeconds},control:'control',dsl:'source'})
const tight=()=>class{constructor(){throw Error('parser built')}}

test('a texture input list is validated as records before any replay is built',()=>{
 for(const textureInputs of ['textTex',{afterFrame:0},[null],[7],['textTex'],[[]],[{afterFrame:2}]])
  assert.throws(()=>authoredReplay({...timelineAt([0,1],1),textureInputs},tight()),/texture/)
 assert.throws(()=>authoredReplay({control:'control',dsl:'source',textureInputs:[null]},tight()),/texture/)
 assert.doesNotThrow(()=>authoredReplay({...timelineAt([0,1],1),textureInputs:[{afterFrame:1}]},stubParser()))
})

test('scheduled messages apply in timeline order and keep authored order within a frame',()=>{
 const authored={...timelineAt([0,1],1),midiMessages:[{afterFrame:1,data:[0xf8]},{afterFrame:0,data:[0x90,62,100]},
  {afterFrame:0,data:[0xb0,7,99]},{afterFrame:1,data:[0xb0,7,0]}]}
 const replay=authoredReplay(authored,stubParser())
 assert.deepEqual(replay.midiMessages.map(x=>x.afterFrame),[0,0,1,1])
 assert.deepEqual(replay.midiMessages.map(x=>x.data),[[0x90,62,100],[0xb0,7,99],[0xf8],[0xb0,7,0]])
 assert.deepEqual(replay.midiMessages.map(x=>x.snapshot.clockCount),[1,2,3,4])
 assert.deepEqual(authored.midiMessages.map(x=>x.afterFrame),[1,0,0,1])
})

test('a snapshot drops private fields, opens maps and keeps its own arrays',()=>{
 const frames=[0,1],data=[0x90,62,100]
 const replay=authoredReplay({...timelineAt(frames,1),midiMessages:[{afterFrame:0,data}]},stubParser())
 assert.deepEqual(replay.midiMessages[0].snapshot,
  {channels:{1:{keys:{60:110},cc:{},pressure:0,time:0}},clockCount:1,mpeZones:{zone:{bend:4321}}})
 assert.notEqual(replay.timeline.frames,frames)
 assert.notEqual(replay.midiMessages[0].data,data)
 replay.timeline.frames[0]=7
 replay.midiMessages[0].data[0]=0xf8
 assert.deepEqual(frames,[0,1])
 assert.deepEqual(data,[0x90,62,100])
})

test('the frame grid admits its widest gap and rejects one frame past it',()=>{
 const replay=(frames,loopSeconds)=>authoredReplay(timelineAt(frames,loopSeconds),stubParser())
 assert.deepEqual(replay([0,30],1).schedule.map(x=>x.time),[0,0.5,0.5,0.5])
 assert.deepEqual(replay([0,15],0.5).schedule.map(x=>x.time),[0,0.5,0.5,0.5])
 assert.equal(replay([0,2],0.05).timeline.frames.at(-1),2)
 assert.throws(()=>replay([0,31],1),/timeline/)
 assert.throws(()=>replay([0,16],0.5),/timeline/)
 assert.throws(()=>replay([0,3],0.05),/timeline/)
 assert.throws(()=>replay([0],1),/timeline/)
})

test('the loop duration is bounded inclusively and defaults to ten seconds',()=>{
 const replay=loopSeconds=>authoredReplay(timelineAt([0,2],loopSeconds),stubParser())
 assert.equal(replay(600).timeline.loopSeconds,600)
 assert.equal(replay(undefined).timeline.loopSeconds,10)
 for(const loopSeconds of [0,-1,600.001,NaN,'10',null]) assert.throws(()=>replay(loopSeconds),/timeline/)
})

test('a timeline that is not an object holding frames is refused',()=>{
 for(const timeline of [null,'timeline',0,[],{frames:[0,1],unknown:true},{frames:[0,1,1]},{frames:[1,2]}])
  assert.throws(()=>authoredReplay({timeline,control:'control',dsl:'source'},stubParser()),/timeline/)
})

test('the control source must differ from the recording source after trimming',()=>{
 const run=(timeline,control,dsl)=>authoredReplay({timeline,control,dsl},stubParser())
 assert.throws(()=>run({frames:[0,1]},' source ','source'),/control/)
 assert.throws(()=>run({frames:[0,1]},'   '),/control/)
 assert.throws(()=>run({frames:[0,1]},7),/control/)
 assert.equal(run({frames:[0,1]},'source2').midiMessages.length,0)
})

test('message bytes outside the parser table are refused before the parser runs',()=>{
 const replay=data=>authoredReplay({...timelineAt([0,1],1),midiMessages:[{afterFrame:0,data}]},tight())
 for(const data of [[0xf0],[0xfe],[0xf8,0],[[0x90,60,100]],[0x80,60],[0x90,60,128],[0xa0,60],[0xe0,0,64,0],[]])
  assert.throws(()=>replay(data),/MIDI/)
 for(const data of [[0x80,60,64],[0xe0,0,64],[0xa0,60,64],[0xd0,72],[0xb0,7,127]])
  assert.doesNotThrow(()=>authoredReplay({...timelineAt([0,1],1),midiMessages:[{afterFrame:0,data}]},stubParser()))
})

test('untimed inputs are refused beside a timeline and need none on their own',()=>{
 assert.throws(()=>authoredReplay({...timelineAt([0,1],1),midiInputs:[]},stubParser()),/MIDI/)
 assert.equal(authoredReplay({control:'control',dsl:'source',midiInputs:[]},stubParser()),undefined)
 assert.equal(authoredReplay({control:'control',dsl:'source',textureInputs:[{}]},stubParser()),undefined)
})

test('the replay clock is pinned to zero for the parser call and the bytes are copied',()=>{
 const now=Date.now,source=[0x90,60,100]
 let seen
 feedMidiMessage({handleMessage(bytes){seen=[bytes instanceof Uint8Array,[...bytes],Date.now()]}},source)
 assert.deepEqual(seen,[true,[0x90,60,100],0])
 assert.equal(Date.now,now)
 source[1]=1
 assert.deepEqual(seen[1],[0x90,60,100])
})
