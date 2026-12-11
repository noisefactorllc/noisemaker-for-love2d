local draws=require('noisemaker.compiler.draws')
local values=require('noisemaker.compiler.values')
local M={RANDOM_FUNCTIONS={rand=true,randInt=true,pick=true,chance=true,randColor=true,choices=true}}
local signatures={rand={'min','max'},randInt={'min','max'},chance={'p'},randColor={'h','s','v'}}
local automation={Oscillator={{'oscType','type'},{'min','min'},{'max','max'},{'speed','speed'},{'offset','offset'},{'seed','seed'}},
 Midi={{'channel','channel'},{'mode','mode'},{'cc','cc'},{'nrpn','nrpn'},{'zone','zone'},{'members','members'},{'min','min'},{'max','max'},{'sensitivity','sensitivity'}},
 Audio={{'band','band'},{'min','min'},{'max','max'},{'channel','channel'}}}
local function finite(x)return type(x)=='number' and x==x and x~=math.huge and x~=-math.huge end
local function reject(node,message,code,nonFinite)
 error({node=node,message=message,code=code or 'S012',nonFinite=nonFinite},0)
end
local function clone(node)
 local out=values.object()
 for _,key in ipairs(values.keys(node)) do values.set(out,key,node[key]) end
 return out
end
local function hidden(node,key,value)
 rawset(node,key,nil)
 local order=rawget(node,'__nm_order')
 if order then for i=#order,1,-1 do if order[i]==key then table.remove(order,i) end end end
 local mt,index={},{}
 for k,v in pairs(getmetatable(node) or {}) do mt[k]=v end
 if type(mt.__index)=='table' then for k,v in pairs(mt.__index) do index[k]=v end end
 index[key]=value;mt.__index=index;setmetatable(node,mt)
end
local function vector(node)return node.type=='Call' and type(node.name)=='string' and node.name:match('^vec[234]$')~=nil end
local function withLoc(node,from)
 if from and values.truthy(from.loc) and not node.loc then node.loc=from.loc end
 return node
