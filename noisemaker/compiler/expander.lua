local registry = require('noisemaker.catalog.registry')
local values = require('noisemaker.compiler.values')
local M = {}
local NULL = values.NULL
local UNDEFINED = values.UNDEFINED

local BLIT_FRAGMENT = [[#version 300 es
            precision highp float;
            in vec2 v_texCoord;
            uniform sampler2D src;
            out vec4 fragColor;
            void main() {
                fragColor = texture(src, v_texCoord);
            }]]
local BLIT_WGSL = '\n' .. [[
            struct FragmentInput {
                @builtin(position) position: vec4<f32>,
                @location(0) uv: vec2<f32>,
            }

            @group(0) @binding(0) var src: texture_2d<f32>;
            @group(0) @binding(1) var srcSampler: sampler;

            @fragment
            fn main(in: FragmentInput) -> @location(0) vec4<f32> {
                let uv = vec2<f32>(in.uv.x, 1.0 - in.uv.y);
                return textureSample(src, srcSampler, uv);
            }
        ]]

local function clone(value)
  if type(value) ~= 'table' or value == NULL or value == UNDEFINED then return value end
  local result = {}
  for k, v in pairs(value) do result[k] = clone(v) end
  return result
end

local function assign(target, source)
  for k, v in pairs(source or {}) do target[k] = clone(v) end
  return target
end

