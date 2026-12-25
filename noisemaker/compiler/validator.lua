local registry = require('noisemaker.catalog.registry')
local values = require('noisemaker.compiler.values')
local discreteInt = require('noisemaker.compiler.discrete_int')
local draws = require('noisemaker.compiler.draws')
local randomize = require('noisemaker.compiler.randomize')
local drawKeys = require('noisemaker.compiler.draw_keys')
local M = {}

local NULL = values.NULL
local messages = {
  S001 = 'Unknown identifier', S002 = 'Argument out of range',
  S003 = 'Variable used before assignment', S004 = 'Cannot assign null or undefined',
  S005 = 'Illegal chain structure', S006 = 'Starter chain missing write() call',
  S007 = 'Deprecated parameter alias', S008 = 'Deprecated effect', S009 = 'Too many positional arguments',
  S010 = 'Duplicate element id', S011 = 'Duplicate element id in let',
  S012 = 'Invalid random call', S013 = 'Random call not allowed here', S014 = 'Key name taken by an _id', S016 = 'Invalid integer parameter value'
}
-- Hard removal date that upstream paramAliases.js states for all parameter aliases.
local ALIAS_EOL_DATE = '2028-06-01'
local stateValues = {time=true, frame=true, mouse=true, resolution=true, seed=true, a=true,
  u1=true,u2=true,u3=true,u4=true,s1=true,s2=true,b1=true,b2=true,a1=true,a2=true,deltaTime=true}
local stateSurfaces = {time=true,frame=true,mouse=true,resolution=true,seed=true,a=true}
local stringAllow = {['text.text']=true,['text.font']=true,['text.justify']=true,['text.style']=true}

local function isValidElementId(value)
  return type(value) == 'string' and value:match('^[A-Za-z][A-Za-z0-9_]*$') ~= nil
end

local function rejectValueId(node, diagnostic)
  if type(node) == 'table' and node._id ~= nil then
    local at = (type(node._id) == 'table' and node._id.loc) and node._id or node
    diagnostic('S001', at, "_id: names a chain element, and a 'read()' or 'read3d()' passed as a value is not one")
  end
end

-- Identifier nodes that already have their S003 for a read before the let, in the validate
-- call in progress. Copies of a marked node stay marked, as upstream reuses the node itself.
local activeReads
local function copy(value)
  if type(value) ~= 'table' or value == NULL then return value end
  local result = values.isArray(value) and values.array() or {}
  for k, v in pairs(value) do if k ~= '__nm_order' then result[k] = copy(v) end end
  if value.type=='Call' and type(result.args)=='table' then result.args=values.array(result.args) end
  if activeReads and activeReads[value] then activeReads[result] = true end
  return result
end

-- Mirrors JavaScript JSON.parse(JSON.stringify(node)) used by upstream validator.clone():
-- non-finite numbers become NULL, -0 keeps its sign, and UNDEFINED omits object keys
-- or becomes NULL inside arrays.
local function jsonClone(value)
  local t = type(value)
  if t == 'number' then
    if value ~= value or value == math.huge or value == -math.huge then return NULL end
    return value
  end
  if t ~= 'table' or value == NULL or value == values.UNDEFINED then return value end
  local isArr = values.isArray(value)
  local result = isArr and values.array() or {}
  if isArr then
    for i = 1, #value do
      local item = value[i]
      result[i] = (item == nil or item == values.UNDEFINED) and NULL or jsonClone(item)
    end
  else
    for k, v in pairs(value) do
      if k ~= '__nm_order' and v ~= values.UNDEFINED then result[k] = jsonClone(v) end
    end
  end
  if value.type=='Call' and type(result.args)=='table' then result.args=values.array(result.args) end
  if activeReads and activeReads[value] then activeReads[result] = true end
  return result
end

-- A symbol's value in place of the identifier that names it. `_varRef` records the outermost
-- name, as upstream substitute() does.
local descriptorFields = {
  Oscillator={'oscType','min','max','speed','offset','seed'},
  Midi={'channel','mode','min','max','sensitivity','name','id','cc','nrpn','zone','members'},
  Audio={'band','min','max','channel','name','id'},
}
local standardEnums = {
  channel={r=0,g=1,b=2,a=3}, color={mono=0,rgb=1,hsv=2},
  oscType={sine=0,linear=1,sawtooth=2,sawtoothInv=3,square=4,noise1d=5,noise2d=6},
  oscKind={sine=0,tri=1,saw=2,sawInv=3,square=4,noise=5,noise1d=5,noise2d=6},
  midiMode={noteChange=0,gateNote=1,gateVelocity=2,triggerNote=3,velocity=4,cc=5,cc14=6,nrpn=7,pitchBend=8,pressure=9,polyPressure=10},
  midiZone={lower=0,upper=1}, audioBand={low=0,mid=1,high=2,vol=3,raw=4}
}
local descriptorEnumFields = {
  Oscillator = { oscType = 'oscKind' },
  Midi = { mode = 'midiMode', zone = 'midiZone' },
  Audio = { band = 'audioBand' },
}
local function isDescriptorChoiceLiteral(node, enumName)
  local table_ = standardEnums[enumName]
  return type(node) == 'table' and node.type == 'Ident' and table_ ~= nil and table_[node.name] ~= nil
end
local function arraycopy(value)
  local result = {}
  for i, item in ipairs(value or {}) do result[i] = copy(item) end
  return result
end

local function inResolving(resolving, name)
  for _, item in ipairs(resolving or {}) do
    if item == name then return true end
  end
  return false
end

