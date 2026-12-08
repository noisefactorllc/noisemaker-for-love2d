-- Isolated read-only store of immutable legacy 1.x release editions
-- (noisemaker/legacy_1x/{editions.json,catalog.json,shaders.json}).
-- Never reads rolling noisemaker/catalog/definitions.* or noisemaker/shaders/source/.

local json = require('noisemaker.json')

local M = {}

local location = debug.getinfo(1, 'S').source:sub(2)
local packageRoot = location:match('^(.*)[/\\]noisemaker[/\\]catalog[/\\]legacy_1x%.lua$')

local storeCache = nil
local editionCache = {}

local function readFile(relPath)
  if love and love.filesystem then
    local contents = love.filesystem.read(relPath)
    if type(contents) == 'string' then return contents end
  end
  if packageRoot then
    local file = io.open(packageRoot .. '/' .. relPath, 'rb')
    if file then
      local contents = file:read('*a')
      file:close()
      return contents
    end
  end
  return nil
end

local function loadStore()
  if storeCache then return storeCache end
  local editionsRaw = readFile('noisemaker/legacy_1x/editions.json')
  local catalogRaw = readFile('noisemaker/legacy_1x/catalog.json')
  local shadersRaw = readFile('noisemaker/legacy_1x/shaders.json')
  if not editionsRaw or not catalogRaw or not shadersRaw then
    return nil, {
      code = 'ERR_UNSUPPORTED_SHADERS_EDITION',
      message = 'ERR_UNSUPPORTED_SHADERS_EDITION: bundled legacy 1.x shader store is missing',
    }
  end
  local okE, editionsDoc = pcall(json.decode, editionsRaw)
  local okC, catalogBlobs = pcall(json.decode, catalogRaw)
  local okS, shaderBlobs = pcall(json.decode, shadersRaw)
  if not okE or not okC or not okS or type(editionsDoc) ~= 'table' or type(editionsDoc.editions) ~= 'table' then
    return nil, {
      code = 'ERR_UNSUPPORTED_SHADERS_EDITION',
      message = 'ERR_UNSUPPORTED_SHADERS_EDITION: bundled legacy 1.x shader store is corrupt',
    }
  end
  storeCache = {
    lineMap = editionsDoc.lineMap or {},
    editions = editionsDoc.editions,
    catalogBlobs = catalogBlobs,
    shaderBlobs = shaderBlobs,
  }
  return storeCache
end

function M.resolveEdition(requested)
  if type(requested) ~= 'string' or #requested == 0 then
    return nil, {
      code = 'ERR_UNSUPPORTED_SHADERS_EDITION',
      message = "ERR_UNSUPPORTED_SHADERS_EDITION: invalid shaders edition '" .. tostring(requested) .. "'",
    }
  end
  local store, err = loadStore()
  if not store then return nil, err end
  local canonical = store.lineMap[requested]
  if not canonical and store.editions[requested] then
    canonical = requested
  end
  if not canonical or not store.editions[canonical] then
    return nil, {
      code = 'ERR_UNSUPPORTED_SHADERS_EDITION',
      message = "ERR_UNSUPPORTED_SHADERS_EDITION: shaders edition '" .. requested .. "' is not bundled",
    }
  end
  return canonical
end

function M.getEdition(requested)
  local canonical, err = M.resolveEdition(requested)
  if not canonical then return nil, err end
  if editionCache[canonical] then return editionCache[canonical] end

  local store = storeCache
  local ed = store.editions[canonical]
  local effects = {}
  local shaderIndex = {}

  for _, ref in ipairs(ed.effects or {}) do
    local defRaw = store.catalogBlobs[ref.defHash]
    if type(defRaw) ~= 'string' then
      return nil, {
        code = 'ERR_UNSUPPORTED_SHADERS_EDITION',
        message = 'ERR_UNSUPPORTED_SHADERS_EDITION: missing definition blob for ' .. tostring(ref.key) .. ' in ' .. canonical,
      }
    end
    local def = json.decode(defRaw)
    local id = ref.key
    local ns = ref.namespace
    local name = ref.name
    local func = ref.func or def.func
    effects[id] = def
    effects[ns .. '.' .. name] = def
    if func then
      effects[func] = def
      effects[ns .. '.' .. func] = def
    end
    local progMap = {}
    for prog, stages in pairs(ref.shaders or {}) do
      if prog ~= '__nm_order' and type(stages) == 'table' then
        progMap[prog] = stages
      end
    end
    shaderIndex[id] = progMap
    if func and func ~= name then
      shaderIndex[ns .. '/' .. func] = progMap
    end
  end

  local edition = {
    edition = canonical,
    tag = ed.tag,
    revision = ed.revision,
    contentDigest = ed.contentDigest,
    effects = effects,
    getEffect = function(name)
      return effects[name]
    end,
    getAllEffects = function()
      return effects
    end,
    get = function(effectId, program)
      local progMap = shaderIndex[effectId]
      local stages = progMap and progMap[program]
      if not stages then
        return nil, {
          code = 'ERR_MISSING_LEGACY_SHADER',
          message = 'ERR_MISSING_LEGACY_SHADER: ' .. tostring(effectId) .. '/' .. tostring(program) .. ' missing in legacy 1.x edition ' .. canonical,
        }
      end
      local result = { paths = {}, hashes = {} }
      for ext, hash in pairs(stages) do
        if ext ~= '__nm_order' and type(hash) == 'string' then
          local src = store.shaderBlobs[hash]
          if type(src) ~= 'string' then
            return nil, {
              code = 'ERR_MISSING_LEGACY_SHADER',
              message = 'ERR_MISSING_LEGACY_SHADER: corrupt shader blob ' .. hash .. ' for ' .. tostring(effectId) .. '/' .. tostring(program),
            }
          end
          result[ext] = src
          result.paths[ext] = 'legacy_1x/' .. canonical .. '/' .. effectId .. '/glsl/' .. program .. '.' .. ext
          result.hashes[ext] = hash
        end
      end
      result.vertex = result.vert
      result.fragment = result.frag or result.glsl
      result.pixel = result.fragment
      return result
    end,
  }

  editionCache[canonical] = edition
  return edition
end

function M.overlayUserEffects(edition, baseEffects)
  local userDefs = {}
  for k, v in pairs(baseEffects or {}) do
    if type(v) == 'table' and (v.namespace == 'user' or (type(k) == 'string' and k:match('^user[./]'))) then
      userDefs[v] = true
    end
  end
  if next(userDefs) == nil then return edition end
  local merged = {}
  for k, v in pairs(edition.effects) do merged[k] = v end
  for k, v in pairs(baseEffects or {}) do
    if userDefs[v] then
      merged[k] = v
    end
  end
  return {
    edition = edition.edition,
    tag = edition.tag,
    revision = edition.revision,
    contentDigest = edition.contentDigest,
    effects = merged,
    getEffect = function(name) return merged[name] end,
    getAllEffects = function() return merged end,
    get = edition.get,
  }
end

function M.getShader(requested, effectId, program)
  local edition, err = M.getEdition(requested)
  if not edition then return nil, err end
  return edition.get(effectId, program)
end

return M
