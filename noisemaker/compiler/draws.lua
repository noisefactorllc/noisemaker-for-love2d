local bit=require('bit')
local values=require('noisemaker.compiler.values')
local M={PIN_KEY='pin'}
local TWO_32,TWO_24=4294967296,16777216
local function finite(value)
 return type(value)=='number' and value==value and value~=math.huge and value~=-math.huge
end
local function uint32(value,what)
 if type(value)~='number' or value%1~=0 or value<0 or value>=TWO_32 then
  error(what..' must be an integer from 0 to 4294967295, got '..values.toJSString(value),0)
 end
end
local function imul(a,b)
 a=a%TWO_32;b=b%TWO_32
 local loA,loB=a%65536,b%65536
 local hiA,hiB=math.floor(a/65536),math.floor(b/65536)
 return (loA*loB+((hiA*loB+loA*hiB)%65536)*65536)%TWO_32
end
function M.mix32(x)
 local z=(x+0x9E3779B9)%TWO_32
 z=imul(bit.bxor(z,bit.rshift(z,16)),0x21F0AAAD)
 z=imul(bit.bxor(z,bit.rshift(z,15)),0x735A2D97)
 return bit.bxor(z,bit.rshift(z,15))%TWO_32
end
function M.fnv1a32(text)
 local h=0x811C9DC5
 for i=1,#text do h=imul(bit.bxor(h,text:byte(i)),0x01000193) end
 return h%TWO_32
end
function M.drawU32(seed,key)
 uint32(seed,'seed')
 if type(key)~='string' then error('a draw key must be a string',0) end
 return M.mix32(bit.bxor(M.mix32(seed),M.fnv1a32(key))%TWO_32)
end
local function int32Bound(value,what)
 if type(value)~='number' or value%1~=0 then
  error('randInt(min, max) requires whole-number bounds, got '..what..' '..values.toJSString(value),0)
 end
 if value< -2147483648 or value>2147483647 then
  error('randInt(min, max) bounds must be from -2147483648 to 2147483647, got '..what..' '..values.toJSString(value),0)
 end
end
function M.randIntFrom(u,min,max)
 uint32(u,'draw');int32Bound(min,'min');int32Bound(max,'max')
 if max<min then min,max=max,min end
 return min+(u%(max-min+1))
end
function M.randFrom(u,min,max)
 uint32(u,'draw')
 if min==nil then min=0 end
 if max==nil then max=1 end
 if not finite(min) or not finite(max) then error('rand(min, max) requires numeric arguments',0) end
 local f=bit.rshift(u,8)/TWO_24
 local d=max-min
 if not finite(d) then return min*(1-f)+max*f end
 local m=f*d
 return min+m
end
function M.pickIndex(u,length)
 uint32(u,'draw')
 if type(length)~='number' or length%1~=0 or length<1 then error('pick needs at least one value',0) end
 return u%length
end
function M.chanceFrom(u,p,what)
 uint32(u,'draw');what=what or 'chance(p)'
 if type(p)~='number' or p~=p then error(what..' requires a numeric probability',0) end
 if p<0 or p>1 then error(what..': the probability must be between 0 and 1',0) end
 return u<math.floor(p*TWO_32)
end
function M.colorComponentDraw(u,name)
 uint32(u,'draw')
 if type(name)~='string' then error('a color component name must be a string',0) end
 return M.mix32(bit.bxor(u,M.fnv1a32(name))%TWO_32)
end
function M.randColorFrom(u,options)
 uint32(u,'draw')
 local opts=type(options)=='table' and options or {}
 local h,s,v=opts.h,opts.s,opts.v
 if h==nil then h=M.randFrom(M.colorComponentDraw(u,'h')) end
 if s==nil then s=M.randFrom(M.colorComponentDraw(u,'s')) end
 if v==nil then v=M.randFrom(M.colorComponentDraw(u,'v')) end
 if not finite(h) then error('randColor(): h must be a number',0) end
 for _,entry in ipairs({{'s',s},{'v',v}}) do
  if not finite(entry[2]) or entry[2]<0 or entry[2]>1 then error('randColor(): '..entry[1]..' must be between 0 and 1',0) end
 end
 local hw=h-math.floor(h)
 local function channel(n)
  local k=n+6*hw
  if k>=6 then k=k-6 end
  local m=math.max(0,math.min(k,4-k,1))
  local c=v-(v*s)*m
  local byte=math.min(255,math.max(0,math.floor(255*c+.5)))
  return string.format('%02x',byte)
 end
 return '#'..channel(5)..channel(3)..channel(1)
end
M.pathSegment={named=function(name)return 'k:'..name end,arg=function(index)return 'a'..index end,
 component=function(index)return 'c'..index end,operand=function(index)return 'o'..index end}
function M.joinKey(...)
 local parts={}
 for i=1,select('#',...) do
  local value=select(i,...)
  if value~=nil and value~=values.NULL and value~='' then parts[#parts+1]=values.toJSString(value) end
 end
 return table.concat(parts,'/')
end
return M
