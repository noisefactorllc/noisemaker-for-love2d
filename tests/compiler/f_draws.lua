local draws=require('noisemaker.compiler.draws')
return function(fixture)
 local tested=0
 local function equal(actual,expected,label)
  assert(actual==expected,label..': '..tostring(actual)..' ~= '..tostring(expected))
  tested=tested+1
 end
 for _,v in ipairs(fixture.mix32) do equal(draws.mix32(v.x),v.mix32,'mix32') end
 for _,v in ipairs(fixture.fnv1a32) do equal(draws.fnv1a32(v.text),v.fnv1a32,'fnv1a32') end
 for _,v in ipairs(fixture.draws) do equal(draws.drawU32(v.seed,v.key),v.u,'drawU32') end
 for _,v in ipairs(fixture.randInt) do equal(draws.randIntFrom(v.u,v.min,v.max),v.value,'randInt') end
 for _,v in ipairs(fixture.rand) do equal(draws.randFrom(v.u,v.min,v.max),v.value,'rand') end
 for _,v in ipairs(fixture.pick) do equal(draws.pickIndex(v.u,v.length),v.index,'pick') end
 for _,v in ipairs(fixture.chance) do equal(draws.chanceFrom(v.u,v.p),v.value,'chance') end
 for _,v in ipairs(fixture.randColor) do
  equal(draws.randColorFrom(v.u,v.given),v.value,'randColor')
  for _,name in ipairs({'h','s','v'}) do equal(draws.colorComponentDraw(v.u,name),v.components[name],'color component') end
 end
 for _,v in ipairs(fixture.keys) do equal(draws.joinKey(unpack(v.segments)),v.key,'key') end
 for _,v in ipairs(fixture.vector) do for _,component in ipairs(v.components) do if component.call then
  local key=draws.joinKey(v.key,draws.pathSegment.component(component.index))
  equal(key,component.key,'vector key')
  local u=draws.drawU32(v.seed,key);equal(u,component.u,'vector draw')
  equal(component.call=='rand' and draws.randFrom(u,component.min,component.max) or draws.randIntFrom(u,component.min,component.max),component.value,'vector component')
 end end end
 local calls={drawU32=draws.drawU32,randInt=draws.randIntFrom,rand=draws.randFrom,pick=draws.pickIndex,chance=draws.chanceFrom,randColor=draws.randColorFrom}
 local function revive(value)
  if value=='NaN' then return 0/0 end
  if value=='Infinity' then return math.huge end
  if type(value)=='table' then local out={};for key,item in pairs(value) do out[key]=revive(item) end;return out end
  return value
 end
 for _,v in ipairs(fixture.errors) do
  local args=revive(v.args)
  equal(pcall(calls[v.call],unpack(args)),false,'invalid '..v.call)
 end
 print('SEED-DRAWS-COMPILE-VECTORS '..tested..' exact results and rejections')
end
