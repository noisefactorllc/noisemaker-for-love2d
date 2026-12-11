local clock=require('noisemaker.runtime.simulation_clock')
local simulation=require('noisemaker.runtime.simulation')
local function close(a,b) assert(math.abs(a-b)<1e-12,tostring(a)..' ~= '..tostring(b)) end
local same=clock.new(10)
assert(same.stepsPerLoop==600)
for i=1,8 do
 local result=same:advance(0.25)
 assert(#result.steps==(i==1 and 1 or 0),'unchanged time must not advance simulation')
 if i==1 then assert(result.start and result.steps[1]==150) end
 assert(result.deltaTime==0)
end
assert(same.stepsSinceStart==1)
for _,fps in ipairs({24,30,60}) do
 local c=clock.new(10)
 local steps={}
 for frame=0,fps do
  for _,step in ipairs(c:advance(frame/(fps*10)).steps) do steps[#steps+1]=step end
 end
 assert(#steps==61,'display rate must sample the same step sequence')
 for i,step in ipairs(steps) do assert(step==i-1) end
end
local wrap=clock.new(1)
assert(wrap:advance(.99).steps[1]==59)
local wrapped=wrap:advance(0)
assert(#wrapped.steps==1 and wrapped.steps[1]==60)
close(wrapped.deltaTime,.01);assert(wrap:stepTime(60)==0)
local ordered=clock.new(1);ordered:advance(.9)
assert(ordered:advance(.1).deltaTime==0.19999999999999996,'wrap delta must retain the core operation order')
local edit=clock.new(10);edit:advance(0);edit:markEdit()
local edited=edit:advance(0)
assert(edited.edit and #edited.steps==1 and edited.steps[1]==1)
assert(#edit:advance(0).steps==0)
assert(edit:advance(1/600).steps[1]==1,'an edit must not move the time grid')
local jump=clock.new(10);jump:advance(0)
local jumped=jump:advance(.5)
assert(jumped.discontinuity and #jumped.steps==1 and jumped.steps[1]==300)
for _,invalid in ipairs({0/0,math.huge,-math.huge,'bad'}) do
 local result=jump:advance(invalid)
 assert(#result.steps==0 and not result.start and result.deltaTime==0)
end
assert(#jump:advance(.5).steps==0,'invalid time must not change clock state')
jump:reset();assert(jump:advance(.5).start)
for _,duration in ipairs({0,-1,0/0,math.huge}) do assert(clock.new(duration).stepsPerLoop==1) end
assert(clock.new(1e308).stepsPerLoop==2251799813685247)

local graph={passes={
 {inputs={},outputs={color='seed'}},
 {inputs={seed='seed',prior='global_history'},outputs={state='global_history'}},
 {inputs={state='global_history'},outputs={color='global_o0'}},
},textures={seed={width='screen',height='screen'},global_history={width='screen',height='screen'}}}
local plan=simulation.analyze(graph,257,129,{})
assert(plan.stepPasses[1] and plan.stepPasses[2] and not plan.stepPasses[3])
assert(plan.stateKeys['global:history'] and plan.heldTextures.seed)
assert(not plan.stepSurfaces.history and plan.drawSurfaces.o0)
local stateless=simulation.analyze({passes={
 {inputs={source='global_o1'},outputs={color='temporary'}},
 {inputs={source='temporary'},outputs={color='global_o0'}},
},textures={}},257,129,{})
assert(not next(stateless.stepPasses),'read-only surfaces must not create simulation state')
local partial=simulation.analyze({passes={{drawMode='points',outputs={color='global_trail'}}},textures={}},257,129,{})
assert(partial.stepPasses[1] and partial.stateKeys['global:trail'])
local volume=simulation.analyze({passes={{viewport={width=32,height=32},outputs={color='volume'}}},
 textures={volume={width=32,height=32}}},257,129,{})
assert(not next(volume.stepPasses),'a full volume viewport is a definite write')
print('fixed-step clock and simulation phase checks passed')
