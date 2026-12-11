-- Recorded migration predecessors keep compile-time draws stable after a rename.
local entries={
  {kind="renameEffect",from="classicNoisedeck.cellRefract",to="filter.cellRefract"},
  {kind="renameEffect",from="classicNoisedeck.coalesce",to="mixer.coalesce"},
  {kind="renameEffect",from="classicNoisedeck.composite",to="mixer.composite"},
  {kind="renameEffect",from="classicNoisedeck.kaleido",to="filter.kaleido"},
  {kind="renameEffect",from="classicNoisedeck.refract",to="filter.refract"},
  {kind="renameParam",op="filter.lighting",from="heightMap",to="heightTex"},
  {kind="renameParam",op="filter.parallax",from="heightMap",to="heightTex"},
  {kind="renameParam",op="mixer.alphaMask",from="tex",to="blendTex"},
  {kind="renameParam",op="mixer.applyMode",from="tex",to="blendTex"},
  {kind="renameParam",op="mixer.blendMode",from="tex",to="blendTex"},
  {kind="renameParam",op="mixer.cellSplit",from="tex",to="blendTex"},
  {kind="renameParam",op="mixer.centerMask",from="tex",to="blendTex"},
  {kind="renameParam",op="mixer.coalesce",from="tex",to="blendTex"},
  {kind="renameParam",op="mixer.composite",from="tex",to="blendTex"},
  {kind="renameParam",op="mixer.distortion",from="tex",to="displacementTex"},
  {kind="renameParam",op="mixer.focusBlur",from="tex",to="depthTex"},
  {kind="renameParam",op="mixer.mashup",from="source",to="baseTex"},
  {kind="renameParam",op="mixer.mashup",from="layer0_tex",to="layer0Tex"},
  {kind="renameParam",op="mixer.mashup",from="layer1_tex",to="layer1Tex"},
  {kind="renameParam",op="mixer.mashup",from="layer2_tex",to="layer2Tex"},
  {kind="renameParam",op="mixer.mashup",from="layer3_tex",to="layer3Tex"},
  {kind="renameParam",op="mixer.mashup",from="layer4_tex",to="layer4Tex"},
  {kind="renameParam",op="mixer.mashup",from="layer5_tex",to="layer5Tex"},
  {kind="renameParam",op="mixer.mashup",from="layer6_tex",to="layer6Tex"},
  {kind="renameParam",op="mixer.mashup",from="layer7_tex",to="layer7Tex"},
  {kind="renameParam",op="mixer.patternMix",from="tex",to="blendTex"},
  {kind="renameParam",op="mixer.shadow",from="tex",to="blendTex"},
  {kind="renameParam",op="mixer.shapeMask",from="tex",to="blendTex"},
  {kind="renameParam",op="mixer.split",from="tex",to="blendTex"},
  {kind="renameParam",op="mixer.thresholdMix",from="tex",to="blendTex"},
  {kind="renameParam",op="mixer.uvRemap",from="tex",to="uvTex"},
  {kind="renameParam",op="render.pointsBillboardRender",from="tex",to="spriteTex"},
  {kind="renameParam",op="synth.cellularAutomata",from="tex",to="seedTex"},
  {kind="renameParam",op="synth.mnca",from="tex",to="seedTex"},
  {kind="renameParam",op="synth.navierStokes",from="tex",to="forceTex"},
  {kind="renameParam",op="synth.reactionDiffusion",from="tex",to="seedTex"},
  {kind="renameParam",op="synth.remap",from="zone0_tex",to="zone0Tex"},
  {kind="renameParam",op="synth.remap",from="zone1_tex",to="zone1Tex"},
  {kind="renameParam",op="synth.remap",from="zone2_tex",to="zone2Tex"},
  {kind="renameParam",op="synth.remap",from="zone3_tex",to="zone3Tex"},
  {kind="renameParam",op="synth.remap",from="zone4_tex",to="zone4Tex"},
  {kind="renameParam",op="synth.remap",from="zone5_tex",to="zone5Tex"},
  {kind="renameParam",op="synth.remap",from="zone6_tex",to="zone6Tex"},
  {kind="renameParam",op="synth.remap",from="zone7_tex",to="zone7Tex"},
  {kind="renameParam",op="synth.subdivide",from="tex",to="colorTex"},
  {kind="renameParam",op="synth3d.cellularAutomata3d",from="source",to="seedVol"},
  {kind="renameParam",op="synth3d.cellularAutomata3d",from="geoSource",to="seedGeo"},
  {kind="renameParam",op="synth3d.heightmap3d",from="tex",to="colorTex"},
  {kind="renameParam",op="synth3d.reactionDiffusion3d",from="source",to="seedVol"},
  {kind="renameParam",op="synth3d.reactionDiffusion3d",from="geoSource",to="seedGeo"},
  {kind="mergeEffect",from="classicNoisedeck.noise",to="synth.noise"},
  {kind="mergeEffect",from="synth.noise",to="synth.noise"},
  {kind="renameParam",op="classicNoisedeck.noise",from="xScale",to="scaleX"},
  {kind="renameParam",op="classicNoisedeck.noise",from="yScale",to="scaleY"},
  {kind="splitParam",fromOp="classicNoisedeck.noise",fromParam="refractAmt",toOp="filter.refract",toParam="amount"},
  {kind="splitParam",fromOp="classicNoisedeck.noise",fromParam="kaleido",toOp="filter.kaleido",toParam="sides"},
  {kind="splitParam",fromOp="classicNoisedeck.noise",fromParam="metric",toOp="filter.kaleido",toParam="metric"},
  {kind="splitParam",fromOp="classicNoisedeck.noise",fromParam="palette",toOp="filter.palette",toParam="index"},
  {kind="splitParam",fromOp="classicNoisedeck.noise",fromParam="cyclePalette",toOp="filter.palette",toParam="rotation"},
  {kind="splitParam",fromOp="classicNoisedeck.noise",fromParam="rotatePalette",toOp="filter.palette",toParam="offset"},
  {kind="splitParam",fromOp="classicNoisedeck.noise",fromParam="repeatPalette",toOp="filter.palette",toParam="repeat"},
  {kind="mergeEffect",from="classicNoisedeck.shapes",to="synth.shape"},
  {kind="mergeEffect",from="synth.shape",to="synth.shape"},
  {kind="splitParam",fromOp="classicNoisedeck.shapes",fromParam="palette",toOp="filter.palette",toParam="index"},
  {kind="splitParam",fromOp="classicNoisedeck.shapes",fromParam="cyclePalette",toOp="filter.palette",toParam="rotation"},
  {kind="splitParam",fromOp="classicNoisedeck.shapes",fromParam="rotatePalette",toOp="filter.palette",toParam="offset"},
  {kind="splitParam",fromOp="classicNoisedeck.shapes",fromParam="repeatPalette",toOp="filter.palette",toParam="repeat"},
  {kind="mergeEffect",from="classicNoisedeck.cellNoise",to="synth.cell"},
  {kind="mergeEffect",from="synth.cell",to="synth.cell"},
  {kind="renameParam",op="classicNoisedeck.cellNoise",from="smooth",to="cellSmooth"},
  {kind="splitEffect",fromOp="classicNoisedeck.cellNoise",toOp="filter.invert"},
  {kind="splitParam",fromOp="classicNoisedeck.cellNoise",fromParam="palette",toOp="filter.palette",toParam="index"},
  {kind="splitParam",fromOp="classicNoisedeck.cellNoise",fromParam="cyclePalette",toOp="filter.palette",toParam="rotation"},
  {kind="splitParam",fromOp="classicNoisedeck.cellNoise",fromParam="rotatePalette",toOp="filter.palette",toParam="offset"},
  {kind="splitParam",fromOp="classicNoisedeck.cellNoise",fromParam="repeatPalette",toOp="filter.palette",toParam="repeat"},
}
local M={}
local function rename(e)return e.kind=='renameEffect' or e.kind=='mergeEffect' end
local function only(test)
 local found
 for _,e in ipairs(entries) do if test(e) then if found then return nil end;found=e end end
 return found
