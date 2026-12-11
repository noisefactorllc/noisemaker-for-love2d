// Qualification scope follows the pinned language stability contract.
export function experimentalSource(source, lex) {
  let tokens
  try { tokens = lex(source).filter(t => t.type !== 'COMMENT') } catch { return [] }
  const reasons = new Set(), stack = []
  for (let i = 0; i < tokens.length; i++) {
    const token = tokens[i], top = stack.at(-1)
    if (top?.call && top.argument && !['RPAREN', 'COMMA'].includes(token.type)) {
      const keyword = token.type === 'IDENT' && tokens[i + 1]?.type === 'COLON'
      top[keyword ? 'keyword' : 'positional'] = true
      top.argument = false
    }
    if (['LPAREN', 'LBRACKET', 'LBRACE'].includes(token.type)) {
      const previous = tokens[i - 1]
      if(token.type==='LBRACE'&&['COLON','LPAREN','LBRACKET','COMMA','EQUAL'].includes(previous?.type))reasons.add('lang.objectLiteral')
      const name = token.type === 'LPAREN' && previous && /^[A-Za-z_][A-Za-z_0-9]*$/.test(previous.lexeme) ? previous.lexeme : null
      if (name === 'camera' || name === 'scene') reasons.add('scene')
      stack.push({type: token.type, call: name, argument: true})
    } else if (['RPAREN', 'RBRACKET', 'RBRACE'].includes(token.type)) {
      const frame = stack.pop()
      // write() and write3d() have their own surface-and-id grammar.
      if (frame?.positional && frame.keyword && !['use', 'midi', 'audio', 'write', 'write3d'].includes(frame.call)) reasons.add('lang.mixedArguments')
    } else if (token.type === 'COMMA' && top?.call) top.argument = true
  }
  return [...reasons].sort()
}
