local lexer = require('noisemaker.compiler.lexer')
local parser = require('noisemaker.compiler.parser')
local validator = require('noisemaker.compiler.validator')
local expander = require('noisemaker.compiler.expander')
local resources = require('noisemaker.compiler.resources')
local normalize = require('noisemaker.compiler.normalize')
local registry = require('noisemaker.catalog.registry')
local legacy1x = require('noisemaker.catalog.legacy_1x')
local values = require('noisemaker.compiler.values')

local M = {}

local function fail(stage, err)
  if type(err)=='table' and err.diagnostic then return {err.diagnostic} end
  return {{stage=stage,severity='error',code=type(err)=='table' and err.code or 'ERR_'..stage:upper(),
    message=type(err)=='table' and err.message or tostring(err)}}
end

function M.compile(source,options)
  options=options or {}
  local ok,tokens=pcall(lexer.lex,source)
  if not ok then return nil,fail('lexer',tokens) end
  local ast
  ok,ast=pcall(parser.parse,tokens)
  if not ok then return nil,fail('parser',ast) end

  local requestedShaders = nil
  local legacyEdition = nil
  if ast.shaders ~= nil then
    requestedShaders = type(ast.shaders) == 'table' and ast.shaders.value or ast.shaders
    if options.legacy1xStore == false then
      return nil, {{
        stage = 'compiler',
        severity = 'error',
        code = 'ERR_UNSUPPORTED_SHADERS_EDITION',
        message = "ERR_UNSUPPORTED_SHADERS_EDITION: no legacy 1.x store available for 'shaders " .. tostring(requestedShaders) .. "'",
      }}
    end
    local edition, edErr = legacy1x.getEdition(requestedShaders)
    if not edition then
      return nil, {{
        stage = 'compiler',
        severity = 'error',
        code = edErr and edErr.code or 'ERR_UNSUPPORTED_SHADERS_EDITION',
        message = edErr and edErr.message or ('ERR_UNSUPPORTED_SHADERS_EDITION: ' .. tostring(requestedShaders)),
      }}
    end
    legacyEdition = legacy1x.overlayUserEffects(edition, registry.getAllEffects())
  end

  local function runStages()
    local validated
    ok,validated=pcall(validator.validate,ast)
    if not ok then return nil,fail('semantic',validated) end
    for _,item in ipairs(validated.diagnostics or {}) do
      if item.severity=='error' then return nil,validated.diagnostics end
    end
    local expandOptions = options
    if legacyEdition then
      expandOptions = {}
      for k,v in pairs(options) do expandOptions[k]=v end
      expandOptions.shaderCatalog = legacyEdition
      expandOptions.strictLegacyShaders = true
    end
    local expansion
    ok,expansion=pcall(expander.expand,validated,expandOptions)
    if not ok then return nil,fail('expansion',expansion) end
    if expansion.errors and #expansion.errors>0 then
      local diagnostics={}
      for _,item in ipairs(expansion.errors) do
        diagnostics[#diagnostics+1]={stage='expansion',severity='error',code=item.code or 'ERR_EXPANSION_FAILED',message=item.message,step=item.step}
      end
      return nil,diagnostics
    end
    local graph={id=normalize.hashSource(source),source=source,passes=expansion.passes,programs=expansion.programs,
      allocations=resources.allocateResources(expansion.passes),
      textures=normalize.extractTextureSpecs(expansion.passes,options,expansion.textureSpecs),
      renderSurface=expansion.renderSurface,mediaSteps=expansion.mediaSteps}
    graph.camera={source='default',fields={pos=values.array{0,0,5},target=values.array{0,0,0},
      up=values.array{0,1,0},fov=60,height=2,near=.1,far=1000},bound=values.array()}
    graph.gamut=validated.gamut or require('noisemaker.compiler.values').NULL
    graph.shaders=require('noisemaker.compiler.values').NULL
    graph.stepStateKeys=expansion.stepStateKeys
    if next(expansion.elementKeys) then graph.elementKeys=expansion.elementKeys end
    if validated.shaders ~= nil then
      graph.shaders = type(validated.shaders) == 'table' and validated.shaders.value or validated.shaders
    end
    if legacyEdition then
      graph.shadersEdition = legacyEdition.edition
    end
    return graph,validated.diagnostics
  end

  if legacyEdition then
    return registry.withCatalog(legacyEdition, runStages)
  end
  return runStages()
end

M.lex=lexer.lex
M.parse=parser.parse
M.validate=validator.validate
M.expand=expander.expand
M.allocateResources=resources.allocateResources
M.hashSource=normalize.hashSource
return M
