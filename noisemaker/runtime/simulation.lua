local graphlib=require('noisemaker.runtime.graph')
local values=require('noisemaker.compiler.values')
local M={}
local function key(id)
 if type(id)~='string' then return nil end
 local name=id:match('^global_(.+)$')
 if name then
  if name:match('^mesh%d+_positions$') or name:match('^mesh%d+_normals$') or name:match('^mesh%d+_uvs$') then return nil end
  return 'global:'..name
 end
 return id
end
local function present(value) return value~=nil and value~=values.NULL and value~=values.UNDEFINED end
local function fullViewport(graph,pass,width,height,uniforms)
 local viewport=pass.viewport
 if type(viewport)~='table' or viewport==values.NULL then return false end
 if (present(viewport.x) and viewport.x or 0)~=0 or (present(viewport.y) and viewport.y or 0)~=0 then return false end
 local w=present(viewport.width) and viewport.width or viewport.w
 local h=present(viewport.height) and viewport.height or viewport.h
 if not present(w) or not present(h) then return false end
 local scoped={}
 for name,value in pairs(uniforms) do scoped[name]=value end
 for _,name in ipairs(graphlib.keys(pass.uniforms)) do scoped[name]=pass.uniforms[name] end
 w=graphlib.dimension(w,width,scoped);h=graphlib.dimension(h,height,scoped)
 local outputs=pass.outputs or pass.storageTextures or {}
 local found=false
 for _,name in ipairs(graphlib.keys(outputs)) do
  local spec=graph.textures and graph.textures[outputs[name]]
  if not spec or graphlib.dimension(spec.width,width,uniforms)~=w or graphlib.dimension(spec.height,height,uniforms)~=h then return false end
  found=true
 end
 return found
end
function M.analyze(graph,width,height,uniforms)
 uniforms=uniforms or {}
 local passes=graph.passes or {}
 local reads,writes,definite={},{},{}
 for index,pass in ipairs(passes) do
  local outputs={}
  for _,name in ipairs(graphlib.keys(pass.outputs or pass.storageTextures)) do
   local id=key((pass.outputs or pass.storageTextures)[name]);if id then outputs[id]=true end
  end
  local inputs={}
  for _,name in ipairs(graphlib.keys(pass.inputs)) do local id=key(pass.inputs[name]);if id then inputs[id]=true end end
  local partial=values.truthy(pass.drawMode) or values.truthy(pass.blend)
   or (values.truthy(pass.viewport) and not values.truthy(pass.clear) and not fullViewport(graph,pass,width,height,uniforms))
  if partial then for id in pairs(outputs) do inputs[id]=true end end
  reads[index],writes[index],definite[index]=inputs,outputs,not values.truthy(pass.conditions) and not partial
 end
 local definitelyWritten,written,before={},{},{}
 for index=1,#passes do
  for id in pairs(reads[index]) do if not definitelyWritten[id] then
   before[id]=before[id] or {};before[id][index]=true
  end end
  for id in pairs(writes[index]) do written[id]=true;if definite[index] then definitelyWritten[id]=true end end
 end
 local plan={stepPasses={},stateKeys={},heldTextures={},clearKeys={},stepSurfaces={},drawSurfaces={}}
 for id,readers in pairs(before) do if written[id] then
  plan.stateKeys[id]=true
  for index in pairs(readers) do plan.stepPasses[index]=true end
  for index=1,#passes do if writes[index][id] then plan.stepPasses[index]=true end end
 end end
 local changed=true
 while changed do
  changed=false
  for member=1,#passes do if plan.stepPasses[member] then
   for prior=1,member-1 do if not plan.stepPasses[prior] then
    local needed=false
    for id in pairs(writes[prior]) do if reads[member][id] or writes[member][id] then needed=true end end
    for id in pairs(writes[member]) do if reads[prior][id] then needed=true end end
    if needed then plan.stepPasses[prior]=true;changed=true end
   end end
  end end
 end
 for id in pairs(plan.stateKeys) do plan.clearKeys[id]=true end
 for index,pass in ipairs(passes) do
  if plan.stepPasses[index] then
   for _,name in ipairs(graphlib.keys(pass.inputs)) do
    local id=pass.inputs[name]
    if graph.textures and graph.textures[id] and graph.textures[id].mipmaps==true then
     error('Simulation step samples a mipmapped texture: '..tostring(id),0)
    end
   end
  end
  for id in pairs(writes[index]) do
   if plan.stepPasses[index] then
    plan.clearKeys[id]=true
    if id:sub(1,7)~='global:' then plan.heldTextures[id]=true end
   end
   local name=id:match('^global:(.+)$')
   if name and not plan.stateKeys[id] then
    local surfaces=plan.stepPasses[index] and plan.stepSurfaces or plan.drawSurfaces
    surfaces[name]=true
   end
  end
 end
 for name in pairs(plan.stepSurfaces) do plan.drawSurfaces[name]=nil end
 return plan
end
return M