end
local function chain(op)
 local out,seen={op},{[op]=true}
 while true do
  local e=only(function(e)return rename(e) and e.to==out[#out] end)
  if not e or seen[e.from] then return out,seen end
  out[#out+1]=e.from;seen[e.from]=true
 end
end
function M.effect(op)local c=chain(op);return c[#c] end
function M.param(op,param)
 local _,ops=chain(op);local seen={[param]=true}
 while true do
  local e=only(function(e)return e.kind=='renameParam' and ops[e.op] and e.to==param end)
  if not e or seen[e.from] then return param end
  param=e.from;seen[param]=true
 end
end
function M.merge(origin,op)
 if type(origin)~='string' or origin=='' or type(op)~='string' or op=='' then return false end
 local queue,seen,i={origin},{[origin]=true},1
 while i<=#queue do
  local current=queue[i];i=i+1
  for _,e in ipairs(entries) do
   if rename(e) and e.from==current then
    if e.to==op then return true end
    if not seen[e.to] then seen[e.to]=true;queue[#queue+1]=e.to end
   end
  end
 end
 return false
end
local function matches(e,origin,op)
 return (e.kind=='splitParam' or e.kind=='splitEffect') and (e.fromOp==origin or M.merge(origin,e.fromOp))
  and (e.toOp==op or M.merge(e.toOp,op))
end
function M.split(origin,op)
 if type(origin)~='string' or origin=='' or type(op)~='string' or op=='' then return false end
 for _,e in ipairs(entries) do if matches(e,origin,op) then return true end end
 return false
end
function M.valid(origin,op)return M.merge(origin,op) or M.split(origin,op) end
function M.splitParam(origin,op,param)
 for _,e in ipairs(entries) do
  if e.kind=='splitParam' and matches(e,origin,op) and e.toParam==param then return M.param(origin,e.fromParam) end
 end
 return M.param(origin,param)
end
return M
