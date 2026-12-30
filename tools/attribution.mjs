const isCount = value => typeof value === 'number' && Number.isFinite(value)
const positiveCount = value => isCount(value) && value > 0

export function authoredAttributionTarget(filename, declaredEffects, catalogEffects) {
  if (typeof filename !== 'string' || !Array.isArray(declaredEffects) || !Array.isArray(catalogEffects)) return null
  // Two catalog ids can flatten to one fixture name (`render/a_b` and `render_a/b`);
  // an ambiguous name is not exact, so it must not attribute either effect.
  const matches = [...new Set(catalogEffects.filter(effect =>
    typeof effect === 'string' && effect.replace('/', '_') + '.json' === filename))]
  if (matches.length !== 1 || !declaredEffects.includes(matches[0])) return null
  return matches[0]
}

export function rgbContrast(left, right) {
  const pixels = value => value instanceof Uint8Array
  if (!pixels(left) || !pixels(right) || !left.length || left.length !== right.length || left.length % 4) return null
  let changedRgbPixels = 0, maxRgbDelta = 0
  for (let i = 0; i < left.length; i += 4) {
    let delta = 0
    for (let channel = 0; channel < 3; channel++) delta = Math.max(delta, Math.abs(left[i + channel] - right[i + channel]))
    if (delta > 0) changedRgbPixels++
    maxRgbDelta = Math.max(maxRgbDelta, delta)
  }
  return {changedRgbPixels, maxRgbDelta}
}

export function effectEvidenceKind(target, contributingEffects, control) {
  if (typeof target?.target !== 'string' || !target.target || !positiveCount(target.observedPasses) ||
      !positiveCount(target.outputRgbPixels) || target.readbackErrors !== 0 ||
      !Array.isArray(contributingEffects) || !contributingEffects.includes(target.target)) return null
  if (positiveCount(target.changedRgbPixels)) return 'rgb-transform'
  // loopEnd copies input unchanged; its observable operation is feedback storage.
  if (target.target !== 'render/loopEnd' || !positiveCount(target.stateWriteComparisons) ||
      !positiveCount(target.stateChangedRgbPixels) || !positiveCount(target.stateOutputRgbPixels) ||
      !positiveCount(target.feedbackReadPasses) || control?.matched !== true) return null
  for (const side of [control.reference, control.candidate])
    if (!positiveCount(side?.changedRgbPixels) || !isCount(side?.maxRgbDelta) || !(side.maxRgbDelta > 2)) return null
  return 'feedback-state-transfer'
}
