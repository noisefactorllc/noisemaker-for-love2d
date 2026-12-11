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