local function starts(value, prefix)
  return type(value) == 'string' and value:sub(1, #prefix) == prefix
end

local function surface(value)
  return type(value) == 'string' and value:match('^(o[0-7])$') or
    type(value) == 'string' and value:match('^(vol[0-7])$') or
    type(value) == 'string' and value:match('^(geo[0-7])$') or
    type(value) == 'string' and value:match('^(xyz[0-7])$') or
    type(value) == 'string' and value:match('^(vel[0-7])$') or
    type(value) == 'string' and value:match('^(rgba[0-7])$')
end

-- Compiled control-flow plan type -> DSL keyword
local controlFlowKeywords = {Branch='if', Break='break', Continue='continue', Return='return'}
local textureArgKinds = {temp=true,output=true,source=true,feedback=true,vol=true,geo=true,xyz=true,vel=true,rgba=true,pipeline=true}
local particleTextures={global_xyz=true,global_vel=true,global_rgba=true,global_points_trail=true,global_life_data=true}
-- Upstream /^global_(xyz|vel|rgba|points_trail|life_data|[a-z]+_base_color)$/: the shared particle
-- state and each behavior's global_<behavior>_base_color.
local function particleTexture(name)
  return type(name)=='string' and (particleTextures[name] or name:match('^global_[a-z]+_base_color$')~=nil) or false
end
local function textureArg(value)
  return type(value) == 'table' and textureArgKinds[value.kind] == true
end

local function ordered(object)
  return registry.keys(object or {})
end

local function argumentValue(arg)
  if type(arg)=='table' and arg ~= NULL and arg.value ~= nil then return arg.value end
  return arg
end

local function firstDefined(...)
  for i=1,select('#',...) do
    local value=select(i,...)
    if value~=nil then return value end
  end
  return nil
end

local function ensureBlit(programs)
  if programs.blit then return end
  programs.blit = {fragment=BLIT_FRAGMENT,wgsl=BLIT_WGSL,fragmentEntryPoint='main'}
end

local function enumValue(path)
  if type(path) ~= 'string' then return path end
  local namespace,func,param,choice = path:match('^([^.]+)%.([^.]+)%.([^.]+)%.([^.]+)$')
  local effect = namespace and registry.getEffect(namespace .. '.' .. func)
  local definition = effect and effect.globals and effect.globals[param]
  local paletteName=path:match('^palette%.([^.]+)$')
  if paletteName then return require('noisemaker.catalog.palettes').names[paletteName] or path end
  return definition and definition.choices and definition.choices[choice] or path
end

local function resolveGlobal(name)
  if name == 'none' then return 'none' end
  if starts(name,'global_') then return name end
  if surface(name) then return 'global_' .. name end
  return name
end

local function elementStateKey(id, op)
  return 'id_' .. id .. '@' .. op
end
M.elementStateKey = elementStateKey

local function elementIdentity(step)
  local id=type(step.args and step.args._id)=='string' and not step.idDuplicate and step.args._id or nil
  if id and step.idScope then return step.idScope .. '/' .. id end
  return id
end

local function vec3UniformRange(def)
  local function components(bound)
    local function finite(value)
      return type(value)=='number' and value==value and value~=math.huge and value~=-math.huge
    end
    if finite(bound) then return {bound,bound,bound} end
    if type(bound)=='table' and #bound==3 and finite(bound[1]) and finite(bound[2]) and finite(bound[3]) then
      return {bound[1],bound[2],bound[3]}
    end
  end
  local min,max=components(def.min),components(def.max)
  if min and max then return {type='vec3',min=min,max=max} end
end

local GROUP_OWNER_ROLES = {owner=true, writer=true, ['host-filled']=true}

local LEGACY_PARTICLE_SHARED = {global_xyz=true, global_vel=true, global_rgba=true}

local function builtInCooperatingGroups(effect)
  if not effect then return nil end
  if type(effect.cooperatingGroups) == 'table' then return effect.cooperatingGroups end
  -- Legacy 1.x fallback applies only to definitions predating v2 metadata in points/render.
  if effect.tiling ~= nil or effect.loopLevel ~= nil or effect.format ~= nil then
    return nil
  end
  local ns = effect.namespace
  if ns ~= 'points' and ns ~= 'render' then
    return nil
  end

  local readGlobals, writeGlobals = {}, {}
  for name in pairs(effect.textures or {}) do
    if starts(name, 'global_') then writeGlobals[name] = true end
  end
  for _, outField in ipairs({'outputXyz', 'outputVel', 'outputRgba'}) do
    local outName = effect[outField]
    if type(outName) == 'string' and starts(outName, 'global_') then writeGlobals[outName] = true end
  end
  for _, passDef in ipairs(effect.passes or {}) do
    for _, ref in pairs(passDef.inputs or {}) do
      if type(ref) == 'string' and starts(ref, 'global_') then readGlobals[ref] = true end
    end
    for _, ref in pairs(passDef.outputs or {}) do
      if type(ref) == 'string' and starts(ref, 'global_') then writeGlobals[ref] = true end
    end
  end
  local allGlobals = {}
  for name in pairs(readGlobals) do allGlobals[name] = true end
  for name in pairs(writeGlobals) do allGlobals[name] = true end

  local groups = {}

  local particleRes = {}
  local hasParticle, particleHasWrite = false, false
  for name in pairs(LEGACY_PARTICLE_SHARED) do
    if allGlobals[name] then
      local r, w = readGlobals[name], writeGlobals[name]
      if w then particleHasWrite = true end
      particleRes[name] = (r and w) and 'read-write' or (w and 'write' or 'read')
      hasParticle = true
    end
  end
  if hasParticle then
    local isOwner = effect.textures and effect.textures.global_xyz ~= nil
    groups[#groups + 1] = {
      group = 'particles',
      role = isOwner and 'owner' or (particleHasWrite and 'reader-writer' or 'reader'),
      resources = particleRes,
    }
  end

  if allGlobals.global_accum then
    local r, w = readGlobals.global_accum, writeGlobals.global_accum
    groups[#groups + 1] = {
      group = 'loop',
      role = w and (r and 'reader-writer' or 'writer') or 'reader',
      resources = { global_accum = (r and w) and 'read-write' or (w and 'write' or 'read') },
    }
  end

  local meshRes = {}
  local hasMesh = false
  for name in pairs(allGlobals) do
    if name:match('^global_mesh[0-7]_positions$') or name:match('^global_mesh[0-7]_normals$') then
      meshRes[name] = effect.externalMesh and 'host-filled' or 'read'
      hasMesh = true
    end
  end
  if hasMesh then
    groups[#groups + 1] = {
      group = 'mesh',
      role = effect.externalMesh and 'host-filled' or 'reader',
      resources = meshRes,
    }
  end

  return #groups > 0 and groups or nil
end

local function findCooperatingGroupResource(effect, texName)
  local groups = builtInCooperatingGroups(effect)
  if type(groups) ~= 'table' then return nil end
  for _, entry in ipairs(groups) do
    if type(entry) == 'table' and type(entry.resources) == 'table' and entry.resources[texName] ~= nil then
      return {group=entry.group, role=entry.role, resourceRole=entry.resources[texName]}
    end
  end
  return nil
end

local function collectChainCooperatingGroups(chain, chainScopeId)
  local groups = {}
  for _, step in ipairs(chain or {}) do
    if not step.builtin and not (step.args and step.args._skip == true) then
      local effect = registry.getEffect(step.op)
      local decls = builtInCooperatingGroups(effect)
      if type(decls) == 'table' then
        local identity = elementIdentity(step)
        local stateKey = identity and elementStateKey(identity, step.op) or nil
        for _, entry in ipairs(decls) do
          if type(entry) == 'table' and entry.group and entry.group ~= 'particles' then
            local existing = groups[entry.group]
            local isOwner = GROUP_OWNER_ROLES[entry.role] == true
            if not existing then
              groups[entry.group] = {
                group=entry.group,
                scopeId=(isOwner and stateKey) or chainScopeId,
                ownerStep=isOwner and step.temp or nil,
                ownerOp=isOwner and step.op or nil,
                ownerIdentity=isOwner and identity or nil,
                ownerKey=isOwner and stateKey or nil,
              }
            elseif isOwner and existing.ownerStep == nil then
              if stateKey then existing.scopeId = stateKey end
              existing.ownerStep = step.temp
              existing.ownerOp = step.op
              existing.ownerIdentity = identity
              existing.ownerKey = stateKey
            end
          end
        end
      end
    end
  end
  return groups
end

-- Find globals deliberately shared by different effects in a chain (1.x legacy mode).
local function collectGlobalTextureUsers(chain)
  local users = {}
  local effects = {}
  for _, step in ipairs(chain or {}) do
    if not step.builtin and not (step.args and step.args._skip == true) then
      local effect = registry.getEffect(step.op)
      if effect then effects[effect] = true end
    end
  end
  for effect in pairs(effects) do
    local refs = {}
    local function addRef(ref) if ref ~= nil then refs[#refs+1] = ref end end
    for name in pairs(effect.textures or {}) do addRef(name) end
    for name in pairs(effect.textures3d or {}) do addRef(name) end
    for _, spec in pairs(effect.globals or {}) do addRef(spec and spec.default or nil) end
    addRef(effect.outputTex); addRef(effect.outputTex3d); addRef(effect.outputGeo)
    addRef(effect.outputXyz); addRef(effect.outputVel); addRef(effect.outputRgba)
    for _, passDef in ipairs(effect.passes or {}) do
      for _, ref in pairs(passDef.inputs or {}) do addRef(ref) end
      for _, ref in pairs(passDef.outputs or {}) do addRef(ref) end
    end
    for _, ref in ipairs(refs) do
      if type(ref) == 'string' and starts(ref, 'global_') then
        local entry = users[ref]
        if not entry then entry = {count=0, seen={}}; users[ref] = entry end
        if not entry.seen[effect] then entry.seen[effect] = true; entry.count = entry.count + 1 end
      end
    end
  end
  return users
end

function M.expand(compilation, options)
  options = options or {}
  local shaders=type(compilation.shaders)=='table' and compilation.shaders.value or compilation.shaders
  local legacy1x=type(shaders)=='string' and shaders:match('^1')~=nil or false
  local passes, errors, programs, textureSpecs, textureMap = {}, {}, {}, {}, {}
  local elementKeys, stepStateKeys, cooperatingBindings = {}, {}, values.array()
  local mediaSteps, mediaStepIds = {}, {}
  local writtenVolumes, readVolumes, exportedTextures = {}, {}, {}
  local lastWrittenSurface
  local function addBlit(id, input, output, nodeId, stepIndex)
    passes[#passes+1] = {id=id,program='blit',type='render',inputs={src=input},outputs={color=output},uniforms={}}
    local pass = passes[#passes]
    if nodeId then pass.nodeId=nodeId; pass.stepIndex=stepIndex end
    ensureBlit(programs)
  end
  for planIndex, plan in ipairs(compilation.plans or {}) do repeat
    -- Branch, Break, Continue and Return plans have no chain. The parser and validator
    -- accept them, but the runtime does not execute them.
    if type(plan.chain) ~= 'table' then
      errors[#errors+1]={message="The runtime does not yet execute control flow ('" .. (controlFlowKeywords[plan.type] or tostring(plan.type)) .. "')"}
      break
    end
    local current = {input=nil,input3d=nil,geo=nil,xyz=nil,vel=nil,rgba=nil}
    local lastInlineWriteTarget, particleId, particleOwner
    local currentParticleHeightTex, currentParticleDiffuseTex = nil, nil
    local currentParticleFieldActive, currentParticleDiffuseActive = 0, 0
    local pipelineUniforms = {}
    local chainId = 'chain_' .. (planIndex-1)
    local volumeSizeParam = 'volumeSize_' .. chainId
    local currentVolumeSizeParam = volumeSizeParam
    local globalTextureUsers = collectGlobalTextureUsers(plan.chain)
    local chainCooperatingGroups = legacy1x and {} or collectChainCooperatingGroups(plan.chain, chainId)
    local seenEffects = {}
    local claimedPrivateGlobals = {}
    local sizeParamOwners = {} -- chain-scoped sizing param -> first node that sizes from it
    local function scopeParticle(name)
      if particleId and particleTexture(name) then return name .. '_' .. particleId end
      return name
    end
    local function passthrough(nodeId)
      local names = {input='out',input3d='out3d',geo='outGeo',xyz='outXyz',vel='outVel',rgba='outRgba'}
      for key, suffix in pairs(names) do if current[key] then textureMap[nodeId .. '_' .. suffix] = current[key] end end
    end
    for stepIndex, step in ipairs(plan.chain or {}) do
      local nodeId = 'node_' .. step.temp
      if step.builtin and step.op == '_read' then
        local tex = step.args and step.args.tex
        if tex and tex.kind == 'output' then current.input = 'global_' .. tex.name end
        textureMap[nodeId .. '_out'] = current.input
      elseif step.builtin and step.op == '_read3d' then
        local tex3d, geo = step.args and step.args.tex3d, step.args and step.args.geo
        if tex3d then current.input3d = tex3d.kind == 'vol' and 'global_' .. tex3d.name or tex3d.name end
        if geo then current.geo = 'global_' .. geo.name end
        if current.input3d then
          readVolumes[currentVolumeSizeParam] = {surface=current.input3d,writer=writtenVolumes[current.input3d]}
          pipelineUniforms.volumeSize = (writtenVolumes[current.input3d] or {}).value or 64
          pipelineUniforms[currentVolumeSizeParam] = pipelineUniforms.volumeSize
          textureMap[nodeId .. '_out3d'] = current.input3d
        end
        if current.geo then textureMap[nodeId .. '_outGeo'] = current.geo end
      elseif step.builtin and step.op == '_write' then
        local tex = step.args and step.args.tex
        if tex and current.input then
          if tex.name ~= 'none' then
            local target = 'global_' .. tex.name
            if current.input ~= target then
              addBlit(nodeId .. '_write_blit',current.input,target,nodeId,step.temp)
              lastWrittenSurface = tex.name
              lastInlineWriteTarget = {kind=tex.kind,name=tex.name}
            end
          end
          textureMap[nodeId .. '_out'] = current.input
        end
      elseif step.builtin and step.op == '_write3d' then
        local tex3d, geo = step.args and step.args.tex3d, step.args and step.args.geo
        if tex3d and tex3d.name ~= 'none' and current.input3d then
          local target = 'global_' .. tex3d.name
          exportedTextures[target] = current.input3d
          if textureSpecs[current.input3d] then textureSpecs[target]=clone(textureSpecs[current.input3d]) end
          if pipelineUniforms.volumeSize ~= nil then writtenVolumes[target]={param=currentVolumeSizeParam,value=pipelineUniforms.volumeSize} end
          if current.input3d ~= target then addBlit(nodeId .. '_write3d_vol_blit',current.input3d,target,nodeId,step.temp) end
        end
        if geo and geo.name ~= 'none' and current.geo then
          local target = 'global_' .. geo.name
          exportedTextures[target] = current.geo
          if textureSpecs[current.geo] then textureSpecs[target]=clone(textureSpecs[current.geo]) end
          if current.geo ~= target then addBlit(nodeId .. '_write3d_geo_blit',current.geo,target,nodeId,step.temp) end
        end
        passthrough(nodeId)
      elseif step.builtin and (step.op == '_subchain_begin' or step.op == '_subchain_end') then
        passthrough(nodeId)
      elseif step.args and step.args._skip == true then
        lastInlineWriteTarget = nil
        passthrough(nodeId)
      else
        lastInlineWriteTarget = nil
        local effectName = step.op
        local effect = registry.getEffect(effectName)
        if not effect then errors[#errors+1]={message="Effect '" .. tostring(effectName) .. "' not found",step=step}
        else
          local identity=elementIdentity(step)
          local stateKey=identity and elementStateKey(identity,effectName) or nil
          local localTexPrefix = stateKey or nodeId
          local elementState
          if stateKey then
            elementKeys[identity]={op=effectName,key=stateKey,state={}}
            elementState=elementKeys[identity].state
          end
          local stepRecord={op=effectName,state={}}
          stepStateKeys[tostring(step.temp)]=stepRecord
          local function recordState(name,key,own)
            if own then stepRecord.state[name]=key end
            if elementState and key:find(stateKey,1,true) then elementState[name]=key end
          end
          local function recordSharedBinding(name,group,key)
            stepRecord.shared=stepRecord.shared or {}
            if stepRecord.shared[name] then return end
            local entry={step=step.temp,op=effectName,identity=identity or NULL,
              group=group.group,role=group.role,resource=name,resourceRole=group.resourceRole,
              ownerStep=group.ownerStep or NULL,ownerOp=group.ownerOp or NULL,
              ownerIdentity=group.ownerIdentity or NULL,ownerKey=group.ownerKey or NULL,key=key}
            stepRecord.shared[name]=entry
            cooperatingBindings[#cooperatingBindings+1]=entry
          end
          local createParticles = effect.textures and effect.textures.global_xyz ~= nil
          if createParticles then
            particleId = stateKey or nodeId
            particleOwner={ownerStep=step.temp,ownerOp=effectName,ownerIdentity=identity,ownerKey=stateKey}
            current.xyz=nil; current.vel=nil; current.rgba=nil
          end
          local legacyInstanceScopeId = legacy1x and (stateKey or (seenEffects[effect] and (chainId .. '_' .. nodeId) or chainId)) or nil
          if legacy1x then seenEffects[effect] = true end
          local ownedTextures = {}
          for name in pairs(effect.textures or {}) do ownedTextures[name] = true end
          for name in pairs(effect.textures3d or {}) do ownedTextures[name] = true end
          for _, passDef in ipairs(effect.passes or {}) do
            for _, ref in pairs(passDef.outputs or {}) do ownedTextures[ref] = true end
          end
          local stepPrivateGlobalScopes = {}
          local function privateGlobalScope(texName)
            if stateKey then return stateKey end
            if stepPrivateGlobalScopes[texName] then return stepPrivateGlobalScopes[texName] end
            local scope
            if not claimedPrivateGlobals[texName] then
              claimedPrivateGlobals[texName] = nodeId
              scope = chainId
            elseif claimedPrivateGlobals[texName] == nodeId then
              scope = chainId
            else
              scope = chainId .. '_' .. nodeId
            end
            stepPrivateGlobalScopes[texName] = scope
            return scope
          end
          local function isDeclaredSharedGlobal(texName)
            return findCooperatingGroupResource(effect, texName) ~= nil
          end
          -- Read-only globals can be external uploads, whose bindings retain chain IDs under 1.x.
          local function isPrivateGlobal(texName)
            if legacy1x then
              return ownedTextures[texName] == true and (globalTextureUsers[texName] or {count=0}).count == 1
            end
            return not isDeclaredSharedGlobal(texName)
          end
          -- The first node to size private state from a param keeps the legacy
          -- chain-scoped name; any other node, of the same or another effect, gets its own.
          local function claimSizeParam(scopedParam, isPrivate)
            local owner = sizeParamOwners[scopedParam]
            if owner == nil then sizeParamOwners[scopedParam] = nodeId end
            return isPrivate and owner ~= nil and owner ~= nodeId and scopedParam .. '_' .. nodeId or scopedParam
          end
          local function resolveGlobalTex(texName)
            if legacy1x then
              local particle = scopeParticle(texName)
              if particle ~= texName then return particle end
              local scope = isPrivateGlobal(texName) and legacyInstanceScopeId or chainId
              return texName .. '_' .. scope
            end
            local groupDecl = findCooperatingGroupResource(effect, texName)
            if groupDecl then
              if groupDecl.group == 'particles' then
                local scopeId = particleId or privateGlobalScope(texName)
                local id=texName .. '_' .. scopeId
                local own=groupDecl.role=='owner' or createParticles or not particleId
                recordState(texName,id,own)
                if not own and particleOwner then
                  local binding=clone(groupDecl);assign(binding,particleOwner)
                  recordSharedBinding(texName,binding,id)
                end
                return id
              end
              local groupInfo = chainCooperatingGroups[groupDecl.group]
              local scopeId = (groupInfo and groupInfo.scopeId) or chainId
              local id=texName .. '_' .. scopeId
              local own=GROUP_OWNER_ROLES[groupDecl.role]==true
              recordState(texName,id,own)
              if not own then
                local binding=clone(groupDecl);assign(binding,groupInfo)
                recordSharedBinding(texName,binding,id)
              end
              return id
            end
            local id=texName .. '_' .. privateGlobalScope(texName)
            recordState(texName,id,true)
            return id
          end
          local function scopeChain(name)
            if starts(name,'global_') then return resolveGlobalTex(name) end
            return name
          end
          -- 2.x inline starter input binding: bind upstream 2D/3D/geo to first unset matching input.
          local inlineBoundInputs = {}
          if not legacy1x and step.inlineStarter and step.from ~= nil and step.from ~= NULL then
            local prevNodeId = 'node_' .. step.from
            local upstream2d = textureMap[prevNodeId .. '_out'] or current.input
            local upstream3d = textureMap[prevNodeId .. '_out3d'] or current.input3d
            local upstreamGeo = textureMap[prevNodeId .. '_outGeo'] or current.geo
            local authoredSet = {}
            for _, k in ipairs(step.authoredInputs or {}) do authoredSet[k] = true end
            local bound2d, bound3d, boundGeo = false, false, false
            for _, gName in ipairs(ordered(effect.globals)) do
              local gDef = effect.globals[gName]
              if gDef and not authoredSet[gName] then
                if gDef.type == 'surface' and not bound2d and upstream2d then
                  inlineBoundInputs[gName] = upstream2d; bound2d = true
                elseif gDef.type == 'volume' and not bound3d and upstream3d then
                  inlineBoundInputs[gName] = upstream3d; bound3d = true
                elseif gDef.type == 'geometry' and not boundGeo and upstreamGeo then
                  inlineBoundInputs[gName] = upstreamGeo; boundGeo = true
                end
              end
            end
          end
          -- Volume size ownership (3D producer / inline 3D starter).
          local declaresVolumeSize = effect.globals and effect.globals.volumeSize ~= nil or false
          local inheritsUpstreamVolumeSize = declaresVolumeSize and current.input3d ~= nil and not step.inlineStarter and pipelineUniforms.volumeSize ~= nil
          local ownsVolumeSize = declaresVolumeSize and not inheritsUpstreamVolumeSize
          local stepVolumeSizeParam = currentVolumeSizeParam
          if ownsVolumeSize then
            if stateKey then stepVolumeSizeParam = 'volumeSize_' .. stateKey
            else stepVolumeSizeParam = claimSizeParam(volumeSizeParam, true) end
            currentVolumeSizeParam = stepVolumeSizeParam
          end
          local function resolveSurfaceArgVal(arg)
            if arg == nil or arg == NULL then return nil end
            if type(arg) == 'table' then
              if arg.kind == 'temp' then return textureMap['node_' .. arg.index .. '_out'] end
              if arg.kind == 'pipeline' and (arg.name == 'inputTex' or arg.name == 'inputColor') then return current.input or arg.name end
              if textureArg(arg) then
                if arg.name == 'none' then return nil else return 'global_' .. arg.name end
              end
            elseif type(arg) == 'string' then
              if arg == 'none' then return nil else return resolveGlobal(arg) end
            end
            return nil
          end
          if createParticles then
            currentParticleHeightTex = nil
            currentParticleDiffuseTex = nil
            currentParticleFieldActive = 0
            currentParticleDiffuseActive = 0
            pipelineUniforms.fieldActive = nil
            pipelineUniforms.diffuseActive = nil
            local heightResolved = inlineBoundInputs.heightTex or (step.args and step.args.heightTex ~= nil and resolveSurfaceArgVal(step.args.heightTex) or nil)
            if heightResolved then currentParticleHeightTex = heightResolved; currentParticleFieldActive = 1 end
            local diffuseResolved = inlineBoundInputs.diffuseTex or (step.args and step.args.diffuseTex ~= nil and resolveSurfaceArgVal(step.args.diffuseTex) or nil)
            if diffuseResolved then currentParticleDiffuseTex = diffuseResolved; currentParticleDiffuseActive = 1 end
          end
          local defines,defineOrder = {},{}
          local globalNames=ordered(effect.globals)
          table.sort(globalNames)
          for _, name in ipairs(globalNames) do
            local def = effect.globals[name]
            if def and def.define then
              local arg = step.args and step.args[name]
              local value
              if arg ~= nil then value=argumentValue(arg) else value=def.default end
              if def.type == 'member' then value = enumValue(value) end
              if value ~= nil and value ~= NULL then defines[def.define] = value; defineOrder[#defineOrder+1]=def.define end
            end
          end
          local suffix = ''
          for _, name in ipairs(defineOrder) do suffix = suffix .. '__' .. name .. '_' .. values.toJSString(defines[name]) end
          local shaders = (options.shaderOverrides or {})[step.temp] or effect.shaders
          if not shaders then
            local catalog = options.shaderCatalog
            if not catalog then
              local ok, defaultCat = pcall(require,'noisemaker.shaders.catalog')
              if ok then catalog = defaultCat end
            end
            if catalog and catalog.get then
              shaders = {}
              local effectId = (effect.namespace or effectName:match('^([^.]+)%.')) .. '/' .. effect.func
              for _, pass in ipairs(effect.passes or {}) do
                if pass.program and not shaders[pass.program] then
                  local source, shErr = catalog.get(effectId,pass.program)
                  if source then
                    local upstream = {}
                    if source.glsl then upstream.glsl=source.glsl end
                    if source.vert then upstream.vertex=source.vert end
                    if source.frag then upstream.fragment=source.frag end
                    shaders[pass.program] = upstream
                  elseif options.strictLegacyShaders then
                    errors[#errors+1]={code=shErr and shErr.code or 'ERR_MISSING_LEGACY_SHADER',
                      message=shErr and shErr.message or ('Missing legacy shader '..effectId..'/'..pass.program), step=step}
                  end
                end
              end
            end
          end
          for _, programName in ipairs(ordered(shaders)) do
            local key = nodeId .. '_' .. programName .. suffix
            local program = clone(shaders[programName])
            if not legacy1x then
              for _, stage in ipairs({'glsl','vertex','fragment'}) do
                if type(program[stage])=='string' then
                  local expanded, includeError=require('noisemaker.shaders.includes').expand(program[stage])
                  if expanded then program[stage]=expanded
                  else errors[#errors+1]={code=includeError.code,message=includeError.detail,step=step} end
                end
              end
            end
            local layout = effect.uniformLayouts and effect.uniformLayouts[programName] or effect.uniformLayout
            program.uniformLayout=layout and clone(layout) or UNDEFINED
            program.defines=clone(defines)
            programs[key]=program
          end
          local scopedParams = {}
          for _, texName in ipairs(ordered(effect.textures)) do
            local spec = effect.textures[texName]
            local isSharedParticle = legacy1x and particleTexture(texName)
              or (not legacy1x and (function()
                local g = findCooperatingGroupResource(effect, texName)
                return g ~= nil and g.group == 'particles'
              end)())
            local particle = isSharedParticle and particleId or nil
            local global = starts(texName,'global_')
            local id = global and resolveGlobalTex(texName) or (localTexPrefix .. '_' .. texName)
            if not global then recordState(texName,id,true)
            elseif legacy1x then
              recordState(texName,id,particle and createParticles or not particle and isPrivateGlobal(texName))
            end
            local resolved = clone(spec)
            for _, axis in ipairs({'width','height'}) do
              local dim = resolved[axis]
              if type(dim)=='table' and dim ~= NULL then
                local field = dim.param and 'param' or dim.screenDivide and 'screenDivide'
                if field then
                  local original = dim[field]
                  local scope = particle or chainId
                  local isPrivateTex = not global or isPrivateGlobal(texName)
                  local inheritsEmitterStateSize = (
                    field == 'param' and original == 'stateSize' and particleId ~= nil and not createParticles and
                    (legacy1x and (not global) or (not legacy1x))
                  )
                  local scoped
                  if original == 'volumeSize' then scoped = stepVolumeSizeParam
                  elseif inheritsEmitterStateSize then scoped = original .. '_' .. particleId
                  elseif stateKey and isPrivateTex and not (field == 'param' and dim.inherit) then
                    scoped = original .. '_' .. stateKey
                  else
                    local scopedParam = original .. '_' .. scope
                    if particle or (field == 'param' and dim.inherit) then scoped = scopedParam
                    else scoped = claimSizeParam(scopedParam, isPrivateTex) end
                  end
                  dim[field] = scoped
                  if not (field=='param' and dim.inherit) then
                    local own
                    if field=='param' and original=='volumeSize' then own=ownsVolumeSize
                    elseif inheritsEmitterStateSize then own=createParticles
                    elseif particle then own=createParticles
                    else own=isPrivateTex end
                    recordState(original,scoped,own)
                  end
                  if not (field == 'param' and dim.inherit) and (legacy1x or not inheritsEmitterStateSize) then scopedParams[original] = scoped end
                end
              end
            end
            textureSpecs[id]=resolved
          end
          for _, texName in ipairs(ordered(effect.textures3d)) do
            local id = starts(texName,'global_') and scopeChain(texName) or (localTexPrefix .. '_' .. texName)
            if not starts(texName,'global_') then recordState(texName,id,true)
            elseif legacy1x then recordState(texName,id,isPrivateGlobal(texName)) end
            local spec=clone(effect.textures3d[texName]); spec.is3D=true; textureSpecs[id]=spec
          end
          if step.from ~= nil and step.from ~= NULL then current.input=textureMap['node_' .. step.from .. '_out'] end
          local colorControlled = {}
          local stepColorModeUniforms = {}
          local function isParticleForwardedFlag(gName, uName)
            return particleId ~= nil and ((gName == 'heightTex' and uName == 'fieldActive') or (gName == 'diffuseTex' and uName == 'diffuseActive'))
          end
          local function isExplicitSurfaceArg(paramName)
            if inlineBoundInputs[paramName] ~= nil then return true end
            if not step.args or step.args[paramName] == nil then return false end
            local rawKw = step.rawKwargs
            if rawKw and rawKw[paramName] ~= nil then return true end
            if rawKw and effect.paramAliases then
              for alias, canonical in pairs(effect.paramAliases) do
                if canonical == paramName and rawKw[alias] ~= nil then return true end
              end
            end
            local gDef = effect.globals and effect.globals[paramName]
            local arg = step.args[paramName]
            local defVal = gDef and gDef.default
            if defVal == 'none' then
              return not (arg == 'none' or (type(arg) == 'table' and arg.name == 'none'))
            end
            if defVal == 'inputTex' or defVal == 'inputColor' then
              return not (arg == defVal or (type(arg) == 'table' and arg.kind == 'pipeline' and arg.name == defVal))
            end
            return true
          end
          local function shouldInheritParticleSurface(paramName)
            return particleId ~= nil and not createParticles and
              (paramName == 'heightTex' or paramName == 'diffuseTex') and
              effect.globals and effect.globals[paramName] and effect.globals[paramName].type == 'surface' and
              not isExplicitSurfaceArg(paramName)
          end
          local inheritsUpstreamStateSize = (not legacy1x) and particleId ~= nil and (not createParticles) and pipelineUniforms.stateSize ~= nil
          for _, argName in ipairs(ordered(effect.globals)) do
            local def=effect.globals[argName]
            local resetOwnVolumeSize = def.uniform == 'volumeSize' and ownsVolumeSize
            local resetOwnStateSize = (not legacy1x) and def.uniform == 'stateSize' and createParticles
            if def.uniform and def.default ~= nil and (resetOwnVolumeSize or resetOwnStateSize or pipelineUniforms[def.uniform] == nil) then
              pipelineUniforms[def.uniform] = def.type == 'member' and enumValue(def.default) or clone(def.default)
            end
            if def.type == 'surface' and def.colorModeUniform then
              if inlineBoundInputs[argName] ~= nil then
                stepColorModeUniforms[def.colorModeUniform] = 1
                if not isParticleForwardedFlag(argName, def.colorModeUniform) then pipelineUniforms[def.colorModeUniform] = 1 end
                colorControlled[def.colorModeUniform] = true
              elseif shouldInheritParticleSurface(argName) then
                if argName == 'heightTex' and def.colorModeUniform == 'fieldActive' then
                  stepColorModeUniforms.fieldActive = currentParticleFieldActive
                  colorControlled.fieldActive = true
                elseif argName == 'diffuseTex' and def.colorModeUniform == 'diffuseActive' then
                  stepColorModeUniforms.diffuseActive = currentParticleDiffuseActive
                  colorControlled.diffuseActive = true
                end
              elseif not step.args or step.args[argName] == nil then
                local activeVal = def.default == 'none' and 0 or 1
                stepColorModeUniforms[def.colorModeUniform] = activeVal
                if not isParticleForwardedFlag(argName, def.colorModeUniform) then pipelineUniforms[def.colorModeUniform] = activeVal end
              end
            end
          end
          for argName,arg in pairs(step.args or {}) do
            local globalDef=effect.globals and effect.globals[argName]
            if textureArg(arg) and globalDef and globalDef.colorModeUniform and not shouldInheritParticleSurface(argName) and inlineBoundInputs[argName] == nil then
              local activeVal = arg.name == 'none' and 0 or 1
              stepColorModeUniforms[globalDef.colorModeUniform] = activeVal
              if not isParticleForwardedFlag(argName, globalDef.colorModeUniform) then pipelineUniforms[globalDef.colorModeUniform] = activeVal end
              colorControlled[globalDef.colorModeUniform]=true
            end
          end
          for argName,arg in pairs(step.args or {}) do
            if argName~='_id' and argName~='_seed' and argName~='_drawOp' and not textureArg(arg) then
              local globalDef=effect.globals and effect.globals[argName]
              local uniform=globalDef and globalDef.uniform or argName
              if not colorControlled[uniform] and not (uniform=='volumeSize' and inheritsUpstreamVolumeSize) and not (uniform=='stateSize' and inheritsUpstreamStateSize) then
                pipelineUniforms[uniform]=clone(argumentValue(arg))
              end
            end
          end
          local conditional={}
          for _, passDef in ipairs(effect.passes or {}) do
            for _, mode in ipairs({'runIf','skipIf'}) do
              for _, condition in ipairs(passDef.conditions and passDef.conditions[mode] or {}) do conditional[condition.uniform]=true end
            end
          end
          for passNumber, passDef in ipairs(effect.passes or {}) do
            local programName=nodeId .. '_' .. tostring(passDef.program) .. suffix
            if passDef.defines then
              local passSuffix=''
              local passDefineNames=ordered(passDef.defines)
              table.sort(passDefineNames)
              for _, name in ipairs(passDefineNames) do passSuffix=passSuffix .. '__' .. name .. '_' .. values.toJSString(passDef.defines[name]) end
              local base=programs[programName]
              programName=programName .. passSuffix
              if base and not programs[programName] then
                programs[programName]=clone(base)
                programs[programName].defines=assign(clone(defines),passDef.defines)
              end
            end
            local pass={id=nodeId .. '_pass_' .. (passNumber-1),program=programName,
              inputs=registry.orderedObject(),outputs=registry.orderedObject(),uniforms={},
              effectKey=effectName,effectFunc=effect.func or effectName,effectNamespace=effect.namespace or NULL,nodeId=nodeId,stepIndex=step.temp}
            if stateKey then pass.stateId=stateKey end
            for _, field in ipairs({'entryPoint','drawMode','drawBuffers','count','countUniform','repeat','blend','conditions',
              'workgroups','storageBuffers','storageTextures','name','type','clear','viewport','samplerTypes'}) do
              if passDef[field] ~= nil then pass[field]=clone(passDef[field]) else pass[field]=UNDEFINED end
            end
            if current.input3d and pipelineUniforms.volumeSize ~= nil and not ownsVolumeSize then pass.inheritsVolumeSize=true end
            if inheritsUpstreamStateSize then pass.inheritsStateSize=true end
            pass.uniforms=clone(pipelineUniforms)
            for k, v in pairs(stepColorModeUniforms) do pass.uniforms[k] = v end
            if effect.globals then
              pass.uniformSpecs={}
              for _, argName in ipairs(ordered(effect.globals)) do
                local def=effect.globals[argName]
                if def.uniform and def.default ~= nil and pass.uniforms[def.uniform]==nil then
                  local value=def.type=='member' and enumValue(def.default) or clone(def.default)
                  pass.uniforms[def.uniform]=value; pipelineUniforms[def.uniform]=value
                end
                local uniform=def.uniform or argName
                if (def.type=='float' or def.type=='int') and not def.choices then
                  pass.uniformSpecs[uniform]={type=def.type,min=def.min or 0,max=def.max or 100}
                elseif def.type=='int' and def.choices then
                  local spec={type='int'}
                  if conditional[uniform] then spec.legacyRound=true end
                  if type(def.min)=='number' and type(def.max)=='number' then spec.min=def.min; spec.max=def.max end
                  if not legacy1x or conditional[uniform] then pass.uniformSpecs[uniform]=spec end
                elseif def.type=='vec3' then
                  local range=vec3UniformRange(def)
                  if range then pass.uniformSpecs[uniform]=range end
                end
              end
            end
            for argName,arg in pairs(step.args or {}) do
              if argName~='_id' and argName~='_seed' and argName~='_drawOp' and not textureArg(arg) then
                local globalDef=effect.globals and effect.globals[argName]
                local uniform=globalDef and globalDef.uniform or argName
                local controlled=false
                for _, def in pairs(effect.globals or {}) do if def.colorModeUniform==uniform then controlled=true end end
                if not controlled and not (uniform=='volumeSize' and inheritsUpstreamVolumeSize) and not (uniform=='stateSize' and inheritsUpstreamStateSize) then
                  local value=clone(argumentValue(arg))
                  pass.uniforms[uniform]=value; pipelineUniforms[uniform]=value
                end
              end
            end
            for uniform, globalRef in pairs(passDef.uniforms or {}) do
              if type(globalRef)=='number' then pass.uniforms[uniform]=globalRef
              else
                if globalRef ~= uniform then
                  pass.uniformAliases=pass.uniformAliases or {}; pass.uniformAliases[uniform]=globalRef
                  local gdef=effect.globals and effect.globals[globalRef]
                  local existing=pass.uniformSpecs and pass.uniformSpecs[(gdef and gdef.uniform) or globalRef]
                  if existing and gdef and (gdef.type=='vec3' or (gdef.type=='int' and not pass.uniformSpecs[uniform])) then
                    pass.uniformSpecs[uniform]=existing
                  end
                end
                local def=effect.globals and effect.globals[globalRef]
                local value=firstDefined(pipelineUniforms[uniform],pipelineUniforms[globalRef],def and def.default)
                if value ~= nil then pass.uniforms[uniform]=def and def.type=='member' and enumValue(value) or clone(value) end
              end
            end
            for argName,globalDef in pairs(effect.globals or {}) do
              if globalDef.type=='palette' then
                local uniform=globalDef.uniform or argName
                local index=pass.uniforms[uniform]
                local palette=type(index)=='number' and require('noisemaker.catalog.palettes')[index] or nil
                if palette then
                  for name,value in pairs(palette) do
                    if pass.uniforms[name]~=nil then
                      pass.uniforms[name]=clone(value)
                      pipelineUniforms[name]=clone(value)
                    end
                  end
                end
              end
            end
            for _, uniform in ipairs(ordered(passDef.inputs)) do
              local texRef=passDef.inputs[uniform]
              local bound
              if texRef=='inputTex' or texRef:match('^o[0-7]') then bound=current.input or texRef
              elseif texRef=='inputTex3d' then bound=current.input3d or texRef
              elseif texRef=='inputGeo' then bound=current.geo or texRef
              elseif texRef=='inputXyz' then bound=current.xyz or texRef
              elseif texRef=='inputVel' then bound=current.vel or texRef
              elseif texRef=='inputRgba' then bound=current.rgba or texRef
              elseif texRef=='noise' then bound='global_noise'
              elseif texRef=='midiNoteGrid' then bound='midiNoteGrid'
              elseif texRef=='feedback' or texRef=='selfTex' then
                bound=plan.write and plan.write~=NULL and 'global_' .. plan.write.name or current.input or 'global_inputTex'
              elseif effect.externalTexture and texRef==effect.externalTexture then
                bound = stateKey and (stateKey .. '_' .. texRef) or (texRef .. '_step_' .. step.temp)
                recordState(texRef,bound,true)
                if not mediaStepIds[bound] then mediaStepIds[bound]=true; mediaSteps[#mediaSteps+1]={textureId=bound,uniform=uniform,stepIndex=step.temp,effect=effectName} end
              elseif inlineBoundInputs[texRef] ~= nil then
                bound = inlineBoundInputs[texRef]
              elseif shouldInheritParticleSurface(texRef) and ((texRef == 'heightTex' and currentParticleHeightTex) or (texRef == 'diffuseTex' and currentParticleDiffuseTex)) then
                bound = texRef == 'heightTex' and currentParticleHeightTex or currentParticleDiffuseTex
              elseif step.args and step.args[texRef] ~= nil then
                local arg=step.args[texRef]
                if arg ~= NULL then
                  if type(arg)=='table' and arg.kind=='temp' then bound=textureMap['node_' .. arg.index .. '_out']
                  elseif type(arg)=='table' and arg.kind=='pipeline' and (arg.name=='inputTex' or arg.name=='inputColor') then bound=current.input or arg.name
                  elseif textureArg(arg) then bound=arg.name=='none' and 'none' or 'global_' .. arg.name
                  elseif type(arg)=='string' then bound=resolveGlobal(arg) end
                end
              elseif effect.globals and effect.globals[texRef] and effect.globals[texRef].default ~= nil then
                local default=effect.globals[texRef].default
                if default=='none' then bound='none'
                elseif default=='inputTex' or default=='inputColor' then bound=current.input or default
                elseif surface(default) then bound='global_' .. default
                elseif starts(default,'global_') then bound=scopeChain(default)
                else bound=default end
              elseif starts(texRef,'global_') then bound=scopeChain(texRef)
              elseif texRef=='outputTex' then bound=nodeId .. '_out'
              else bound=localTexPrefix .. '_' .. texRef end
              if bound ~= nil then registry.set(pass.inputs,uniform,bound) end
            end
            for _, attachment in ipairs(ordered(passDef.outputs)) do
              local texRef=passDef.outputs[attachment]
              local id
              if texRef=='outputTex' then
                local lastStep=stepIndex==#plan.chain and passNumber==#effect.passes
                if lastStep and plan.write and plan.write~=NULL then
                  id='global_' .. plan.write.name; lastWrittenSurface=plan.write.name
                else id=nodeId .. '_out' end
                textureMap[nodeId .. '_out']=id
              elseif texRef=='outputTex3d' then id=nodeId .. '_out3d'; textureMap[id]=id
              elseif texRef=='outputXyz' then id=nodeId .. '_outXyz'; textureMap[id]=id
              elseif texRef=='outputVel' then id=nodeId .. '_outVel'; textureMap[id]=id
              elseif texRef=='outputRgba' then id=nodeId .. '_outRgba'; textureMap[id]=id
              elseif texRef=='inputTex3d' then id=current.input3d or nodeId .. '_inputTex3d'
              elseif texRef=='inputGeo' then id=current.geo or nodeId .. '_inputGeo'
              elseif texRef=='inputXyz' then id=current.xyz or nodeId .. '_inputXyz'
              elseif texRef=='inputVel' then id=current.vel or nodeId .. '_inputVel'
              elseif texRef=='inputRgba' then id=current.rgba or nodeId .. '_inputRgba'
              elseif starts(texRef,'global_') then id=scopeChain(texRef)
              elseif starts(texRef,'feedback_') then id=texRef
              else id=localTexPrefix .. '_' .. texRef end
              registry.set(pass.outputs,attachment,id)
            end
            for original,scoped in pairs(scopedParams) do
              if pass.uniforms[original] ~= nil then pass.uniforms[scoped]=pass.uniforms[original]; pipelineUniforms[scoped]=pass.uniforms[original] end
            end
            if next(scopedParams) then pass.scopedParams=clone(scopedParams) end
            passes[#passes+1]=pass
          end
          current.input=textureMap[nodeId .. '_out']
          if effect.outputTex and not current.input then
            if effect.outputTex=='inputTex' then current.input=step.from~=NULL and textureMap['node_' .. step.from .. '_out'] or nil
            else current.input=starts(effect.outputTex,'global_') and scopeChain(effect.outputTex) or (localTexPrefix .. '_' .. effect.outputTex) end
            textureMap[nodeId .. '_out']=current.input
          end
          for key,suffix in pairs({input3d='out3d',xyz='outXyz',vel='outVel',rgba='outRgba'}) do
            current[key]=textureMap[nodeId .. '_' .. suffix] or current[key]
          end
          local outputs={input3d={'outputTex3d','out3d','inputTex3d'},geo={'outputGeo','outGeo','inputGeo'},
            xyz={'outputXyz','outXyz','inputXyz'},vel={'outputVel','outVel','inputVel'},rgba={'outputRgba','outRgba','inputRgba'}}
          for key,meta in pairs(outputs) do
            local named=effect[meta[1]]
            if named and not textureMap[nodeId .. '_' .. meta[2]] then
              if named~=meta[3] then current[key]=starts(named,'global_') and scopeChain(named) or (localTexPrefix .. '_' .. named) end
              if current[key] then textureMap[nodeId .. '_' .. meta[2]]=current[key] end
            end
          end
        end
      end
    end
    if plan.write and plan.write~=NULL and current.input then
      local outName=plan.write.name or plan.write
      lastWrittenSurface=outName
      local already=lastInlineWriteTarget and lastInlineWriteTarget.kind=='output' and lastInlineWriteTarget.name==outName
      if not already then
        local target='global_' .. outName
        if current.input~=target then addBlit('final_blit_' .. outName,current.input,target) end
      end
    end
  until true end
  for id, source in pairs(exportedTextures) do if textureSpecs[source] then textureSpecs[id]=clone(textureSpecs[source]) end end
  for param, read in pairs(readVolumes) do
    local writer=read.writer or writtenVolumes[read.surface]
    if writer and writer.param~=param then
      for _, spec in pairs(textureSpecs) do
        for _, axis in ipairs({'width','height','depth'}) do
          if type(spec[axis])=='table' and spec[axis].param==param then spec[axis].param=writer.param end
        end
      end
      for _, pass in ipairs(passes) do
        if pass.uniforms[param]~=nil then
          pass.uniforms[param]=nil; pass.uniforms[writer.param]=writer.value; pass.uniforms.volumeSize=writer.value
          if pass.scopedParams and pass.scopedParams.volumeSize==param then pass.scopedParams.volumeSize=writer.param end
        end
      end
    end
  end
  local renderSurface=compilation.render and compilation.render~=NULL and compilation.render or lastWrittenSurface
  if not renderSurface then
    errors[#errors+1]={message='No render surface specified and no write() found - add render(oN) or write(oN)'}
    renderSurface=NULL
  end
  return {passes=passes,errors=errors,programs=programs,textureSpecs=textureSpecs,renderSurface=renderSurface,mediaSteps=mediaSteps,
    elementKeys=elementKeys,stepStateKeys=stepStateKeys,cooperatingBindings=cooperatingBindings}
end

return M
