local root=love.filesystem.getSource()..'/../../..'
package.path=root..'/?.lua;'..root..'/?/init.lua;'..package.path
local renderer=require('noisemaker.runtime.renderer')
local function near(a,b)return math.abs(a-b)<.002 end
local red='out vec4 fragColor;void main(){fragColor=vec4(1,0,0,1);}'
local green='out vec4 fragColor;void main(){fragColor=vec4(0,1,0,1);}'
local copy='uniform sampler2D sourceTex;out vec4 fragColor;void main(){fragColor=texelFetch(sourceTex,ivec2(gl_FragCoord.xy),0);}'
local function graph(clear)
 local clearPass={id='add',program='green',inputs={},outputs={fragColor='t'},blend={'ONE','ONE'},uniforms={}}
 if clear~=nil then clearPass.clear=clear end
 return {passes={
   {id='seed',program='red',inputs={},outputs={fragColor='t'},uniforms={}},
   clearPass,
   {id='present',program='copy',inputs={sourceTex='t'},outputs={fragColor='global_o0'},uniforms={}}},
  programs={red={glsl=red},green={glsl=green},copy={glsl=copy}},
  textures={t={width='screen',height='screen',format='rgba16f'}},allocations={},renderSurface='o0'}
end
local function run()
 -- Upstream clears bound colour attachments to transparent black whenever a
 -- pass sets clear, on effect passes as well as scene passes: the additive
 -- green pass must not accumulate onto the seeded red content.
 for _,case in ipairs({{true,{0,1,0,1}},{nil,{1,1,0,2}},{false,{1,1,0,2}}}) do
  local r,diagnostics=renderer.new(graph(case[1]),{width=8,height=8});assert(r,diagnostics and diagnostics[1].message)
  local out,errors=r:render{};assert(out,errors and errors[1].message)
  local image=r.resources.textures.t:newImageData()
  local cr,cg,cb,ca=image:getPixel(3,4)
  assert(near(cr,case[2][1]) and near(cg,case[2][2]) and near(cb,case[2][3]) and near(ca,case[2][4]),
   string.format('clear=%s pixel %.4f %.4f %.4f %.4f',tostring(case[1]),cr,cg,cb,ca))
  image:release();r:release()
 end
 print('PASS-CLEAR an effect pass with clear starts from transparent black; passes without clear keep prior content')
end
function love.load()local ok,err=xpcall(run,debug.traceback);if not ok then io.stderr:write(tostring(err),'\n')end;love.event.quit(ok and 0 or 1)end