local function resolveCallAlias(call, symbols, resolveName)
  local saved = symbols[call.name]
  if not saved then return call, false end
  if saved.type == 'Ident' then
    if resolveName({name=saved.name}) then
      call.name = saved.name
      if not call.namespace and saved.namespace then call.namespace = copy(saved.namespace) end
    end
    return call, false
  end
  if saved.type == 'Call' then
    local hasBoundKeyword = false
    for key in pairs(saved.kwargs or {}) do if key ~= '_skip' and key ~= '_id' and key ~= '_seed' and key ~= '_drawOp' then hasBoundKeyword = true end end
    call.colorSplatLimit = hasBoundKeyword and (saved.colorSplatLimit or #(saved.args or {})) or nil
    call.loc = call.loc or saved.loc
    call.name = saved.name
    local args = arraycopy(saved.args)
    for _, arg in ipairs(call.args or {}) do args[#args+1] = arg end
    call.args = args
    local kwargs = copy(saved.kwargs or {})
    for key, value in pairs(call.kwargs or {}) do kwargs[key] = value end
    call.kwargs = kwargs
    if not call.namespace and saved.namespace then call.namespace = copy(saved.namespace) end
    call.positionalsByIndex = true
    call._letCallName=call.name
    for _,key in ipairs({'_letKey','_letScope','_letBody','_letOccurrence','_letName','_letCounted'}) do call[key]=saved[key] end
    return call, true
  end
  return call, false
end

local substituteSymbol
local function substitutePickChoice(node, enumName, symbols, diagnostic, resolving, resolveName, expanding)
  if isDescriptorChoiceLiteral(node, enumName) then return copy(node) end
  if type(node) == 'table' and node.type == 'Random' and node.fn == 'pick' then
    local result = copy(node)
    for i, arg in ipairs(node.args or {}) do
      result.args[i] = substitutePickChoice(arg, enumName, symbols, diagnostic, resolving, resolveName, expanding)
    end
    for k, arg in pairs(node.kwargs or {}) do
      result.kwargs[k] = substituteSymbol(arg, symbols, diagnostic, resolving, resolveName, expanding)
    end
    return result
  end
  return substituteSymbol(node, symbols, diagnostic, resolving, resolveName, expanding)
end

substituteSymbol = function(node, symbols, diagnostic, resolving, resolveName, expanding)
  if type(node) ~= 'table' or node == NULL then return node end
  resolving = resolving or {}
  expanding = expanding or {}
  if node.type == 'Ident' then
    for i, name in ipairs(resolving) do
      if name == node.name then
        local cycle={}
        for j=i,#resolving do cycle[#cycle+1]=resolving[j] end
        cycle[#cycle+1]=node.name
        diagnostic('S001',node,'Automation cycle detected: '..table.concat(cycle,' -> '))
        return {type='Number',value=0,_automationInvalid=true}
      end
    end
    if not symbols[node.name] then return node end
    local stack={}
    for i,name in ipairs(resolving) do stack[i]=name end
    stack[#stack+1]=node.name
    local nextExpanding={}
    for i,name in ipairs(expanding) do nextExpanding[i]=name end
    nextExpanding[#nextExpanding+1]=node.name
    local result=substituteSymbol(jsonClone(symbols[node.name]),symbols,diagnostic,stack,resolveName,nextExpanding)
    if type(result)=='table' and result~=NULL then result._varRef=node._varRef or node.name end
    return result
  end
  local fields=descriptorFields[node.type]
  if fields then
    local enumFields=descriptorEnumFields[node.type]
    local result=copy(node)
    for _,key in ipairs(fields) do
      local enumName=enumFields and enumFields[key]
      local fieldNode=node[key]
      if enumName and isDescriptorChoiceLiteral(fieldNode, enumName) then
        result[key]=copy(fieldNode)
      elseif enumName and type(fieldNode)=='table' and fieldNode.type=='Random' and fieldNode.fn=='pick' then
        result[key]=substitutePickChoice(fieldNode,enumName,symbols,diagnostic,resolving,resolveName,expanding)
      else
        result[key]=substituteSymbol(fieldNode,symbols,diagnostic,resolving,resolveName,expanding)
      end
    end
    return result
  end
  if node.type=='Chain' then
    local result=copy(node)
    for i,entry in ipairs(node.chain or {}) do result.chain[i]=substituteSymbol(entry,symbols,diagnostic,resolving,resolveName,expanding) end
    return result
  end
  if node.type=='Call' then
    local result=copy(node)
    for i,arg in ipairs(node.args or {}) do result.args[i]=substituteSymbol(arg,symbols,diagnostic,resolving,resolveName,expanding) end
    for key,arg in pairs(node.kwargs or {}) do result.kwargs[key]=substituteSymbol(arg,symbols,diagnostic,resolving,resolveName,expanding) end
    if resolveName and not inResolving(expanding, result.name) then
      result = resolveCallAlias(result, symbols, resolveName)
    end
    return result
  end
  return node
end

-- Upstream toBoolean: a number is true unless zero; any other value as JavaScript !!value.
local function toBoolean(value)
  if type(value) == 'number' then return value ~= 0 end
  return values.truthy(value)
end

local function toSurface(node)
  if type(node) ~= 'table' then return nil end
  local kind = ({OutputRef='output',SourceRef='source',XyzRef='xyz',VelRef='vel',
    RgbaRef='rgba',MeshRef='mesh',VolRef='vol',GeoRef='geo'})[node.type]
  if kind then return {kind=kind,name=node.name} end
  if node.type == 'Ident' then
    if node.name == 'none' then return {kind='output',name='none'} end
    if stateSurfaces[node.name] then return {kind='state',name=node.name} end
  end
  return nil
end

local function starter(effect)
  if effect.starter~=nil then return effect.starter end
  local passes = effect.passes or {}
  if #passes == 0 then return true end
  for _, pass in ipairs(passes) do
    for _, value in pairs(pass.inputs or {}) do
      if value == 'inputTex' or value == 'inputTex3d' or type(value) == 'string' and value:match('^o[0-7]$') then
        return false
      end
    end
  end
  return true
end

local function clamp(value, def)
  if value == NULL then
    if type(def.min) == 'number' and 0 < def.min then return def.min end
    if type(def.max) == 'number' and 0 > def.max then return def.max end
    return NULL
  end
  if type(value) ~= 'number' then return value end
  if type(def.min) == 'number' and value < def.min then return def.min end
  if type(def.max) == 'number' and value > def.max then return def.max end
  return value
end

local function finiteNumber(value)
  return type(value)=='number' and value==value and value~=math.huge and value~=-math.huge
end

local function enumValue(path, symbols)
  if type(path) == 'string' then
    local parts = {}
    for part in path:gmatch('[^.]+') do parts[#parts+1] = part end
    path = parts
  end
  if type(path) ~= 'table' or #path == 0 then return nil end
  if symbols[path[1]] then
    local symbol = symbols[path[1]]
    if #path == 1 then return symbol.value or symbol end
  end
  if #path >= 4 then
    local effect = registry.getEffect(path[1] .. '.' .. path[2])
    local definition = effect and effect.globals and effect.globals[path[3]]
    return definition and definition.choices and definition.choices[path[4]] or nil
  end
  if #path == 2 and path[1]=='palette' then return require('noisemaker.catalog.palettes').names[path[2]] end
  if #path == 2 then return standardEnums[path[1]] and standardEnums[path[1]][path[2]] end
  return nil
end

local function expressionReferencesSeed(node, seen)
  if type(node) ~= 'table' then return false end
  seen = seen or {}
  if seen[node] then return false end
  seen[node] = true
  if node.kind == 'ident' and node.name == 'seed' then return true end
  for _, value in pairs(node) do
    if expressionReferencesSeed(value, seen) then return true end
  end
  return false
end

local function resolveArg(node, def, effectName, symbols, diagnostic, callSeed)
  local kind = def.type == 'vec4' and 'color' or def.type
  node = substituteSymbol(node, symbols, diagnostic)
  if node and node.type == 'ArrayLiteral' then
    local result = {}
    local nonFinite=false
    for _, element in ipairs(node.elements or {}) do
      if element.type == 'Number' then
        if not finiteNumber(element.value) then
          diagnostic('S002',element,"Argument out of range for '" .. def.name .. "' in " .. effectName .. '() (got ' .. values.toJSString(element.value) .. ', requires a finite number)')
          nonFinite=true
        else result[#result+1] = element.value end
      else diagnostic('S002', element, "Array element must be a number for '" .. def.name .. "' in " .. effectName .. '()'); result[#result+1] = 0 end
    end
    if nonFinite then
      if def.default~=nil then return copy(def.default) end
      return def.type=='vec3' and {0,0,0} or def.type=='vec4' and {0,0,0,1} or nil
    end
    return result, 'array'
  end
  if kind == 'surface' then
    if node and node.type == 'String' then diagnostic('S001', node, "String literal not allowed for surface parameter '" .. def.name .. "'") end
    if node and (node.type == 'Read' or node.type == 'Read3D') then rejectValueId(node, diagnostic) end
    local surface = toSurface(node)
    if node and node.type == 'Read' then surface = toSurface(node.surface) end
    if node and node.type == 'Call' and node.name == 'read' then surface = toSurface((node.args or {})[1] or (node.kwargs or {}).tex) end
    if surface then return surface end
    if def.default then return toSurface({type='Ident',name=def.default}) or {kind='pipeline',name=def.default} end
    if not node then diagnostic('S001', {type='Call',name=effectName}, "Missing required surface argument '" .. def.name .. "' for " .. effectName .. '()')
    else diagnostic('S001', node, "Invalid surface reference '" .. tostring(node.name or node.type) .. "' for '" .. def.name .. "' in " .. effectName .. '()') end
    return NULL
  end
  if kind == 'volume' or kind == 'geometry' then
    local prefix = kind == 'volume' and 'vol' or 'geo'
    local name = node and node.name or def.default
    if name and (name == 'none' or name:match('^' .. prefix .. '[0-7]$')) then
      return {kind=prefix,name=name}
    end
    if node then diagnostic('S001', node, 'Invalid ' .. kind .. " reference '" .. tostring(name) .. "' for '" .. def.name .. "'") end
    return def.default and {kind=prefix,name=def.default} or NULL
  end
  if node and node.type == 'Call' and #(node.args or {}) == (node.name == 'vec2' and 2 or node.name == 'vec3' and 3 or 4) and (
    (kind == 'vec2' and node.name == 'vec2') or
    (kind == 'color' and (node.name == 'vec3' or node.name == 'vec4'))) then
    -- Constructors preserve the supplied color components independently of the default.
    local result = {}
    local nonFinite=false
    for i, element in ipairs(node.args) do
      if element.type == 'Number' then
        if not finiteNumber(element.value) then
          diagnostic('S002',element,"Argument out of range for '" .. def.name .. "' in " .. effectName .. '() (got ' .. values.toJSString(element.value) .. ', requires a finite number)')
          nonFinite=true
        else result[i] = element.value end
      else diagnostic('S002',element,"Argument out of range for '" .. def.name .. "' in " .. effectName .. '()'); result[i] = 0 end
    end
    if nonFinite then return copy(def.default or (kind=='vec2' and {0,0} or {0,0,0,1})) end
    return result
  end
  if kind == 'color' then
    if node and node.type == 'Color' then return node.hex or copy(node.value) end
    if node and node.type == 'String' then diagnostic('S001',node,"String literal not allowed for color parameter '" .. def.name .. "'")
    elseif node and node.type ~= 'Ident' then diagnostic('S002',node,"Argument out of range for '" .. def.name .. "' in " .. effectName .. '()') end
    return copy(def.default)
  end
  if kind == 'vec3' or kind == 'vec4' then
    local size = kind == 'vec3' and 3 or 4
    if node and node.type == 'Call' and node.name == kind and #(node.args or {}) == size then
      local result = {}
      local nonFinite=false
      for i, element in ipairs(node.args) do
        if element.type == 'Number' then
          local value=element.value
          if not finiteNumber(value) then
            diagnostic('S002',element,"Argument out of range for '" .. def.name .. "' in " .. effectName .. '() (got ' .. values.toJSString(value) .. ', requires a finite number)')
            nonFinite=true
          else result[i]=value end
        elseif kind=='vec3' and descriptorFields[element.type] then
          result[i]=require('noisemaker.runtime.automation').compileAST(element,function(path) return enumValue(path,symbols) end,diagnostic)
        else diagnostic('S002',element,"Argument out of range for '" .. def.name .. "' in " .. effectName .. '()'); result[i] = 0 end
      end
      if nonFinite then return copy(def.default or (size==3 and {0,0,0} or {0,0,0,1})) end
      return result
    end
    if node and node.type == 'Color' then
      local result = {}
      for i=1,size do result[i] = node.value[i] end
      return result
    end
    if node and node.type == 'String' then diagnostic('S001',node,"String literal not allowed for " .. kind .. " parameter '" .. def.name .. "'")
    elseif node and node.type ~= 'Ident' then diagnostic('S002',node,"Argument out of range for '" .. def.name .. "' in " .. effectName .. '()') end
    return copy(def.default or (size == 3 and {0,0,0} or {0,0,0,1}))
  end
  if kind == 'string' then
    local func = effectName:match('%.([^.]*)$') or effectName
    if not stringAllow[func .. '.' .. def.name] then
      diagnostic('S001',node or {type='Call',name=func}, "String parameter '" .. def.name .. "' on effect '" .. func .. "' is NOT in the allowed string params list. String params are strictly controlled - use enums or choices instead.")
      return def.default
    end
    if not node then return def.default end
    if node.type == 'String' then return node.value end
    if node.type == 'Ident' and def.choices then
      if def.choices[node.name] ~= nil then return def.choices[node.name] end
      diagnostic('S001',node,"Invalid choice '" .. node.name .. "' for string parameter '" .. def.name .. "'")
      return def.default
    end
    diagnostic('S001',node,"String parameter '" .. def.name .. "' requires a quoted string literal, got " .. node.type)
    return def.default
  end
  if kind == 'boolean' then
    if node and node.type == 'String' then
      diagnostic('S001',node,"String literal not allowed for boolean parameter '" .. def.name .. "'")
      return def.default == true
    end
    if node and node.type == 'Boolean' then return node.value end
    if node and node.type == 'Number' then return node.value ~= 0 end
    if node and node.type == 'Ident' and stateValues[node.name] then
      local key=node.name
      return {fn=function(state) return values.truthy(state[key]) end}
    end
    if node and node.type == 'Func' then
      local fn,err=require('noisemaker.compiler.expressions').compile(node.src)
      if not fn then diagnostic('S001',node,"Invalid function for '" .. def.name .. "': '" .. tostring(node.src):sub(1,50) .. "'"); return def.default==true end
      -- _ast keeps the source text, as upstream keeps it for its unparser.
      return {fn=function(state) return values.truthy(fn(state)) end,_ast=copy(node)}
    end
    if node and node.type == 'Ident' then diagnostic('S003',node)
    elseif node then diagnostic('S002',node,"Argument out of range for '" .. def.name .. "' in " .. effectName .. '()') end
    return def.default == true
  end
  if node and node.type == 'String' then
    diagnostic('S001',node,"String literal not allowed for numeric parameter '" .. def.name .. "' - strings are only valid for type: \"string\" parameters")
    return copy(def.default)
  end
  if node and node.type == 'Func' then
    local expressions = require('noisemaker.compiler.expressions')
    local ast, err = expressions.parse(node.src)
    if not ast then diagnostic('S001',node,"Invalid function for '" .. def.name .. "': '" .. tostring(node.src):sub(1,50) .. "'"); return copy(def.default) end
    local fn
    if kind == 'int' then
      -- Upstream compiles an integer function as `with(state){ return ...; }` and
      -- passes the call seed as `seed`. A `seed` entry in the frame state shadows the
      -- passed value, as `with` puts the object first in the scope chain. The
      -- renderer's flat global map also holds authored pass values, so an entry that
      -- holds a function is a pass value, not a frame seed.
      if expressionReferencesSeed(ast) then
        fn = function(state)
          local entryType = type(state) == 'table' and type(state.seed) or nil
          if entryType == 'number' or entryType == 'string' or entryType == 'boolean' then
            return expressions.evaluateAst(ast, state)
          end
          return expressions.evaluateAst(ast, setmetatable({ seed = callSeed }, { __index = type(state) == 'table' and state or {} }))
        end
      else
        fn = function(state) return expressions.evaluateAst(ast, state) end
      end
    else
      fn = function(state) return expressions.evaluateAst(ast, state) end
    end
    return {fn=fn,min=def.min,max=def.max,_ast=copy(node)}
  end
  if node and (node.type == 'Oscillator' or node.type == 'Midi' or node.type == 'Audio') then
    return require('noisemaker.runtime.automation').compileAST(node,function(path) return enumValue(path,symbols) end,diagnostic)
  end
  if node and node.type == 'Ident' and stateValues[node.name] and not (def.choices and type(def.choices[node.name]) == 'number') then
    local key=node.name
    local fn
    if kind == 'int' and key == 'seed' then
      fn = function(state)
        -- Upstream reads `state.seed ?? callSeed`, so any non-nullish frame entry wins.
        -- The renderer's flat global map also holds authored pass values, so an entry
        -- that holds a function is a pass value, not a frame seed.
        local entry = type(state) == 'table' and state.seed or nil
        if entry == nil or type(entry) == 'function' then return callSeed end
        return entry
      end
    else
      fn = function(state) return state[key] end
    end
    return {fn=fn,min=def.min,max=def.max,_ast=copy(node)}
  end
  local number
  if node and node.type == 'Number' then number = node.value
  elseif node and node.type == 'Boolean' then number = node.value and 1 or 0
  elseif node and node.type == 'Member' then number = enumValue(node.path, symbols)
  elseif node and node.type == 'Ident' then
    if def.choices then number = def.choices[node.name] end
    if number == nil and (def.enumPath or def.enum) then
      local prefix = def.enumPath or def.enum
      number = enumValue(prefix .. '.' .. node.name, symbols)
    end
  end
  if type(number) == 'number' or (node and node.type == 'Number' and number == NULL) then
    if kind == 'member' then return number end
    if kind == 'int' then
      local rawNum = (number == NULL) and (0 / 0) or number
      local coerced = discreteInt.coerce(rawNum, def.min, def.max)
      if not coerced.ok then
        if coerced.reason == 'non_finite' then
          diagnostic('S016', node, "Integer parameter '" .. def.name .. "' in " .. effectName .. '() must be a finite number')
        else
          diagnostic('S016', node, "Integer parameter '" .. def.name .. "' in " .. effectName .. '() exceeds exact 24-bit integer range (|n| < 16777216)')
        end
        return copy(def.default)
      end
      if coerced.clamped then
        diagnostic('S002', node, "Argument out of range for '" .. def.name .. "' in " .. effectName .. '() (got ' .. values.toJSString(coerced.rounded) .. ', clamped to ' .. values.toJSString(coerced.value) .. ')')
      end
      if (node.type == 'Number' or node.type == 'Boolean') and node._varRef then return {_varRef=node._varRef,value=coerced.value} end
      return coerced.value
    end
    if not finiteNumber(number) then
      diagnostic('S002',node,"Argument out of range for '" .. def.name .. "' in " .. effectName .. '() (got ' .. values.toJSString(number) .. ', requires a finite number)')
      if node._varRef then return {_varRef=node._varRef,value=copy(def.default)} end
      return copy(def.default)
    end
    local bounded = clamp(number, def)
    if bounded ~= number then diagnostic('S002',node,"Argument out of range for '" .. def.name .. "' in " .. effectName .. '() (got ' .. values.toJSString(number) .. ', clamped to ' .. values.toJSString(bounded) .. ')') end
    -- A number that a let supplied keeps its variable name, as upstream keeps it.
    if (node.type == 'Number' or node.type == 'Boolean') and node._varRef then return {_varRef=node._varRef,value=bounded} end
    return bounded
  end
  if node and node.type == 'Ident' then diagnostic('S003',node)
  elseif node and node.type ~= 'Member' then diagnostic('S002',node,"Argument out of range for '" .. def.name .. "' in " .. effectName .. '()') end
  if kind == 'member' then
    local fallback = enumValue(def.default, symbols)
    return fallback or 0
  end
  return copy(def.default)
end

function M.validate(ast)
  local diagnostics, plans, symbols, tempIndex = {}, {}, {}, 0
  local searchOrder = ast.namespace and ast.namespace.searchOrder or {}
  if #searchOrder == 0 then error("Missing required 'search' directive. Every program must start with 'search <namespace>, ...' to specify namespace search order.") end
  local readsBeforeLet = setmetatable({}, {__mode='k'})
  local previousReads = activeReads
  activeReads = readsBeforeLet
  local function diagnostic(code, node, message)
    if type(node) == 'table' and readsBeforeLet[node] then return end
    local name
    if node then
      if node.type == 'Ident' or node.type == 'Call' then name=node.name
      elseif node.type == 'Member' and type(node.path)=='table' then name=table.concat(node.path,'.')
      elseif node.type == 'Func' and node.src then
        name='{' .. node.src:sub(1,30) .. (#node.src>30 and '...' or '') .. '}'
      elseif node.type == 'Color' and type(node.value)=='table' then
        local channels={}
        for i,value in ipairs(node.value) do
          for precision=1,17 do
            local text=string.format('%.' .. precision .. 'g',value)
            if tonumber(text)==value then channels[i]=text; break end
          end
        end
        name=table.concat(channels,',')
      elseif node.name then name=node.name
      elseif values.truthy(node.value) then name=values.toJSString(node.value)
      else name='[' .. tostring(node.type or 'unknown') .. ']' end
    end
    local text = message or messages[code]
    if name and not text:find(name,1,true) and not text:find("'",1,true) then text = text .. ": '" .. name .. "'" end
    local item = {code=code,message=text,severity=(code == 'S002' or code == 'S007' or code == 'S008' or code == 'S010' or code == 'S014') and 'warning' or 'error'}
    item.nodeId = node and node.id or values.UNDEFINED
    if node and node.loc then item.location = {line=node.loc.line,column=node.loc.column or node.loc.col} end
    if name then item.identifier = tostring(name) end
    diagnostics[#diagnostics+1] = item
  end
  local function resolveName(call)
    local order = call.namespace and call.namespace.searchOrder or searchOrder
    if call.namespace and call.namespace.resolved then
      local candidate = call.namespace.resolved .. '.' .. call.name
      if registry.getEffect(candidate) then return candidate end
    end
    for _, namespace in ipairs(order or {}) do
      local candidate = namespace .. '.' .. call.name
      if registry.getEffect(candidate) then return candidate end
    end
    return nil
  end
  local programSeed=ast.seed and ast.seed.value or 0
  local hasSeedDirective=ast.seed~=nil
  local drawsAnything=hasSeedDirective
  local keyScope,seedScopes,seedScopeOwn,valueKeys,valueAbsolute={},{},{},{},{}
  local occurrenceCounts,letPositions,letDeclarations,letNames,randomLets={},{},{},{},{}
  local ifCount=0
  local partScope=""
  local letIdOrigins,letIdUses=0,{}
  local letKeys,reportedLetNames={},{}
  local usePath,partStack={},{}
  local statementIndex=0
  local function scoped(key)return draws.joinKey(table.concat(keyScope,'/'),key) end
  local function scopeSeed()return seedScopes[#seedScopes] or programSeed end
  local function ownSeedScope()return seedScopeOwn[#seedScopeOwn]==true end
  local function validOrigin(call,op)
    local n=call.kwargs and call.kwargs._drawOp
    if not n or n.type~='String' or n._varRef~=nil or type(n.value)~='string' then return nil end
    local origin=require('noisemaker.compiler.string_literals').decodeJsonStringLiteralContent(n.value)
    if drawKeys.valid(origin,op) then return origin end
  end
  local function occurrenceOf(call)
    local op=resolveName(call)
    local first=op and drawKeys.effect(validOrigin(call,op) or op)
    return first and first~=op and first:match('[^.]+$') or call.name
  end
  local function nextOccurrence(name)
    occurrenceCounts[name]=(occurrenceCounts[name] or 0)+1
    return name..'_'..occurrenceCounts[name]
  end
  local function visit(node,fn)
    if type(node)~='table' or node==NULL or node==values.UNDEFINED then return end
    fn(node)
    for _,key in ipairs(values.keys(node)) do visit(node[key],fn) end
  end
  local function namingBodyFor(nodes)
    local body={authored={},claimed={},given={}}
    visit(nodes,function(n)
      for _,id in ipairs({n._id or false,n.kwargs and n.kwargs._id or false}) do
        if id and id.type=='String' and isValidElementId(id.value) then body.authored[id.value]=true end
      end
    end)
    return body
  end
  local namingBody=namingBodyFor({ast.plans or {},ast.vars or {}})
  local function keyNameFor(occurrence,id,at)
    if id and id.type=='String' and isValidElementId(id.value) and not namingBody.claimed[id.value] then
      namingBody.claimed[id.value]=true;return id.value
    end
    local name=occurrence
    while namingBody.authored[name] or namingBody.given[name] do name=name.."'" end
    namingBody.given[name]=true
    if name~=occurrence then diagnostic('S014',at,"'"..occurrence.."' is another element's _id:, so this element draws as '"..name.."'") end
    return name
  end
  local function choicesFor(effect,param)
    local candidates={}
    if effect.type=='Member' and #effect.path==2 then candidates[1]=table.concat(effect.path,'.')
    elseif effect.type=='Ident' then
      for _,ns in ipairs(searchOrder) do if registry.getEffect(ns..'.'..effect.name) then candidates[#candidates+1]=ns..'.'..effect.name end end
      if #candidates>1 then error({node=effect,code='S012',message="choices(): effect name '"..effect.name.."' is ambiguous: "..table.concat(candidates,', ')},0) end
    else error({node=effect,code='S012',message='choices() requires an effect name'},0) end
    local spec=candidates[1] and registry.getEffect(candidates[1])
    local name=effect.type=='Member' and table.concat(effect.path,'.') or effect.name
    if not spec then error({node=effect,code='S012',message="choices(): unknown effect '"..name.."'"},0) end
    if param.type~='Ident' then error({node=param,code='S012',message='choices() requires a parameter name'},0) end
    local def=spec.globals and spec.globals[param.name]
    if not def then error({node=param,code='S012',message="choices(): effect '"..name.."' has no parameter named '"..param.name.."'"},0) end
    local names={}
    for _,key in ipairs(registry.keys(def.choices or {})) do if key:sub(-1)~=':' then names[#names+1]=key end end
    if #names==0 then error({node=param,code='S012',message="choices(): parameter '"..param.name.."' of '"..name.."' has no choices"},0) end
    return names
  end
  local function resolveRandomAt(node,key,seed,absolute,nonFiniteCode)
    drawsAnything=true
    local ok,result=pcall(randomize.resolveRandom,node,{seed=seed or scopeSeed(),key=absolute and key or scoped(key),
      isShadowed=function(name)return symbols[name]~=nil end,choicesFor=choicesFor})
    if ok then return result end
    if type(result)~='table' or not result.code then error(result,0) end
    diagnostic(nonFiniteCode and result.nonFinite and nonFiniteCode or result.code,result.node or node,result.message)
  end
  local function letKeyOf(declaration,kind)
    local k=table.concat(keyScope,'/')..'|'..declaration.name..'|'..kind
    local count=(letDeclarations[k] or 0)+1;letDeclarations[k]=count
    return 'let:'..declaration.name..(count>1 and '#'..count or '')
  end
  local function reportLetName(at,name,message)
    if at and at.loc then
      local key=at.loc.line..':'..at.loc.col..'|'..name
      if reportedLetNames[key] then return end
      reportedLetNames[key]=true
    end
    diagnostic('S014',at,message)
  end
  local function readsRandomLet(node)
    if type(node)~='table' or node==NULL or node==values.UNDEFINED then return false end
    if node.type=='Ident' and randomLets[node.name] then return true end
    for _,key in ipairs(values.keys(node)) do if key~='loc' and readsRandomLet(node[key]) then return true end end
    return false
  end
  local function effectValuesOf(c)
    local op=resolveName(c);local effect=op and registry.getEffect(op)
    local result={}
    local kwargs=copy(c.kwargs or {})
    for old,new in pairs(effect and effect.paramAliases or {}) do if kwargs[old]~=nil and kwargs[new]==nil then kwargs[new]=kwargs[old] end end
    for i,key in ipairs(effect and registry.keys(effect.globals or {}) or {}) do
      local def=effect.globals[key]
      local node=kwargs[key] or (c.args or {})[i]
      if def.type=='surface' and node and (node.type=='Call' or node.type=='Chain') and not toSurface(node) then result[#result+1]=node end
    end
    return result
  end
  local function markLetValue(expr)
    for _,c in ipairs(expr.type=='Chain' and expr.chain or {expr}) do
      if c.type=='Call' then
        if not c._letCounted and not c._letKey then c._letCounted=true;nextOccurrence(occurrenceOf(c)) end
        for _,value in ipairs(effectValuesOf(c)) do markLetValue(value) end
      end
    end
  end
  local function markLetElements(expr,key,override)
    local calls=expr.type=='Chain' and expr.chain or {expr}
    local own,names={},{}
    for _,c in ipairs(calls) do
      if c.type=='Call' and (not c._letKey or not override and c._letCallName) then
        local rebind=c._letKey~=nil
        c._letKey=key;c._letScope=table.concat(keyScope,'/');c._letBody=partScope
        if not rebind then c._letOccurrence=nextOccurrence(override and c.name or occurrenceOf(c)) end
        c._letName=nil;own[#own+1]=c
        if override then
          local id=c.kwargs and c.kwargs._id
          if id and not id._letIdOrigin then letIdOrigins=letIdOrigins+1;id._letIdOrigin=letIdOrigins end
        end
        c._letCallName=nil
      end
      if c.type=='Call' then for _,value in ipairs(effectValuesOf(c)) do markLetValue(value) end end
    end
    for _,c in ipairs(own) do
      local id=c.kwargs and c.kwargs._id
      if id and id.type=='String' and not id._varRef and isValidElementId(id.value) and not names[id.value] then c._letName=id.value;names[id.value]=true end
    end
    for _,c in ipairs(own) do
      if not c._letName then
        local name=c._letOccurrence
        while names[name] do name=name.."'" end
        if name~=c._letOccurrence then reportLetName(c,name,"'"..c._letOccurrence.."' is another element's _id: in this let, so this element draws as '"..name.."'") end
        c._letName=name;names[name]=true
      end
    end
    letNames[draws.joinKey(table.concat(keyScope,'/'),key)]=names
  end
  local function recordLetCalls(node)
    visit(node,function(n)if n.type=='Call' and n.loc then letPositions[n.loc.line..':'..n.loc.col]=true end end)
  end
  local function callsHaveRandom(n)
    if type(n)~='table' then return false end
    if n.type=='Chain' then for _,c in ipairs(n.chain) do if callsHaveRandom(c) then return true end end end
    if n.type=='Call' then
      for _,a in ipairs(n.args or {}) do if randomize.containsRandom(a) or callsHaveRandom(a) then return true end end
      for _,k in ipairs(values.keys(n.kwargs or {})) do local a=n.kwargs[k];if randomize.containsRandom(a) or callsHaveRandom(a) then return true end end
    end
    return false
  end
  local function declareVar(declaration)
    letKeys[declaration]=nil
    local expr = substituteSymbol(jsonClone(declaration.expr), symbols, diagnostic, {declaration.name}, resolveName)
    recordLetCalls(declaration.expr)
    if expr and (expr.type=='Chain' or expr.type=='Call' and not expr.name:match('^vec[234]$')) then
      if callsHaveRandom(expr) then diagnostic('S013',declaration,"Random calls in an effect held by a let are not supported yet: '"..declaration.name.."'") end
      local key=letKeyOf(declaration,'effect');letKeys[declaration]=key
      markLetElements(expr,key)
    elseif randomize.containsRandom(expr) then
      expr=resolveRandomAt(expr,letKeyOf(declaration,'value'))
      if not expr then return end
      randomLets[declaration.name]=true
    else randomLets[declaration.name]=declaration.expr and declaration.expr.type=='Ident' and randomLets[declaration.expr.name] or nil end
    visit(expr,function(n)
      for _,holder in ipairs({n,n.kwargs or false}) do
        local id=holder and holder._id
        if type(id)=='table' and not id._letIdOrigin then letIdOrigins=letIdOrigins+1;id._letIdOrigin=letIdOrigins end
      end
    end)
    if expr and expr.type=='Chain' and #expr.chain==1 then expr=expr.chain[1] end
    if not expr or expr == NULL or expr.type == 'Ident' and (expr.name == 'null' or expr.name == 'undefined') then
      diagnostic('S004',declaration)
    elseif expr.type == 'Ident' and not symbols[expr.name] and not stateValues[expr.name]
      and not resolveName({name=expr.name}) then
      diagnostic('S003',expr)
    elseif expr.type=='Member' then
      local resolved=enumValue(expr.path,symbols)
      if type(resolved)=='number' then symbols[declaration.name]={type='Number',value=resolved}
      elseif resolved~=nil then symbols[declaration.name]=resolved
      else symbols[declaration.name]=expr end
    else symbols[declaration.name] = expr end
  end
  -- Top-level lets are declared in statement order: each statement sees the lets written
  -- before it, and the latest assignment of a name wins. `pendingLets` holds the names of the
  -- lets that come after the current statement.
  local topLevelVars = ast.vars or {}
  local nextVar, pendingLets = 1, {}
  local function declareVarsBefore(planIndex)
    while nextVar <= #topLevelVars and (topLevelVars[nextVar].planIndex or 0) <= planIndex do
      declareVar(topLevelVars[nextVar])
      nextVar = nextVar + 1
    end
    pendingLets = {}
    for i = nextVar, #topLevelVars do pendingLets[topLevelVars[i].name] = true end
  end
  -- A statement that reads a variable before any let assigns it gets S003 "Variable used
  -- before assignment" at the identifier. Other diagnostics for that identifier are not added.
  local reportReadsBeforeLet
  local function reportPickReadsBeforeLet(node, enumName)
    if isDescriptorChoiceLiteral(node, enumName) then return end
    if type(node) == 'table' and node.type == 'Random' and node.fn == 'pick' then
      for _, arg in ipairs(node.args or {}) do reportPickReadsBeforeLet(arg, enumName) end
      for _, key in ipairs(values.keys(node.kwargs or {})) do reportReadsBeforeLet(node.kwargs[key]) end
      return
    end
    reportReadsBeforeLet(node)
  end
  reportReadsBeforeLet = function(node)
    if next(pendingLets) == nil or type(node) ~= 'table' or node == NULL or node == values.UNDEFINED then return end
    if node.type == 'Ident' and pendingLets[node.name] and not symbols[node.name] then
      if not readsBeforeLet[node] then
        local position = node.position
        diagnostic('S003', position and {type='Ident',name=node.name,loc={line=position.line,column=position.column}}
          or {type='Ident',name=node.name})
        readsBeforeLet[node] = true
      end
      return
    end
    local enumFields = descriptorEnumFields[node.type]
    for _, key in ipairs(values.keys(node)) do
      local enumName = enumFields and enumFields[key]
      local child = node[key]
      if enumName and isDescriptorChoiceLiteral(child, enumName) then
        -- Descriptor enum choice keyword; never reads a let binding.
      elseif enumName and type(child) == 'table' and child.type == 'Random' and child.fn == 'pick' then
        reportPickReadsBeforeLet(child, enumName)
      else
        reportReadsBeforeLet(child)
      end
    end
  end
  local partDecls,partOrder={},{}
  for _,decl in ipairs(ast.parts or {}) do
    if partDecls[decl.name] then diagnostic('S012',decl,"part '"..decl.name.."' is declared twice")
    else partDecls[decl.name]=decl;partOrder[#partOrder+1]=decl.name end
    for _,item in ipairs(decl.body) do
      if item.type=='VarAssign' and item.name:sub(1,1)=='_' then diagnostic('S012',decl,"part '"..decl.name.."': a let name may not start with '_': '"..item.name.."'") end
    end
  end
  local function useKeyName(use)
    local id=use.kwargs and use.kwargs._id
    local occurrence=nextOccurrence('use')
    if id and (id.type~='String' or not isValidElementId(id.value)) then
      diagnostic('S001',id.loc and id or use,"_id: takes a string literal of letters, digits and '_' that starts with a letter")
      return keyNameFor(occurrence,nil,use)
    end
    return keyNameFor(occurrence,id,use)
  end
  local function resolvePartTarget(use,useKey)
    local function lookup(ident)
      local decl=partDecls[ident.name]
      if not decl then diagnostic('S012',use,"No part named '"..ident.name.."'. Parts: "..(#partOrder>0 and table.concat(partOrder,', ') or 'none'));return nil end
      if (decl.planIndex or 0)>statementIndex then diagnostic('S012',use,"part '"..ident.name.."' is used before it is declared");return nil end
      local names={}
      for _,item in ipairs(decl.body) do if item.type=='VarAssign' then names[item.name]=true end end
      for _,key in ipairs(values.keys(use.kwargs or {})) do
        if key:sub(1,1)~='_' and not names[key] then diagnostic('S012',use,"part '"..ident.name.."' has no let '"..key.."'") end
      end
      return decl
    end
    local target=use.target
    if target and target.type=='Random' then
      if target.fn~='pick' then diagnostic('S012',use,'use() takes a part name, or pick() of part names');return nil end
      for _,arg in ipairs(target.args or {}) do
        if arg.type~='Ident' then diagnostic('S012',use,'use(pick(...)) takes part names');return nil end
        lookup(arg)
      end
      target=resolveRandomAt(target,draws.joinKey(useKey,'part'))
    end
    if not target or target.type~='Ident' then
      if target then diagnostic('S012',use,'use() takes a part name, or pick() of part names') end
      return nil
    end
    local decl=lookup(target)
    for _,name in ipairs(partStack) do
      if decl and name==decl.name then
        local cycle=arraycopy(partStack);cycle[#cycle+1]=decl.name
        diagnostic('S012',use,'part nesting is circular: '..table.concat(cycle,' -> '));return nil
      end
    end
    return decl
  end
  local function withPart(decl,use,useKey,body)
    local ownSeed
    local seedNode=use.kwargs and use.kwargs._seed
    if seedNode then
      if randomize.containsRandom(seedNode) then diagnostic('S013',use,'A random call cannot set _seed: it must be a literal')
      elseif seedNode.type~='Number' or seedNode.value%1~=0 or seedNode.value<0 or seedNode.value>4294967295 then diagnostic('S012',use,'_seed must be a whole number from 0 to 4294967295')
      else ownSeed=seedNode.value end
    end
    local overrides,overrideRandom={},{}
    for _,key in ipairs(values.keys(use.kwargs or {})) do
      if key:sub(1,1)~='_' then
        local value=use.kwargs[key]
        local resolved=substituteSymbol(jsonClone(value),symbols,diagnostic,nil,resolveName)
        if randomize.containsRandom(resolved) then
          resolved=resolveRandomAt(resolved,draws.joinKey(useKey,'arg:'..key));overrideRandom[key]=true
        elseif value.type=='Ident' and randomLets[value.name] then overrideRandom[key]=true end
        if resolved then overrides[key]=resolved end
      end
    end
    local savedScope,savedPart=keyScope,partScope
    keyScope=ownSeed~=nil and {'part:'..decl.name} or arraycopy(savedScope)
    if ownSeed==nil then keyScope[#keyScope+1]=useKey
    else seedScopes[#seedScopes+1]=ownSeed;seedScopeOwn[#seedScopeOwn+1]=true end
    partScope=table.concat(keyScope,'/')
    local savedCounts,savedLets,savedIf,savedNaming=occurrenceCounts,letDeclarations,ifCount,namingBody
    occurrenceCounts={};letDeclarations={};ifCount=0;namingBody=namingBodyFor(decl.body)
    usePath[#usePath+1]={name=useKey:sub(5),hasId=use.kwargs and use.kwargs._id~=nil}
    local shadowed={}
    for _,item in ipairs(decl.body) do
      if item.type=='VarAssign' and not shadowed[item.name] then shadowed[item.name]={symbol=symbols[item.name],random=randomLets[item.name]} end
    end
    partStack[#partStack+1]=decl.name
    body(function(item)
      declareVar(item)
      if overrides[item.name] then
        recordLetCalls(use.kwargs[item.name])
        local value=jsonClone(overrides[item.name])
        if value.type=='Call' or value.type=='Chain' then
          local saved=occurrenceCounts;occurrenceCounts={}
          local key=letKeys[item] or letKeyOf(item,'effect');letKeys[item]=key
          markLetElements(value,key,true)
          occurrenceCounts=saved
        end
        symbols[item.name]=value;randomLets[item.name]=overrideRandom[item.name]
      end
    end)
    table.remove(partStack);table.remove(usePath)
    for name,previous in pairs(shadowed) do symbols[name]=previous.symbol;randomLets[name]=previous.random end
    occurrenceCounts=savedCounts;letDeclarations=savedLets;ifCount=savedIf;namingBody=savedNaming
    partScope=savedPart;keyScope=savedScope
    if ownSeed~=nil then table.remove(seedScopes);table.remove(seedScopeOwn) end
  end
  local function maybeDecision(node,maybeKey)
    local p=substituteSymbol(jsonClone(node.probability),symbols,diagnostic,nil,resolveName)
    if randomize.containsRandom(p) then p=resolveRandomAt(p,draws.joinKey(maybeKey,'p')) end
    if not p or p.type~='Number' or not (p.value>=0 and p.value<=1) then
      if p then diagnostic('S012',node,'maybe(p): the probability must be a number between 0 and 1') end
      return false
    end
    drawsAnything=true
    return draws.chanceFrom(draws.drawU32(scopeSeed(),scoped(draws.joinKey(maybeKey,'decide'))),p.value)
  end
  local is1xShaders = ast.shaders and type(ast.shaders.value) == 'string' and ast.shaders.value:match('^1') ~= nil or false
  local elementIdRecords = {}
  local function recordElementId(idNode, element, args)
    if idNode == nil then return end
    local at = (type(idNode) == 'table' and idNode.loc) and idNode or element
    local written=element and element.kwargs and element.kwargs._id
    if type(idNode)=='table' and not idNode.loc and written and written.position then
      at={type=written.type,name=written.name,value=written.value,
        loc={line=written.position.line,column=written.position.column}}
    end
    if type(idNode) ~= 'table' or idNode.type ~= 'String' or idNode._varRef ~= nil or not isValidElementId(idNode.value) then
      diagnostic('S001', at, "_id: takes a string literal of letters, digits and '_' that starts with a letter")
      return
    end
    args._id = idNode.value
    if idNode._letIdOrigin then
      if letIdUses[idNode._letIdOrigin] then
        diagnostic('S011',at,'_id: "'..idNode.value..'" is in a '.."'let' value used more than once, so its uses would share one id")
        return
      end
      letIdUses[idNode._letIdOrigin]=true
    end
    elementIdRecords[args] = {id=idNode.value,at=at,scope=(function()local a={};for _,u in ipairs(usePath) do a[#a+1]=u.name end;return table.concat(a,'/') end)()}
  end
  local function settleElementIds(allPlans)
    local steps = {}
    local function visit(node)
      if type(node) ~= 'table' or node == NULL or node == values.UNDEFINED then return end
      if type(node.chain) == 'table' then
        for _, step in ipairs(node.chain) do
          if type(step) == 'table' and step.args and elementIdRecords[step.args] then
            steps[#steps + 1] = step
          end
        end
      end
      for _, key in ipairs({'then', 'elif', 'else', 'body'}) do
        if type(node[key]) == 'table' then
          for _, child in ipairs(node[key]) do visit(child) end
        end
      end
    end
    for _, plan in ipairs(allPlans or {}) do visit(plan) end
    table.sort(steps, function(a, b) return (a.temp or 0) < (b.temp or 0) end)
    local byId = {}
    for _, step in ipairs(steps) do
      local rec = elementIdRecords[step.args]
      local idKey=rec.scope.."\0"..rec.id
      if rec.scope~="" then step.idScope=rec.scope end
      if byId[idKey] then
        step.idDuplicate = true
        diagnostic('S010',rec.at,'Duplicate _id: "'..rec.id..'": another element, compiled before this one, keeps it')
      else
        byId[idKey] = step
      end
    end
  end
  local function processStatement(stmt,nested,input,sharedOrigins)
    local chain = {}
    local chainSplitOrigins=sharedOrigins or {}
    local hasWrite = stmt.write and stmt.write ~= NULL or stmt.write3d and stmt.write3d ~= NULL
    if not hasWrite and not nested then
      if stmt.chain and stmt.chain[1] and stmt.chain[1].type == 'Call' then
        local name = resolveName(stmt.chain[1])
        if name and starter(registry.getEffect(name)) then diagnostic('S006',stmt.chain[1]) end
      end
      diagnostic('S001',(stmt.chain or {})[1], 'Chain must have explicit write() or write3d() target')
      return nil
    end
    local current = input or NULL
    local writeName = stmt.write and stmt.write ~= NULL and stmt.write.name or nil
    local function add(op,args,from,builtin,original)
      local index = tempIndex; tempIndex = tempIndex + 1
      local step = {op=op,args=args,from=from,temp=index}
      if builtin and original then recordElementId(original._id,original,args) end
      if builtin then step.builtin=true end
      if original and original.leadingComments then step.leadingComments=copy(original.leadingComments) end
      chain[#chain+1] = step
      current = index
      return step
    end
    for _, original in ipairs(stmt.chain or {}) do
      if original.type=='MaybeTail' then
        local maybeKey=nextOccurrence('maybe')
        local taken=maybeDecision(original,maybeKey)
        local savedTemp=tempIndex
        keyScope[#keyScope+1]=maybeKey
        local nestedPlan=processStatement({chain=original.body},true,current,chainSplitOrigins)
        table.remove(keyScope)
        if taken then
          for _,step in ipairs(nestedPlan.chain) do chain[#chain+1]=step end
          current=nestedPlan.final
        else tempIndex=savedTemp end
      elseif original.type=='Use' then
        local useKey='use@'..useKeyName(original)
        local decl=resolvePartTarget(original,useKey)
        if decl then withPart(decl,original,useKey,function(declare)
          for _,item in ipairs(decl.body) do
            if item.type=='VarAssign' then declare(item)
            elseif item.type=='ChainTail' or item.chain and (not item.write or item.write==NULL) and (not item.write3d or item.write3d==NULL) then
              local nestedPlan=processStatement(item,true,current,chainSplitOrigins)
              for _,step in ipairs(nestedPlan.chain) do chain[#chain+1]=step end
              current=nestedPlan.final
            else diagnostic('S005',original,"part '"..decl.name.."' holds whole chains; use it as a statement, not in a chain") end
          end
        end) end
      elseif original.type == 'Read' then
        local surface = toSurface(original.surface)
        if current ~= NULL then diagnostic('S001',original,'read() is a starter node and cannot be chained inline. Use standalone read() to start a new chain.')
        elseif randomize.containsRandom(original.surface) then diagnostic('S013',original,'A random call cannot choose a surface')
        elseif not surface then diagnostic('S001',original,'read() requires a valid surface reference')
        else add('_read',{tex=surface},NULL,true,original) end
      elseif original.type == 'Write' then
        local surface = toSurface(original.surface)
        if not surface then diagnostic('S001',original,'write() requires a valid surface reference')
        elseif current == NULL then diagnostic('S005',original,'write() requires an input - cannot be first in chain')
        else add('_write',{tex=surface},current,true,original) end
      elseif original.type == 'Read3D' or original.type == 'Write3D' then
        local tex3d = original.tex3d and original.tex3d ~= NULL and {kind='vol',name=original.tex3d.name}
        local geo = original.geo and original.geo ~= NULL and {kind='geo',name=original.geo.name}
        if not tex3d or not geo then diagnostic('S001',original,original.type:lower() .. '() requires tex3d and geo references')
        elseif original.type == 'Read3D' and current ~= NULL then diagnostic('S001',original,'read3d() is a starter node and cannot be chained inline. Use standalone read3d() to start a new chain.')
        elseif original.type == 'Write3D' and current == NULL then diagnostic('S005',original,'write3d() requires an input - cannot be first in chain')
        else add(original.type == 'Read3D' and '_read3d' or '_write3d',{tex3d=tex3d,geo=geo},current,true,original) end
      elseif original.type == 'Subchain' then
        for _,report in ipairs(original.subchainArgumentDiagnostics or {}) do
          diagnostics[#diagnostics+1]={code=report.code,message=report.message,severity=report.severity,nodeId=original.id,location=report.location}
        end
        if current==NULL then diagnostic('S005',original,'subchain() requires an input - cannot be first in chain')
        else
          local args={name=original.name or NULL,id=original.id or NULL}
          add('_subchain_begin',args,current,true,original)
          local nestedPlan=processStatement({chain=original.body},true,current)
          for _,nestedStep in ipairs(nestedPlan.chain) do chain[#chain+1]=nestedStep end
          current=nestedPlan.final
          add('_subchain_end',copy(args),current,true)
        end
      elseif original.type == 'Call' then
        local call, merged = resolveCallAlias(copy(original), symbols, resolveName)
        local name = resolveName(call)
        if not name then diagnostic('S001',original,"Unknown effect: '" .. call.name .. "'")
        else
          local effect = registry.getEffect(name)
          if effect.hidden and effect.deprecatedBy then
            diagnostic('S008',original,"effect '" .. call.name .. "' is deprecated, use '" .. effect.deprecatedBy .. "' instead.")
          end
          local origin=validOrigin(call,name)
          local isSplit=origin and not drawKeys.merge(origin,name) and drawKeys.split(origin,name)
          local splitParent=isSplit and chainSplitOrigins[origin]
          local heldByLet=call._letKey~=nil or original.heldByLet or call.heldByLet or original.loc and letPositions[original.loc.line..':'..original.loc.col]
          local occurrence=splitParent and splitParent.occurrence or heldByLet and (call._letOccurrence or occurrenceOf(call)) or nextOccurrence(occurrenceOf(call))
          local idNode=call.kwargs and call.kwargs._id
          local keyName=splitParent and splitParent.keyName or heldByLet and (call._letName or occurrence) or keyNameFor(occurrence,idNode,original)
          if heldByLet and call._letKey and idNode and idNode.type=='String' and not idNode._varRef
            and not idNode._letIdOrigin and isValidElementId(idNode.value) and not namingBody.claimed[idNode.value] then
            namingBody.claimed[idNode.value]=true
            local names=letNames[draws.joinKey(call._letScope,call._letKey)] or {}
            keyName=idNode.value
            while names[keyName] do keyName=keyName.."'" end
            if keyName~=idNode.value then reportLetName(original,keyName,"'"..idNode.value.."' is the let's own name for an element, so this element draws as '"..keyName.."'") end
          end
          local keyOp=drawKeys.effect(origin or name)
          local function paramKey(param)return isSplit and drawKeys.splitParam(origin,name,param) or drawKeys.param(origin or name,param) end
          local elementSeed
          if idNode~=nil then
            for _,u in ipairs(usePath) do if not u.hasId then diagnostic('S001',original,'an _id: inside a part needs an _id: on every use of that part');break end end
          end
          local ownSeed=call.kwargs and call.kwargs._seed
          if ownSeed then
            if randomize.containsRandom(ownSeed) then diagnostic('S013',original,'A random call cannot set _seed: it must be a literal')
            elseif ownSeed.type~='Number' or ownSeed.value%1~=0 or ownSeed.value<0 or ownSeed.value>4294967295 then diagnostic('S012',ownSeed.loc and ownSeed or original,'_seed must be a whole number from 0 to 4294967295')
            else elementSeed=ownSeed.value end
          end
          local callSeed=elementSeed or scopeSeed()
          local restartsKeys=elementSeed~=nil
          local outerLet=call._letKey~=nil and call._letBody~=partScope
          local letKey=call._letKey and (outerLet and draws.joinKey(partScope,'outer',call._letScope,call._letKey) or draws.joinKey(call._letScope,call._letKey))
          local parentAbsolute=valueAbsolute[#valueAbsolute]
          local absoluteKey=not restartsKeys and (letKey~=nil or parentAbsolute=='seed' or heldByLet and parentAbsolute=='let')
          local absoluteKind=(restartsKeys or parentAbsolute=='seed') and 'seed' or absoluteKey and 'let' or false
          local elementKey=restartsKeys and keyOp or letKey and draws.joinKey(letKey,keyOp..'@'..keyName)
            or #valueKeys>0 and (valueKeys[#valueKeys]..'/e:'..keyOp) or keyOp..'@'..keyName
          local elementKeyHere=letKey and draws.joinKey(outerLet and draws.joinKey('outer',call._letScope,call._letKey) or call._letKey,keyOp..'@'..keyName) or elementKey
          local inherits=hasSeedDirective or restartsKeys or ownSeedScope()
          if splitParent then
            callSeed=splitParent.callSeed;restartsKeys=splitParent.restartsKeys;absoluteKey=splitParent.absoluteKey
            absoluteKind=splitParent.absoluteKind;elementKey=splitParent.elementKey;elementKeyHere=splitParent.elementKeyHere;inherits=false
          elseif origin and drawKeys.merge(origin,name) then
            chainSplitOrigins[origin]={occurrence=occurrence,keyName=keyName,callSeed=callSeed,restartsKeys=restartsKeys,
              absoluteKey=absoluteKey,absoluteKind=absoluteKind,elementKey=elementKey,elementKeyHere=elementKeyHere}
          end
          local randomSources,authoredSeeds,inheritable=nil,{},{}
          local root = current == NULL
          local isStarter = starter(effect)
          if root and not isStarter then diagnostic('S005',original)
          else
            local inlineStarter = (not root) and isStarter
            if inlineStarter and is1xShaders then diagnostic('S005',original) end
            local from = (root or (inlineStarter and is1xShaders)) and NULL or current
            local kwargs = copy(call.kwargs or {})
            -- Resolve deprecated parameter aliases (upstream resolveParamAliases): the canonical
            -- name takes the alias's value unless both are given, and each alias warns.
            if call.kwargs and effect.paramAliases then
              for _, oldName in ipairs(registry.keys(effect.paramAliases)) do
                if kwargs[oldName] ~= nil then
                  local newName = effect.paramAliases[oldName]
                  if kwargs[newName] == nil then kwargs[newName] = kwargs[oldName] end
                  kwargs[oldName] = nil
                  -- Upstream rewrites the call's own kwargs unless a let supplied the call.
                  local own = not merged and original.kwargs
                  if own and own[oldName] ~= nil then
                    if own[newName] == nil then values.set(own, newName, own[oldName]) end
                    own[oldName] = nil
                    local order = rawget(own, '__nm_order')
                    if order then for i = #order, 1, -1 do if order[i] == oldName then table.remove(order, i) end end end
                  end
                  diagnostic('S007', call,
                    "param '" .. oldName .. "' is deprecated, use '" .. newName .. "' instead. Aliases will be removed on " .. ALIAS_EOL_DATE .. '.')
                end
              end
            end
            local args, argSources, seen = {}, nil, {}
            local definitions = {}
            for _, key in ipairs(registry.keys(effect.globals or {})) do
              local def = effect.globals[key]
              definitions[#definitions+1] = {name=key,type=def.type,default=def.default,min=def.min,max=def.max,
                choices=def.choices,enum=def.enum,enumPath=def.enumPath,defaultFrom=def.defaultFrom,inheritsSeed=def.inheritsSeed}
            end
            local splatValues
            local positionalCursor=1
            local byIndex=call.kwargs==nil or call.positionalsByIndex
            for i, def in ipairs(definitions) do
              if byIndex then positionalCursor=i end
              local node=kwargs[def.name]
              if node==nil and not (splatValues and splatValues[def.name]~=nil) then
                node=(call.args or {})[positionalCursor]
                if node then positionalCursor=positionalCursor+1 end
              end
              if node then seen[def.name] = true end
              if i <= (call.colorSplatLimit or math.huge) and def.type~='color' and def.name=='r'
                and definitions[i+1] and definitions[i+1].name=='g' and definitions[i+2] and definitions[i+2].name=='b' then
                local positional=substituteSymbol((call.args or {})[i],symbols,diagnostic)
                if positional and positional.type=='Color' then splatValues={r=positional.value[1],g=positional.value[2],b=positional.value[3]} end
              end
              local writtenNode=node
              node=substituteSymbol(node,symbols,diagnostic,nil,resolveName)
              if (def.name=='seed' or def.inheritsSeed==true) and inherits then
                if node~=nil then authoredSeeds[#authoredSeeds+1]=def.name else inheritable[#inheritable+1]=def end
              end
              if node and node.type=='Func' and randomize.sourceCallsRandom(node.src) then
                diagnostic('S013',original,"A random call cannot be evaluated at run time, in '"..def.name.."' of "..call.name..'()');node=nil
              end
              if node and randomize.containsRandom(node) then
                local source=node
                node=resolveRandomAt(node,draws.joinKey(elementKey,paramKey(def.name)),callSeed,restartsKeys or absoluteKey,def.type=='int' and 'S016' or nil)
                if node then randomSources=randomSources or {};randomSources[def.name]=source end
              elseif node and readsRandomLet(writtenNode)
                and (def.type=='color' or def.type=='boolean' or def.type:match('^vec[234]$') or descriptorFields[node.type]) then
                randomSources=randomSources or {};randomSources[def.name]=writtenNode
              end
              local value, source
              local badChain=false
              if node and node.type=='Chain' then
                for _,entry in ipairs(node.chain) do if entry.type~='Call' then badChain=true end end
              end
              if not kwargs[def.name] and splatValues and splatValues[def.name]~=nil then
                value=splatValues[def.name]
              elseif badChain then
                diagnostic('S001',node.chain[1],"Chain for argument '"..def.name.."' in "..call.name..'() may contain only effect calls')
                value=NULL
              elseif def.type=='surface' and node and (node.type=='Chain' or node.type=='Call' and node.name~='read') then
                local head=node.type=='Chain' and node.chain[1] or node
                local writtenInLet=head and (head.heldByLet or head.loc and letPositions[head.loc.line..':'..head.loc.col])
                valueKeys[#valueKeys+1]=draws.joinKey(writtenInLet and elementKey or elementKeyHere,paramKey(def.name))
                valueAbsolute[#valueAbsolute+1]=absoluteKind=='seed' and 'seed' or writtenInLet and absoluteKind or false
                seedScopes[#seedScopes+1]=callSeed;seedScopeOwn[#seedScopeOwn+1]=restartsKeys or ownSeedScope()
                local nestedPlan=processStatement({chain=node.type=='Chain' and node.chain or {node}},true)
                table.remove(seedScopes);table.remove(seedScopeOwn);table.remove(valueKeys);table.remove(valueAbsolute)
                if nestedPlan then
                  for _,nestedStep in ipairs(nestedPlan.chain) do chain[#chain+1]=nestedStep end
                  if nestedPlan.final~=NULL then value={kind='temp',index=nestedPlan.final} end
                end
                if not value then value=resolveArg(nil,def,call.name,symbols,diagnostic,callSeed) end
              else value, source = resolveArg(node,def,call.name,symbols,diagnostic,callSeed) end
              if value == nil and def.defaultFrom and args[def.defaultFrom] ~= nil then value = copy(args[def.defaultFrom]) end
              if value ~= nil then args[def.name] = value end
              if source then argSources=argSources or {}; argSources[def.name]=source end
            end
            local inheritedSeeds
            if ownSeed~=nil then if elementSeed~=nil then args._seed=elementSeed end;seen._seed=true end
            for _,def in ipairs(inheritable) do
              if finiteNumber(def.min) and finiteNumber(def.max) then
                local key=draws.joinKey(elementKey,paramKey(def.name),'inherit')
                if not (restartsKeys or absoluteKey) then key=scoped(key) end
                args[def.name]=draws.randIntFrom(draws.drawU32(callSeed,key),math.ceil(def.min),math.floor(def.max))
                drawsAnything=true;inheritedSeeds=inheritedSeeds or {};inheritedSeeds[def.name]=true
              end
            end
            if kwargs._drawOp~=nil then
              local n=kwargs._drawOp
              if randomize.containsRandom(n) then diagnostic('S013',original,'A random call cannot set _drawOp: it must be a literal string')
              elseif n.type~='String' or n._varRef~=nil or type(n.value)~='string' then diagnostic('S001',n.loc and n or original,'_drawOp must be a literal string naming a migrated effect op')
              elseif not origin then
                local decoded=require('noisemaker.compiler.string_literals').decodeJsonStringLiteralContent(n.value)
                diagnostic('S001',n.loc and n or original,"_drawOp '"..decoded.."' is not a recorded migration origin for '"..name.."'")
              else args._drawOp=origin end
              seen._drawOp=true
            end
            if kwargs._id ~= nil then recordElementId(kwargs._id,original,args);seen._id=true end
            if kwargs._skip then
              if randomize.containsRandom(kwargs._skip) then diagnostic('S013',original,'A random call cannot set _skip') end
              args._skip = kwargs._skip.type == 'Boolean' and kwargs._skip.value or false
              seen._skip = true
            end
            for key,node in pairs(kwargs) do
              if not seen[key] then diagnostic('S001',node,"Unknown argument '" .. key .. "' for " .. call.name .. '()') end
            end
            local consumed=byIndex and #definitions or positionalCursor-1
            if #(call.args or {})>consumed then
              diagnostic('S009',call.args[consumed+1],"Too many positional arguments for "..call.name.."(): '"..call.name.."' takes "..#definitions)
            end
            local step = add(name,args,from,false,original)
            if not heldByLet then
              step.occurrence=occurrence;step.keyName=keyName
              if #usePath>0 then step.usePath=values.array();for _,u in ipairs(usePath) do step.usePath[#step.usePath+1]=u.name end end
            end
            if randomSources then step.randomSources=randomSources end
            if #authoredSeeds>0 then step.authoredSeeds=values.array(authoredSeeds) end
            if inheritedSeeds then step.inheritedSeeds=inheritedSeeds end
            if inlineStarter and not is1xShaders then
              step.inlineStarter = true
              local authored = {}
              for _, def in ipairs(definitions) do
                if seen[def.name] then authored[#authored + 1] = def.name end
              end
              if #authored > 0 then step.authoredInputs = authored end
            end
            if call.namespace then
              step.namespace = {call={name=call.namespace.name or NULL,resolved=call.namespace.resolved or NULL,
                explicit=call.namespace.explicit == true,source=call.namespace.source or NULL}}
              if call.namespace.searchOrder then step.namespace.call.searchOrder = arraycopy(call.namespace.searchOrder) end
              if call.namespace.fromOverride then step.namespace.call.fromOverride=true end
              if call.namespace.resolved then step.namespace.resolved = call.namespace.resolved end
            end
            if original.kwargs and next(original.kwargs) then step.rawKwargs = copy(original.kwargs) end
            if argSources then step.argSources=argSources end
          end
        end
      else
        diagnostic('S001',original,'Unsupported chain node: ' .. tostring(original.type))
      end
    end
    local write = stmt.write and stmt.write ~= NULL and {kind='output',name=stmt.write.name} or NULL
    local write3d = stmt.write3d and stmt.write3d ~= NULL and {
      tex3d={kind='vol',name=stmt.write3d.tex3d.name},geo={kind='geo',name=stmt.write3d.geo.name}} or NULL
    local plan = {chain=chain,write=write,write3d=write3d,final=current,states={}}
    if stmt.leadingComments then plan.leadingComments=copy(stmt.leadingComments) end
    return plan
  end
  local function evalExpr(node)
    local expr = substituteSymbol(jsonClone(node), symbols, diagnostic)
    if type(expr) == 'table' and expr.type == 'Chain' and expr.chain and expr.chain[1] and expr.chain[1].type == 'Call' then
      local name = resolveName(expr.chain[1])
      if name and starter(registry.getEffect(name)) then diagnostic('S006',expr.chain[1]) end
    end
    if type(expr) == 'table' and expr.type == 'Member' then
      local resolved = enumValue(expr.path, symbols)
      if type(resolved) == 'number' then return {type='Number',value=resolved} end
      if resolved ~= nil then return resolved end
    end
    return expr
  end
  local function evalCondition(node, depth)
    depth = depth or 0
    local expr = evalExpr(node)
    if type(expr) ~= 'table' or expr == NULL then return false end
    if expr.type == 'Number' then return toBoolean(expr.value) end
    if expr.type == 'Boolean' then return expr.value == true end
    if expr.type == 'Func' then
      local fn = require('noisemaker.compiler.expressions').compile(expr.src)
      if not fn then diagnostic('S001',expr,"Invalid function expression: '" .. tostring(expr.src):sub(1,50) .. "'"); return false end
      return {fn=function(state) return toBoolean(fn(state)) end}
    end
    if expr.type == 'Ident' then
      if symbols[expr.name] and depth < 64 then return evalCondition(symbols[expr.name], depth + 1) end
      if stateValues[expr.name] then
        local key = expr.name
        return {fn=function(state) return toBoolean(state[key]) end}
      end
      diagnostic('S003',expr)
      return false
    end
    if expr.type == 'Member' then
      local resolved = enumValue(expr.path, symbols)
      if resolved ~= nil then return toBoolean(resolved) end
      diagnostic('S001',expr,"Unknown enum path: '" .. (type(expr.path) == 'table' and table.concat(expr.path,'.') or 'unknown') .. "'")
      return false
    end
    return false
  end
  local compileStmt
  -- A let inside a block applies to the rest of that block only, so a block cannot change how
  -- statements outside it compile.
  local function compileBlock(body)
    local result, shadowed, order = values.array(), {}, {}
    if type(body) ~= 'table' or body == NULL then return result end
    for _, statement in ipairs(body) do
      if statement.type == 'VarAssign' then
        if shadowed[statement.name] == nil then
          order[#order+1] = statement.name
          shadowed[statement.name] = {value=symbols[statement.name],random=randomLets[statement.name]}
        end
        declareVar(statement)
        -- Kept as the parser node, like the top-level vars entries
        result[#result+1] = statement
      else
        local compiled = compileStmt(statement)
        if compiled then result[#result+1] = compiled end
      end
    end
    for _, name in ipairs(order) do
      local previous = shadowed[name]
      symbols[name]=previous.value;randomLets[name]=previous.random
    end
    return result
  end
  compileStmt = function(statement)
    if statement.type == 'IfStmt' then
      ifCount=ifCount+1
      local ifKey='if_'..ifCount
      local function resolveCondition(node,k)
        if randomize.containsRandom(node) then return resolveRandomAt(substituteSymbol(jsonClone(node),symbols,diagnostic),draws.joinKey(ifKey,'cond'..k)) or {type='Boolean',value=false} end
        return node
      end
      local function branch(k,body)
        keyScope[#keyScope+1]=ifKey..'/b'..k
        local result=compileBlock(body);table.remove(keyScope);return result
      end
      reportReadsBeforeLet(statement.condition)
      local cond = evalCondition(resolveCondition(statement.condition,0))
      local thenBranch = branch(0,statement['then'])
      local elif = values.array()
      for i, e in ipairs(statement.elif or {}) do
        reportReadsBeforeLet(e.condition)
        local branchCond=evalCondition(resolveCondition(e.condition,i))
        elif[#elif+1]={cond=branchCond,['then']=branch(i,e['then'])}
      end
      local elseBranch=branch(#elif+1,statement['else'])
      return {type='Branch',cond=cond,['then']=thenBranch,elif=elif,['else']=elseBranch}
    end
    if statement.type=='MaybeStmt' then
      local maybeKey=nextOccurrence('maybe')
      local taken=maybeDecision(statement,maybeKey)
      local savedTemp=tempIndex
      keyScope[#keyScope+1]=maybeKey
      local body=compileBlock(statement.body)
      table.remove(keyScope)
      if not taken then tempIndex=savedTemp;body=values.array() end
      return {type='Branch',cond=taken,['then']=body,elif=values.array(),['else']=values.array()}
    end
    if statement.chain and #statement.chain==1 and statement.chain[1].type=='Use'
      and (not statement.write or statement.write==NULL) and (not statement.write3d or statement.write3d==NULL) then
      local use=statement.chain[1]
      local useKey='use@'..useKeyName(use)
      local decl=resolvePartTarget(use,useKey)
      local body=values.array()
      if decl then withPart(decl,use,useKey,function(declare)
        for _,item in ipairs(decl.body) do
          if item.type=='VarAssign' then declare(item)
          elseif item.type=='MaybeStmt' or item.type=='IfStmt' or item.write and item.write~=NULL or item.write3d and item.write3d~=NULL then
            local plan=compileStmt(item);if plan then body[#body+1]=plan end
          else diagnostic('S005',use,"part '"..decl.name.."' continues a chain; use it in a chain") end
        end
      end) end
      return {type='Branch',cond=true,['then']=body,elif=values.array(),['else']=values.array()}
    end
    if statement.type == 'Break' then return {type='Break'} end
    if statement.type == 'Continue' then return {type='Continue'} end
    if statement.type == 'Return' then
      local node = {type='Return'}
      if statement.value ~= nil and statement.value ~= NULL then
        reportReadsBeforeLet(statement.value)
        node.value = evalExpr(statement.value)
      end
      return node
    end
    reportReadsBeforeLet(statement.chain)
    return processStatement(statement)
  end
  -- Statements compile in order. Lets that come after the last statement are still declared,
  -- so their own checks run.
  for index, statement in ipairs(ast.plans or {}) do
    statementIndex=index-1
    declareVarsBefore(index - 1)
    local plan = compileStmt(statement)
    if plan then plans[#plans+1] = plan end
  end
  declareVarsBefore(math.huge)
  settleElementIds(plans)
  visit(plans,function(node)
    if node.type=='Call' then
      for _,key in ipairs({'positionalsByIndex','colorSplatLimit','_letKey','_letScope','_letBody','_letOccurrence','_letName','_letCounted','_letCallName'}) do node[key]=nil end
    end
    node._letIdOrigin=nil
  end)
  activeReads = previousReads
  local render = ast.render and ast.render ~= NULL and ast.render.name or NULL
  local result = {plans=plans,diagnostics=diagnostics,render=render,vars=arraycopy(ast.vars),searchNamespaces=arraycopy(searchOrder)}
  if ast.seed then result.seed=programSeed end
  if ast.gamut then result.gamut=ast.gamut.value end
  if ast.migration then result.migration=ast.migration.value end
  if ast.parts then result.parts=copy(ast.parts) end
  if drawsAnything then result.draws=true end
  if ast.shaders then result.shaders = ast.shaders.value end
  if ast.trailingComments then result.trailingComments=copy(ast.trailingComments) end
  return result
end

return M
