local encoded = require('noisemaker.catalog.definitions')

local M = {}
local effects = {}
local activeEffects = effects
local order = setmetatable({}, {__mode = 'k'})

local function decode(value)
  if type(value) ~= 'table' then return value end
  if value.__nm_type == 'null' then return require('noisemaker.compiler.values').NULL end
  if value.__nm_type == 'array' then
    local result = {}
    for i, item in ipairs(value.items) do result[i] = decode(item) end
    return result
  end
  assert(value.__nm_type == 'object', 'invalid catalog value')
  local result, keys = {}, {}
  for _, entry in ipairs(value.entries) do
    result[entry[1]] = decode(entry[2])
    keys[#keys + 1] = entry[1]
  end
  order[result] = keys
  return result
end

function M.keys(object)
  local keys = order[object]
  if keys then local result={};for i,key in ipairs(keys) do result[i]=key end;return result end
  if type(object) == 'table' and rawget(object, '__nm_order') then
    return require('noisemaker.compiler.values').keys(object)
  end
  keys = {}
  for key in pairs(object or {}) do if key ~= '__nm_order' then keys[#keys + 1] = key end end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  return keys
end

function M.orderedObject()
  local object={}
  order[object]={}
  return object
end

function M.set(object,key,value)
  if object[key]==nil then
    local keys=order[object]
    if keys then keys[#keys+1]=key end
  end
  object[key]=value
end

function M.getEffect(name)
  return activeEffects[name]
end

function M.getAllEffects()
  return activeEffects
end

function M.withCatalog(overlay, fn)
  local previous = activeEffects
  activeEffects = overlay and overlay.effects or effects
  local results = { xpcall(fn, debug.traceback) }
  activeEffects = previous
  if not results[1] then
    error(results[2], 0)
  end
  return (unpack or table.unpack)(results, 2)
end

local function parsesAsUserEffectCall(name)
  local ok,program=pcall(function()
    local compiler=require('noisemaker.compiler.lexer')
    return require('noisemaker.compiler.parser').parse(compiler.lex('search user\n'..name..'()'))
  end)
  local chain=ok and program and program.plans and program.plans[1] and program.plans[1].chain
  return type(chain)=='table' and #chain==1 and chain[1].type=='Call' and chain[1].name==name
end

function M.registerEffect(name, definition)
  if type(name)=='table' and definition==nil then definition=name; name=nil end
  local validationDefinition=definition
  if type(definition)=='table' and definition.starter~=nil then
    if type(definition.starter)~='boolean' then
      return nil,{{stage='registration',severity='error',code='ERR_PORTABLE_DEFINITION',message='"starter" must be a boolean'}}
    end
    validationDefinition={}
    for key,value in pairs(definition) do
      if key~='starter' then validationDefinition[key]=value end
    end
  end
  local errors=require('noisemaker.catalog.effect_validator').validateEffectDefinition(validationDefinition)
  if #errors>0 then
    local diagnostics={}
    for _,message in ipairs(errors) do diagnostics[#diagnostics+1]={stage='registration',severity='error',code='ERR_PORTABLE_DEFINITION',message=message} end
    return nil,diagnostics
  end
  local namespace=definition.namespace or 'user'
  local func=definition.func
  if type(func)~='string' or not func:match('^[A-Za-z_][A-Za-z0-9_]*$') then
    return nil,{{stage='registration',severity='error',code='ERR_PORTABLE_FUNCTION',message='Portable effect func must be a DSL identifier'}}
  end
  -- A `search user` program must be able to call func() as an effect: keywords, surface
  -- references (o1, s1, vol2, ...) and calls the parser turns into other nodes (osc, midi,
  -- audio, read, read3d, from) cannot be called, as upstream registerPortableEffect checks.
  if not parsesAsUserEffectCall(func) then
    return nil,{{stage='registration',severity='error',code='ERR_PORTABLE_FUNCTION',message='reserved func '..func}}
  end
  if definition.paramAliases~=nil then
    return nil,{{stage='registration',severity='error',code='ERR_PORTABLE_DEFINITION',message='paramAliases is no longer supported'}}
  end
  if type(definition)=='table' and definition.format=='noisemaker-portable-effect' and type(definition.passes)=='table' and #definition.passes==0 and next(definition.passes)~=nil then
    local normalized={}
    for key,value in pairs(definition) do normalized[key]=value end
    local passArray={}
    for _,passName in ipairs(M.keys(definition.passes)) do
      local pass=definition.passes[passName]
      if type(pass)=='table' then
        local copyPass={}
        for k,v in pairs(pass) do copyPass[k]=v end
        if copyPass.name==nil then copyPass.name=passName end
        passArray[#passArray+1]=copyPass
      end
    end
    normalized.passes=passArray
    definition=normalized
  end
  for _,pass in ipairs(definition.passes or {}) do
    local shaders=definition.shaders and definition.shaders[pass.program]
    if not shaders or not (type(shaders.glsl)=='string' and shaders.glsl~='' or
      type(shaders.vertex)=='string' and shaders.vertex~='' and type(shaders.fragment)=='string' and shaders.fragment~='') then
      return nil,{{stage='registration',severity='error',code='ERR_PORTABLE_GLSL_REQUIRED',
        message='Portable effect program '..tostring(pass.program)..' requires GLSL source'}}
    end
  end
  local primary=name or namespace .. '.' .. func
  effects[primary]=definition
  effects[namespace .. '.' .. func]=definition
  effects[namespace .. '/' .. (definition.name or func)]=definition
  effects[func]=definition
  return true
end

function M.unregisterEffect(name)
  local exists = effects[name] ~= nil
  effects[name] = nil
  return exists
end

function M.attachShaders(name, shaders)
  local effect = effects[name]
  if not effect then return nil, 'unknown effect: ' .. tostring(name) end
  effect.shaders = shaders
  return true
end

for _, entry in ipairs(encoded.entries) do
  local id, definition = entry[1], decode(entry[2])
  if definition.format=='noisemaker-portable-effect' and definition.version==2 and definition.starter==false then
    definition.starter=nil
    for i=#order[definition],1,-1 do
      if order[definition][i]=='starter' then table.remove(order[definition],i) end
    end
  end
  local namespace, name = id:match('^([^/]+)/(.+)$')
  local func = definition.func
  effects[id] = definition
  effects[namespace .. '.' .. name] = definition
  if func then
    effects[func] = definition
    effects[namespace .. '.' .. func] = definition
  end
end

return M
