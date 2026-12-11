local registry = require('noisemaker.catalog.registry')
local compilerValues = require('noisemaker.compiler.values')
local M = {}

local function isRecord(object)
  return type(object) == 'table' and not compilerValues.isArray(object)
end
local function values(object)
  local result = {}
  if not isRecord(object) then return result end
  for _, key in ipairs(registry.keys(object)) do result[#result + 1] = object[key] end
  return result
end

local function outputTextures(pass)
  local result = {}
  if not isRecord(pass) then return result end
  for _, field in ipairs({'outputs', 'storageTextures'}) do
    for _, id in ipairs(values(pass[field])) do
      if type(id) == 'string' and id ~= '' then result[#result + 1] = id end
    end
  end
  return result
end

local function inputAliases(passes)
  local written, aliases = {}, {}
  for _, pass in ipairs(passes) do
    for _, id in ipairs(outputTextures(pass)) do written[id] = true end
  end
  for i, pass in ipairs(passes) do
    if isRecord(pass) and type(pass.nodeId) == 'string' and pass.nodeId ~= '' then
      local ownId = pass.stateId
      if ownId == nil or compilerValues.isNull(ownId) then ownId = pass.nodeId end
      if type(ownId) == 'string' and ownId ~= '' then
        for _, id in ipairs(values(pass.inputs)) do
          if type(id) == 'string' and not written[id] and not aliases[id]
            and (id == ownId .. '_inputTex' or id == ownId .. '_inputColor') then
            for j = i - 1, 1, -1 do
              for _, upstream in ipairs(outputTextures(passes[j])) do
                if type(upstream) == 'string' and upstream ~= pass.nodeId .. '_out' and upstream:match('^node_%d+_out$') then
                  aliases[id] = upstream; break
                end
              end
              if aliases[id] then break end
            end
          end
        end
      end
    end
  end
  return aliases
end

function M.analyzeLiveness(passes)
  local lifetime = {}
  if type(passes) ~= 'table' then return lifetime end
  local aliases = inputAliases(passes)
  local function touch(id, index)
    if type(id) ~= 'string' or id == '' or id:sub(1, 7) == 'global_' then return end
    local span = lifetime[id]
    if not span then lifetime[id] = {start = index, ['end'] = index}
    else
      if index < span.start then span.start = index end
      if index > span['end'] then span['end'] = index end
    end
  end
  for i, pass in ipairs(passes) do
    if isRecord(pass) then
      for _, id in ipairs(values(pass.inputs)) do touch(aliases[id] or id, i - 1) end
      for _, id in ipairs(outputTextures(pass)) do touch(id, i - 1) end
    end
  end
  return lifetime
end

function M.allocateResources(passes)
  if type(passes) ~= 'table' then return {} end
  local lifetime = M.analyzeLiveness(passes)
  local aliases = inputAliases(passes)
  local allocations, free, physicalCount = {}, {}, 0
  for i, pass in ipairs(passes) do
    if isRecord(pass) then
      local index = i - 1
      for _, id in ipairs(outputTextures(pass)) do
        if type(id) == 'string' and id:sub(1, 7) ~= 'global_' and not allocations[id] then
          local freeIndex
          for j, slot in ipairs(free) do
            if slot.availableAfter < index then freeIndex = j; break end
          end
          if freeIndex then
            allocations[id] = table.remove(free, freeIndex).id
          else
            allocations[id] = 'phys_' .. physicalCount
            physicalCount = physicalCount + 1
          end
        end
      end
      local seen = {}
      local touched = {}
      for _, id in ipairs(values(pass.inputs)) do
        touched[#touched + 1] = aliases[id] or id
      end
      for _, id in ipairs(outputTextures(pass)) do touched[#touched + 1] = id end
      for _, id in ipairs(touched) do
        if type(id) == 'string' and id ~= '' and id:sub(1, 7) ~= 'global_' and not seen[id] then
          seen[id] = true
          local span = lifetime[id]
          if span and span['end'] == index and allocations[id] then
            free[#free + 1] = {id = allocations[id], availableAfter = index}
          end
        end
      end
    end
  end
  return allocations
end

return M
