local random=require('noisemaker.compiler.randomize')
local values=require('noisemaker.compiler.values')
local function drawsOf(node)
 local rows,seen=values.array(),{}
 local function visit(value,path)
  if type(value)~='table' or value==values.NULL or seen[value] then return end
  seen[value]=true
  if value.type=='Random' and value._draw~=nil then rows[#rows+1]={path=path,fn=value.fn,u=value._draw} end
  if values.isArray(value) then
   for i,item in ipairs(value) do visit(item,path..'/'..(i-1)) end
  else
   for _,key in ipairs(values.keys(value)) do if key~='loc' and key~='position' then visit(value[key],path..'/'..key) end end
  end
 end
 visit(node,'')
 return rows
end
return function(cases)
 local out=values.array()
 for _,item in ipairs(cases) do
  if item.sourceProbe~=nil then out[#out+1]={sourceCallsRandom=random.sourceCallsRandom(item.sourceProbe)}
  else
   local node=item.node
   if item.cycle then node.left=node end
   local input=item.context or {}
   local shadow={};for _,name in ipairs(input.shadowed or {}) do shadow[name]=true end
   local ctx={seed=input.seed,key=input.key,isShadowed=function(name)return shadow[name]==true end}
   if not input.noChoices then ctx.choicesFor=function()return input.choices or {'one','two','three'} end end
   local row={containsRandom=random.containsRandom(node)}
   local ok,result=pcall(random.resolveRandom,node,ctx)
   row.ok=ok
   if ok then row.value=result else
    row.error={message=type(result)=='table' and result.message or tostring(result),
     code=type(result)=='table' and result.code or values.NULL,
     loc=type(result)=='table' and result.node and result.node.loc or values.NULL}
    if type(result)=='table' and result.nonFinite then row.error.nonFinite=true end
   end
   row.draws=drawsOf(node);out[#out+1]=row
  end
 end
 return out
end
