local root=love.filesystem.getSource()..'/../../..'
package.path=root..'/?.lua;'..root..'/?/init.lua;'..package.path
local renderer=require('noisemaker.runtime.renderer')
local blue='out vec4 fragColor;void main(){fragColor=vec4(0,0,1,1);}'
local green='out vec4 fragColor;void main(){fragColor=vec4(0,1,0,1);}'
local copy='uniform sampler2D sourceTex;out vec4 fragColor;void main(){fragColor=texelFetch(sourceTex,ivec2(gl_FragCoord.xy),0);}'
local size=16
-- Upstream test_pass_viewport_render: texture-output passes honor authored
-- viewport boxes; authored y addresses the bottom row of the texture.
local function assertBox(image,box,inside,outside,label)
 for py=0,size-1 do
  local yBottom=size-1-py
  for px=0,size-1 do
   local inBox=px>=box.x and px<box.x+box.w and yBottom>=box.y and yBottom<box.y+box.h
   local expected=inBox and inside or outside
   local r,g,b=image:getPixel(px,py)
   assert(r==expected[1] and g==expected[2] and b==expected[3],
    string.format('%s at (%d,%d) yBottom=%d got %.3f %.3f %.3f want %.3f %.3f %.3f',
     label,px,py,yBottom,r,g,b,expected[1],expected[2],expected[3]))
  end
 end
end
local function graph(viewport,uniforms)
 return {passes={
   {id='base',program='blue',inputs={},outputs={fragColor='t'},uniforms=uniforms or {}},
   {id='inset',program='green',inputs={},outputs={fragColor='t'},uniforms=uniforms or {},viewport=viewport},
   {id='present',program='copy',inputs={sourceTex='t'},outputs={fragColor='global_o0'},uniforms={}}},
  programs={blue={glsl=blue},green={glsl=green},copy={glsl=copy}},
  textures={t={width='screen',height='screen',format='rgba8'}},allocations={},renderSurface='o0'}
end
local function run()
 -- Legacy numeric box passes through unchanged.
 local r,diagnostics=renderer.new(graph({x=2,y=3,w=6,h=4}),{width=size,height=size});assert(r,diagnostics and diagnostics[1].message)
 local out,errors=r:render{};assert(out,errors and errors[1].message)
 assertBox(r.resources.textures.t:newImageData(),{x=2,y=3,w=6,h=4},{0,1,0},{0,0,1},'legacy box')
 r:release()
 -- Omitted origins resolve to 0 and the width/height keys resolve.
 r,diagnostics=renderer.new(graph({width=5,height=4}),{width=size,height=size});assert(r,diagnostics and diagnostics[1].message)
 out,errors=r:render{};assert(out,errors and errors[1].message)
 assertBox(r.resources.textures.t:newImageData(),{x=0,y=0,w=5,h=4},{0,1,0},{0,0,1},'omitted origin')
 r:release()
 -- Param-driven specs resolve per frame and track uniform updates.
 r,diagnostics=renderer.new(graph({x={param='vx'},y={param='vy'},w={param='vw'},h={param='vh'}}),{width=size,height=size});assert(r,diagnostics and diagnostics[1].message)
 r.uniforms.vx,r.uniforms.vy,r.uniforms.vw,r.uniforms.vh=1,2,4,3
 out,errors=r:render{};assert(out,errors and errors[1].message)
 assertBox(r.resources.textures.t:newImageData(),{x=1,y=2,w=4,h=3},{0,1,0},{0,0,1},'dynamic initial')
 r.uniforms.vx,r.uniforms.vy,r.uniforms.vw,r.uniforms.vh=8,6,7,5
 out,errors=r:render{};assert(out,errors and errors[1].message)
 assertBox(r.resources.textures.t:newImageData(),{x=8,y=6,w=7,h=5},{0,1,0},{0,0,1},'dynamic updated')
 r:release()
 -- An MRT pass applies the viewport box to every colour output.
 local mrt='layout(location=0) out vec4 a;layout(location=1) out vec4 b;void main(){a=vec4(1,0,0,1);b=vec4(0,1,0,1);}'
 local mrtGraph={passes={
   {id='mrtInset',program='mrt',inputs={},outputs={a='t',b='other'},uniforms={},viewport={x=2,y=3,w=6,h=4}},
   {id='present',program='copy',inputs={sourceTex='t'},outputs={fragColor='global_o0'},uniforms={}}},
  programs={mrt={glsl=mrt},copy={glsl=copy}},
  textures={t={width='screen',height='screen',format='rgba8'},other={width='screen',height='screen',format='rgba8'}},allocations={},renderSurface='o0'}
 r,diagnostics=renderer.new(mrtGraph,{width=size,height=size});assert(r,diagnostics and diagnostics[1].message)
 out,errors=r:render{};assert(out,errors and errors[1].message)
 assertBox(r.resources.textures.t:newImageData(),{x=2,y=3,w=6,h=4},{1,0,0},{0,0,0},'mrt output 0')
 assertBox(r.resources.textures.other:newImageData(),{x=2,y=3,w=6,h=4},{0,1,0},{0,0,0},'mrt output 1')
 r:release()
 print('PASS-VIEWPORT texture-output passes honor authored viewport boxes with bottom-origin y')
end
function love.load()local ok,err=xpcall(run,debug.traceback);if not ok then io.stderr:write(tostring(err),'\n')end;love.event.quit(ok and 0 or 1)end