end
local function pathWith(path,segment)
 local out={};for i,v in ipairs(path) do out[i]=v end;out[#out+1]=segment;return out
end
local function numberOf(node,what)
 if type(node)=='table' and node.type=='Number' then return node.value end
 reject(node,what..' requires a numeric argument')
end
function M.containsRandom(node,active)
 if type(node)~='table' or node==values.NULL then return false end
 active=active or {};if active[node] then return false end;active[node]=true
 local result=false
 local function check(value)if M.containsRandom(value,active) then result=true end end
 if values.isArray(node) or node.type==nil and #node>0 then
  for _,value in ipairs(node) do check(value);if result then break end end
 elseif node.type=='Random' then result=true
 elseif node.type=='Binary' then check(node.left);if not result then check(node.right) end
 elseif node.type=='Unary' then check(node.arg)
 elseif node.type=='ArrayLiteral' then check(node.elements)
 elseif node.type=='Call' and vector(node) then
  check(node.args)
  if not result then for _,key in ipairs(values.keys(node.kwargs or {})) do check(node.kwargs[key]);if result then break end end end
 elseif automation[node.type] then
  for _,entry in ipairs(automation[node.type]) do check(node[entry[1]]);if result then break end end
 end
 active[node]=nil;return result
end
local function word(c)
 return c and (c>=65 and c<=90 or c>=97 and c<=122 or c>=48 and c<=57 or c==95 or c==46)
end
local function whitespace(c)
 return c and (c>=9 and c<=13 or c==32 or c==160 or c==5760 or c>=8192 and c<=8202 or
  c==8232 or c==8233 or c==8239 or c==8287 or c==12288 or c==65279)
end
function M.sourceCallsRandom(source)
 if type(source)~='string' then return false end
 local units=values.utf16(source)
 for i=1,#units do if not word(units[i-1]) then
  for name in pairs(M.RANDOM_FUNCTIONS) do
   local matches=true
   for j=1,#name do if units[i+j-1]~=name:byte(j) then matches=false;break end end
   if matches then
    local at=i+#name;while whitespace(units[at]) do at=at+1 end
    if units[at]==40 then return true end
   end
  end
 end end
 return false
end
local function bind(node,names)
 local args,bound=node.args or {},{}
 if #args>#names then reject(node,node.fn..'() takes at most '..#names..' argument'..(#names==1 and '' or 's')) end
 for i,arg in ipairs(args) do bound[names[i]]=arg end
 local allowed={};for _,name in ipairs(names) do allowed[name]=true end
 for _,key in ipairs(values.keys(node.kwargs or {})) do if key~='seed' then
  if not allowed[key] then reject(node,node.fn.."() has no argument '"..key.."'") end
  if bound[key]~=nil then reject(node,"'"..key.."' is passed twice to "..node.fn..'()') end
  bound[key]=node.kwargs[key]
 end end
 return bound
end
local function drawFor(node,ctx,path)
 local own=node.kwargs and node.kwargs.seed
 if own~=nil and own~=values.UNDEFINED then
  if type(own)~='table' or own.type~='Number' or not finite(own.value) or own.value%1~=0 or own.value<0 or own.value>4294967295 then
   reject(own,node.fn..'(seed:) must be a whole number from 0 to 4294967295',type(own)=='table' and own.type=='Random' and 'S013' or 'S012')
  end
  return draws.drawU32(own.value,draws.PIN_KEY)
 end
 local key=ctx.key;if key==nil or key==values.NULL then key='' end
 local ok,u=pcall(draws.drawU32,ctx.seed,draws.joinKey(key,unpack(path)))
 if not ok then reject(node,u) end
 return u
end
local function choices(node,ctx)
 if not ctx.choicesFor then reject(node,'choices() is not available here') end
 local args=node.args or {}
 if not args[1] or not args[2] or #args~=2 or values.truthy(node.kwargs) then reject(node,'choices(effect, parameter) requires an effect and a parameter') end
 local out={}
 for i,name in ipairs(ctx.choicesFor(args[1],args[2])) do out[i]=withLoc({type='Ident',name=name},node) end
 return out
end
local resolveCall
function M.resolveRandom(node,ctx,path,active)
 if type(node)~='table' or node==values.NULL then return node end
 active=active or {};if active[node] then reject(node,'cyclic expression cannot be resolved') end
 ctx=type(ctx)=='table' and ctx or {};path=type(path)=='table' and path or {}
 active[node]=true
 local ok,result=pcall(function()
  if node.type=='Random' then return resolveCall(node,ctx,path,active)
  elseif node.type=='Binary' then
   local label=values.toJSString(node.op)
   local left=numberOf(M.resolveRandom(node.left,ctx,pathWith(path,draws.pathSegment.operand(0)),active),"'"..label.."'")
   local right=numberOf(M.resolveRandom(node.right,ctx,pathWith(path,draws.pathSegment.operand(1)),active),"'"..label.."'")
   local value
   if node.op=='+' then value=left+right elseif node.op=='-' then value=left-right elseif node.op=='*' then value=left*right
   elseif node.op=='/' then if right==0 then reject(node,'division by zero',nil,true) end;value=left/right
   else reject(node,"unsupported operator '"..label.."'") end
   if not finite(value) then reject(node,"'"..label.."' produced a non-finite number",nil,true) end
   return withLoc({type='Number',value=value},node)
  elseif node.type=='Unary' then
   return withLoc({type='Number',value=-numberOf(M.resolveRandom(node.arg,ctx,pathWith(path,draws.pathSegment.operand(0)),active),"'-'")},node)
  elseif node.type=='ArrayLiteral' then
   local out=clone(node);out.elements=values.array()
   for i,value in ipairs(node.elements or {}) do out.elements[i]=M.resolveRandom(value,ctx,pathWith(path,draws.pathSegment.component(i-1)),active) end
   if values.truthy(node.position) then hidden(out,'position',node.position) end
   return out
  elseif vector(node) then
   local out=clone(node);out.args=values.array()
   for i,value in ipairs(node.args or {}) do out.args[i]=M.resolveRandom(value,ctx,pathWith(path,draws.pathSegment.component(i-1)),active) end
   if node.kwargs then
    out.kwargs=values.object()
    for _,key in ipairs(values.keys(node.kwargs)) do values.set(out.kwargs,key,M.resolveRandom(node.kwargs[key],ctx,pathWith(path,draws.pathSegment.named(key)),active)) end
   end
   return out
  elseif automation[node.type] then
   local out=clone(node)
   for _,entry in ipairs(automation[node.type]) do if node[entry[1]]~=nil then
    out[entry[1]]=M.resolveRandom(node[entry[1]],ctx,pathWith(path,draws.pathSegment.named(entry[2])),active)
   end end
   return out
  end
  return node
 end)
 active[node]=nil;if not ok then error(result,0) end;return result
end
local function resolvePick(node,ctx,path,active)
 for _,key in ipairs(values.keys(node.kwargs or {})) do if key~='seed' then reject(node,"pick() has no argument '"..key.."'") end end
 local items={}
 for i,arg in ipairs(node.args or {}) do
  if type(arg)=='table' and arg.type=='Random' and arg.fn=='choices' then
   if ctx.isShadowed and ctx.isShadowed('choices') then reject(arg,"'choices' is a variable here and cannot be called") end
   for _,value in ipairs(choices(arg,ctx)) do items[#items+1]=value end
  else items[#items+1]=M.resolveRandom(arg,ctx,pathWith(path,draws.pathSegment.arg(i-1)),active) end
 end
 if #items==0 then reject(node,'pick() needs at least one value') end
 local u=drawFor(node,ctx,path);hidden(node,'_draw',u)
 return items[draws.pickIndex(u,#items)+1]
end
resolveCall=function(node,ctx,path,active)
 local label=values.toJSString(node.fn)
 if ctx.isShadowed and ctx.isShadowed(node.fn) then reject(node,"'"..label.."' is a variable here and cannot be called") end
 if node.fn=='choices' then choices(node,ctx);reject(node,'choices() produced a list where a single value was expected. Wrap it in pick()') end
 if node.fn=='pick' then return resolvePick(node,ctx,path,active) end
 local names=signatures[node.fn]
 if not names then reject(node,"unknown random function '"..label.."'") end
 local bound,value=bind(node,names),{}
 for _,name in ipairs(names) do if bound[name]~=nil then value[name]=M.resolveRandom(bound[name],ctx,pathWith(path,draws.pathSegment.named(name)),active) end end
 local u=drawFor(node,ctx,path);hidden(node,'_draw',u)
 local ok,result=pcall(function()
  if node.fn=='rand' then
   if (value.min==nil)~=(value.max==nil) then reject(node,'rand(min, max) requires both bounds or neither') end
   local drawn=value.min==nil and draws.randFrom(u) or draws.randFrom(u,numberOf(value.min,'rand(min, max)'),numberOf(value.max,'rand(min, max)'))
   return withLoc({type='Number',value=drawn},node)
  elseif node.fn=='randInt' then
   if value.min==nil or value.max==nil then reject(node,'randInt(min, max) requires exactly 2 arguments') end
   return withLoc({type='Number',value=draws.randIntFrom(u,numberOf(value.min,'randInt(min, max)'),numberOf(value.max,'randInt(min, max)'))},node)
  elseif node.fn=='chance' then
   if value.p==nil then reject(node,'chance(p) requires a probability') end
   return withLoc({type='Boolean',value=draws.chanceFrom(u,numberOf(value.p,'chance(p)'))},node)
  else
   local given={};for _,name in ipairs(names) do if value[name]~=nil then given[name]=numberOf(value[name],'randColor()') end end
   local hex=draws.randColorFrom(u,given)
   return withLoc({type='Color',value=values.array{tonumber(hex:sub(2,3),16)/255,tonumber(hex:sub(4,5),16)/255,tonumber(hex:sub(6,7),16)/255,1}},node)
  end
 end)
 if not ok then if type(result)=='table' and result.code then error(result,0) end;reject(node,result) end
 return result
end
return M
