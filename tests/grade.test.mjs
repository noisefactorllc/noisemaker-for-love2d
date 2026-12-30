import test from 'node:test'
import assert from 'node:assert/strict'
import {gradePixels} from '../tools/grade.mjs'
const image=()=>Buffer.from([0,20,30,0,250,200,5,255,10,100,200,128,255,255,255,255])
test('grading rejects wrong pixels even in flat goldens',()=>{
 assert.equal(gradePixels(Buffer.alloc(16),Buffer.alloc(16,255),2,2).bucket,'fail')
 assert.equal(gradePixels(Buffer.alloc(16),Buffer.alloc(16),2,2).uninformative,true)
})
test('grading is strict, alpha-sensitive and length checked',()=>{
 const a=image(),b=image();assert.equal(gradePixels(a,b,2,2).bucket,'exact');assert.equal(gradePixels(a,b,2,2).uninformative,false)
 b[3]=3;assert.notEqual(gradePixels(a,b,2,2).bucket,'strict')
 b[3]=2;assert.equal(gradePixels(a,b,2,2).bucket,'strict')
 assert.equal(gradePixels(a,b.subarray(0,12),2,2).bucket,'fail')
})
test('asymmetric marker rejects row inversion',()=>{
 const a=image(),b=Buffer.concat([a.subarray(8),a.subarray(0,8)])
 assert.equal(gradePixels(a,b,2,2).bucket,'fail')
})
test('degenerate dimensions and foreign inputs fail closed',()=>{
 const a=image(),empty=Buffer.alloc(0)
 for(const [w,h] of [[0,0],[0,4],[4,0],[-2,2],[NaN,2],[Infinity,2],[0.5,4]]){
  const g=gradePixels(empty,empty,w,h)
  assert.equal(g.bucket,'fail',`${w}x${h}`)
  assert.equal(g.reason,'dimensions or byte length differ',`${w}x${h}`)
  assert.equal(g.ssim,undefined,`${w}x${h}`)
  assert.equal(g.lumaStd,undefined,`${w}x${h}`)
 }
 assert.equal(gradePixels(a,Buffer.from([...a,0]),2,2).bucket,'fail')
 assert.equal(gradePixels(new Uint8Array(a),new Uint8Array(a),2,2).bucket,'exact')
 assert.equal(gradePixels(new Uint8ClampedArray(a),new Uint8ClampedArray(a),2,2).bucket,'exact')
 assert.equal(gradePixels(new Uint8ClampedArray(a),new Uint8Array(a),2,2).alphaMax,0)
 assert.equal(gradePixels(new Uint8ClampedArray(a),new Uint8ClampedArray(a.subarray(0,12)),2,2).bucket,'fail')
 assert.equal(gradePixels([...a],[...a],2,2).bucket,'fail')
 assert.equal(gradePixels(a,null,2,2).bucket,'fail')
 assert.equal(gradePixels(a,undefined,2,2).bucket,'fail')
 assert.equal(gradePixels(a,{length:16},2,2).bucket,'fail')
})
test('flat goldens stay verifiable but never become evidence',()=>{
 const flat=Buffer.from([9,9,9,9,9,9,9,9]),changed=Buffer.from([9,9,9,9,9,9,9,200])
 const same=gradePixels(flat,flat,1,2)
 assert.equal(same.bucket,'exact');assert.equal(same.uninformative,true)
 assert.deepEqual([same.max,same.alphaMax,same.ssim,same.lumaStd,same.dominant],[0,0,1,0,1])
 const diff=gradePixels(flat,changed,1,2)
 assert.equal(diff.bucket,'fail');assert.equal(diff.uninformative,true)
 assert.equal(diff.alphaMax,191);assert.equal(diff.ssim,1)
 assert.equal('degraded' in diff,false)
})
test('alpha-only deviations grade through the tolerance bands',()=>{
 const a=image(),at=d=>{const b=Buffer.from(a);b[3]=a[3]+d;return gradePixels(a,b,2,2)}
 const up=[2,5,9,12,13].map(at)
 assert.deepEqual(up.map(g=>g.bucket),['strict','near','near','near','fail'])
 assert.deepEqual(up.map(g=>g.alphaMax),[2,5,9,12,13])
 assert.equal(up[1].max,5);assert.equal(up[1].ssim,1)
 const lower=Buffer.from(a);lower[7]=a[7]-5
 assert.equal(gradePixels(a,lower,2,2).bucket,'near')
})
test('transposed pixels and trailing bytes are rejected',()=>{
 const a=image(),b=Buffer.from(a)
 b.set(a.subarray(12,16),0);b.set(a.subarray(0,4),12)
 const moved=gradePixels(a,b,2,2)
 assert.equal(moved.bucket,'fail');assert.equal(moved.max,255)
 assert.equal(gradePixels(a,a.subarray(0,12),3,1).bucket,'fail')
})
