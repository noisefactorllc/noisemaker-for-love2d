local root=love.filesystem.getSource()..'/../../..'
package.path=root..'/?.lua;'..root..'/?/init.lua;'..package.path
local renderer=require('noisemaker.runtime.renderer')
local function red(instance,time)
 local canvas,errors=instance:render{time=time}
 assert(canvas,errors and errors[1].message)
 local data=canvas:newImageData();local value=data:getPixel(0,0);data:release()
 return value
end
local function near(value,expected,label)
 assert(math.abs(value-expected)<.003,label..': '..value..' ~= '..expected)
end
local copy='uniform vec2 resolution;uniform sampler2D src;out vec4 fragColor;void main(){fragColor=texture(src,gl_FragCoord.xy/resolution);}'
local function stateGraph(shaders)
 return {shaders=shaders,passes={
  {id='step',program='step',stepIndex=0,inputs={prior='global_sim_state'},outputs={color='global_sim_state'},uniforms={gain=.1}},
  {id='draw',program='draw',inputs={src='global_sim_state'},outputs={color='global_o0'}},
 },programs={step={glsl='uniform vec2 resolution;uniform sampler2D prior;uniform float gain;out vec4 fragColor;void main(){fragColor=vec4(texture(prior,gl_FragCoord.xy/resolution).r+gain,0.0,0.0,1.0);}'},
 draw={glsl=copy}},textures={},allocations={},renderSurface='o0'}
end
local function run()
 local modern,modernErrors=renderer.new({
  shaders=require('noisemaker.compiler.values').NULL,
  passes={{id='modern',program='modern',inputs={},outputs={color='global_o0'}}},
  programs={modern={glsl='#include "shared/hash.glsl"\nout vec4 fragColor;void main(){fragColor=vec4(nm_hash_u32(42u)!=0u?1.0:0.0,0.0,0.0,1.0);}'}},
  textures={},allocations={},renderSurface='o0',
 },{width=4,height=4})
 assert(modern,modernErrors and modernErrors[1] and modernErrors[1].message)
 near(red(modern,0),1,'null shaders tag retains modern shared includes');modern:release()
 local instance=assert(renderer.new(stateGraph(),{width=4,height=4}))
 near(red(instance,0),.1,'start')
 near(red(instance,0),.1,'same time')
 near(red(instance,1/600),.2,'next step')
 near(red(instance,3/600),.4,'catch up')
 assert(instance:setParameter(0,'gain',.2))
 near(red(instance,3/600),.6,'stopped edit')
 near(red(instance,3/600),.6,'edit occurs once')
 assert(instance:reset())
 near(red(instance,3/600),.2,'reset starts at the current time')
 assert(instance:resize(4,4))
 near(red(instance,3/600),.2,'reused state retains its clock')
 assert(instance:resize(8,4))
 near(red(instance,3/600),.2,'recreated state starts immediately')
 instance:release()
 local legacy=assert(renderer.new(stateGraph('1'),{width=4,height=4}))
 near(red(legacy,0),.1,'legacy start');near(red(legacy,0),.2,'legacy render clock')
 legacy:release()
 local graph={passes={
  {id='seed',program='seed',inputs={},outputs={color='seed'}},
  {id='state',program='state',inputs={seed='seed',prior='global_sim_state'},outputs={color='global_sim_state'}},
  {id='copy',program='copy',inputs={src='seed'},outputs={color='middle'}},
  {id='half',program='half',inputs={src='middle'},outputs={color='scratch'}},
  {id='present',program='copy',inputs={src='scratch'},outputs={color='global_o0'}},
 },programs={
  seed={glsl='out vec4 fragColor;void main(){fragColor=vec4(.5,0.0,0.0,1.0);}'},
  state={glsl='uniform vec2 resolution;uniform sampler2D seed;uniform sampler2D prior;out vec4 fragColor;void main(){fragColor=texture(prior,gl_FragCoord.xy/resolution)+texture(seed,gl_FragCoord.xy/resolution)*.01;}'},
  copy={glsl=copy},
  half={glsl='uniform vec2 resolution;uniform sampler2D src;out vec4 fragColor;void main(){fragColor=texture(src,gl_FragCoord.xy/resolution)*.5;}'},
 },textures={seed={width='screen',height='screen'},middle={width='screen',height='screen'},scratch={width='screen',height='screen'}},
 allocations={seed='phys_0',scratch='phys_0'},renderSurface='o0'}
 local pooled=assert(renderer.new(graph,{width=4,height=4,texturePooling=true}))
 for _=1,3 do near(red(pooled,.25),.25,'draw must retain the last simulation input') end
 pooled:release()
 print('fixed-step simulation preserves unchanged time, catch-up, edit, reset, resize, legacy timing and held draw inputs')
end
function love.load()
 local ok,err=xpcall(run,debug.traceback)
 if not ok then io.stderr:write(type(err)=='table' and require('noisemaker.json').encode(err) or tostring(err),'\n') end
 love.event.quit(ok and 0 or 1)
end
