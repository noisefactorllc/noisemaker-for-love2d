// The authored recorder schedules inputs after a grid frame and reads the last time again.
// MIDI enters the native renderer through its existing host snapshot interface.
export function feedMidiMessage(midi,data){
 const now=Date.now
 try{Date.now=()=>0;midi.handleMessage(new Uint8Array(data))}finally{Date.now=now}
}
const integer=(x,min,max)=>Number.isInteger(x)&&x>=min&&x<=max
const handledMessage=data=>{
 if(!Array.isArray(data)||!data.length||!data.every(x=>integer(x,0,255))||!data.slice(1).every(x=>x<=127))return false
 if(data[0]===0xf8)return data.length===1
 const type=data[0]&0xf0
 return [0x80,0x90,0xa0,0xb0,0xe0].includes(type)?data.length===3:type===0xd0&&data.length===2
}
const plain=value=>{
 if(value instanceof Map)return Object.fromEntries([...value].map(([key,item])=>[key,plain(item)]))
 if(ArrayBuffer.isView(value))return Object.fromEntries([...value].map((item,index)=>[index,item]))
 if(value&&typeof value==='object')return Object.fromEntries(Object.entries(value).filter(([key,item])=>!key.startsWith('_')&&item!=null&&typeof item!=='symbol').map(([key,item])=>[key,plain(item)]))
 return value
}
export function authoredReplay(authored,MidiState){
 if(authored.textureInputs!==undefined&&(!Array.isArray(authored.textureInputs)||
  authored.textureInputs.some(x=>!x||typeof x!=='object'||Array.isArray(x))))throw Error('Invalid texture input')
 if(authored.timeline===undefined){
  if(authored.midiMessages!==undefined||authored.textureInputs?.some(x=>x.afterFrame!==undefined))throw Error('Scheduled MIDI and texture inputs need a timeline')
  return undefined
 }
 const timeline=authored.timeline
 if(!timeline||Array.isArray(timeline)||typeof timeline!=='object'||Object.keys(timeline).some(key=>!['frames','loopSeconds'].includes(key)))throw Error('Invalid authored timeline')
 const loopSeconds=timeline.loopSeconds===undefined?10:timeline.loopSeconds,n=Math.max(1,Math.round(60*loopSeconds)),limit=Math.min(30,Math.ceil(n/2)),frames=timeline.frames
 if(!Number.isFinite(loopSeconds)||loopSeconds<=0||loopSeconds>600||!Array.isArray(frames)||frames.length<2||frames[0]!==0||
  !frames.every((frame,index)=>integer(frame,0,n-1)&&(index===0||(frame>frames[index-1]&&frame-frames[index-1]<=limit))))throw Error('Invalid authored timeline frame grid')
 if(typeof authored.control!=='string'||!authored.control.trim()||authored.control.trim()===String(authored.dsl??'').trim())throw Error('Authored timeline needs a different control')
 if(authored.midiInputs!==undefined)throw Error('Timed MIDI uses messages instead of untimed inputs')
 for(const texture of authored.textureInputs||[])if(texture.afterFrame!==undefined&&!frames.includes(texture.afterFrame))throw Error('Invalid texture afterFrame')
 const messages=authored.midiMessages
 if(messages!==undefined&&(!Array.isArray(messages)||!messages.length||messages.some(x=>!x||!frames.includes(x.afterFrame)||!handledMessage(x.data))))throw Error('Invalid scheduled MIDI message')
 const schedule=frames.map((frame,index)=>({frame:index,time:frame/n,afterFrame:frame}))
 for(let i=0;i<2;i++)schedule.push({frame:frames.length+i,time:frames.at(-1)/n})
 const midiMessages=[],midi=messages?.length?new MidiState():null
 for(const frame of frames)for(const message of messages||[])if(message.afterFrame===frame){
  feedMidiMessage(midi,message.data)
  midiMessages.push({afterFrame:frame,data:[...message.data],snapshot:{channels:plain(midi.channels),clockCount:midi.clockCount,mpeZones:plain(midi.mpeZones)}})
 }
 return {timeline:{frames:[...frames],loopSeconds},schedule,midiMessages}
}
