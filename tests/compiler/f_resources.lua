local resources = require('noisemaker.compiler.resources')
local failures = {}
local function check(ok, message)
  if not ok then failures[#failures + 1] = message end
end

local storagePasses = {
  {nodeId='node_0', storageTextures={state='node_0_out'}},
  {nodeId='node_1', inputs={inputTex='node_1_inputTex'}, outputs={color='node_1_out'}},
}
local live = resources.analyzeLiveness(storagePasses)
local allocated = resources.allocateResources(storagePasses)
check(live.node_0_out and live.node_0_out.start == 0 and live.node_0_out['end'] == 1,
  'storage texture writes must participate in upstream alias liveness')
check(allocated.node_0_out and allocated.node_1_out and allocated.node_0_out ~= allocated.node_1_out,
  'overlapping storage and render outputs must have distinct allocations')

local inheritedPasses = {
  {nodeId='node_0', outputs={color='node_0_out'}},
  {nodeId='node_1', stateId='shared', inputs={inputTex='shared_inputTex'}, outputs={color='node_1_out'}},
}
live = resources.analyzeLiveness(inheritedPasses)
check(live.node_0_out and live.node_0_out['end'] == 1 and not live.shared_inputTex,
  'pipeline input aliases must use the inherited state id')

allocated = resources.allocateResources({
  {outputs={color='orphan'}},
  {outputs={left='left', right='right'}},
})
check(allocated.orphan == allocated.left and allocated.left ~= allocated.right,
  'an unread output must release its slot after its last write')

allocated = resources.allocateResources({
  {outputs={color='first'}},
  {inputs={a='first', b='first'}, outputs={color='first'}, storageTextures={state='first'}},
  {outputs={left='left', right='right'}},
})
check(allocated.first == allocated.left and allocated.left ~= allocated.right,
  'a texture touched through multiple bindings must release its slot once')

assert(#failures == 0, table.concat(failures, '\n'))
