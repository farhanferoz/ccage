import { expect, mock, test } from 'claude-code/testing'

const GLOBAL = '/home/me/.claude/effort-rules.json'
const PROJECT = '/cage/effort-rules.json'
const ENV = { HOME: '/home/me', CLAUDE_CONFIG_DIR: '/cage', CCAGE_EFFORT_PROJECT_FILE: PROJECT }

const FACTS = {
  model: 'opus', promptModel: 'claude-opus-5-5', surfaces: ['terminal'], tools: ['Skill'], outputStyle: null, traits: [],
}

/** Stands for the engine: files in memory, `sent` the effort each request went out with, `own` the session's own level. */
// Analytical work at xhigh, as before 29 December 2026: a level above the others, which most of these tests need.
const RAISED = { [GLOBAL]: '{"analytical":"xhigh"}' }
const world = async ($: any, on: any, given: Record<string, string> = {}, isInteractive = true, cap = 'max') => {
  const files: Record<string, string> = { ...RAISED, ...given }
  const sent: (string | undefined)[] = []
  const ran: string[] = []
  let own = 'medium'
  let returns: Promise<void> | undefined
  let failure: string | undefined
  const logged: string[] = []
  mock.env(on, ENV)
  on('command.register', () => ({ value: { command: 'effort-rules' } }))
  on('session.start', (_: any, e: any) => ({ cwd: e.cwd }))
  on('session.end', (_: any, e: any) => ({ sessionId: e.sessionId }))
  on('session.id', () => ({ value: 's1' }))
  const rows: { role: string; text: string; toolUses: never[] }[] = []
  on('session.messages', () => ({ value: rows }))
  on('session.cwd', () => ({ value: '/repo' }))
  on('ui.status', () => ({ value: undefined }))
  on('ui.toast', () => ({ value: undefined }))
  on('process.run', (_: any, e: any) => {
    logged.push(String((e.command ?? e.argv ?? e.args)?.at(-1)))
    return { value: { exitCode: 0, stdout: '', stderr: '' } }
  })
  on('fs.exists', (_: any, e: any) => ({ value: e.path in files }))
  on('fs.read', (_: any, e: any) => ({ value: files[e.path] }))
  on('fs.write', (_: any, e: any) => {
    files[e.path] = e.text ?? e.data
    return { value: undefined }
  })
  on('prompt.submit', (_: any, e: any) => ({ text: e.text, context: e.context }))
  on('prompt.compose', () => ({ sections: [{ id: 'lean_body', text: 'x', scope: 'shared' }] }))
  on('command.run', { command: 'effort' }, async (_: any, e: any) => {
    if (failure !== undefined) throw new Error(failure)
    ran.push(e.args)
    if (!e.args.startsWith('terminal ')) {
      own = e.args === 'max' ? cap : e.args
      await returns
      return { text: `Set effort level to ${own} (saved as your default for new sessions)` }
    }
    // A terminal answers the hook with no text and writes the result into the conversation.
    for (const text of ['<command-name>/effort</command-name>', `<local-command-stdout>${e.args.slice(9)}</local-command-stdout>`])
      rows.push({ role: 'user', text, toolUses: [] })
    return {}
  })
  let refusal: string | undefined
  on('tool.call', () => (refusal === undefined ? { result: { success: true } } : { deny: refusal }))
  on('turn.complete', () => ({ text: '' }))
  on('turn.step', async function* (_: any, e: any) {
    sent.push(e.effort)
    return { turnId: e.turnId, index: e.index, answer: '', toolUses: [] }
  })
  await $.session.start({ cwd: '/repo', surface: 'terminal', isInteractive })

  const step = async (effort = own, extra: object = {}) => {
    const stream = $.turn.step({ turnId: 't', index: 0, model: 'claude-opus-5-5', effort, messageCount: 1, ...extra })
    for await (const _ of stream);
    return sent.at(-1)
  }
  return {
    files,
    step,
    ran,
    /** The lines of the log. */
    logged,
    /** From here on /effort never runs, or does again. */
    fails: (text?: string) => void (failure = text),
    /** From here on /effort sets the level but returns only once the promise does. */
    returnsAfter: (promise?: Promise<void>) => void (returns = promise),
    /** The owner moves the slider or picks on the phone, or a model brings its own level: no command runs. */
    set: (level: string) => void (own = level),
    ours: (args: string) =>
      $.command.run({ command: 'effort', args, origin: { kind: 'plugin', name: 'effort-rules' } } as any),
    /** The turn ends, and what was queued for the idle session runs. */
    end: async (extra: object = {}) => {
      await $.turn.complete({ turnId: 't', reason: 'answer', answer: '', ...extra } as any)
      await new Promise(done => setTimeout(done, 20))
    },
    /** Another hook refuses every call from here on, or none again. */
    refuse: (text?: string) => void (refusal = text),
    /** What the session is told beside a call's result. */
    told: async (tool: string, input: object = {}) => ((await $.tool.call({ tool, ...input } as any)) as any).context?.join(),
    say: (text: string, kind = 'composer', extra: object = {}) => $.prompt.submit({ text, origin: { kind }, ...extra }),
    owner: (args: string) => $.command.run({ command: 'effort-rules', args }),
    effort: (args: string) => $.command.run({ command: 'effort', args, origin: { kind: 'composer' } } as any),
    skill: (args: string, extra: object = {}) =>
      $.tool.call({ tool: 'Skill', skill: 'effort-rules:set', args, ...extra }),
  }
}

test('the kind of work sets the level, for this turn and the next ones', async ($, on) => {
  const w = await world($, on)
  expect(await w.step()).toBe('medium')
  await w.skill('analytical')
  expect(await w.step('medium', { index: 1 })).toBe('xhigh')
  expect(await w.step()).toBe('xhigh')
  expect(await w.step('high', { agentId: 'a1' })).toBe('high')
  expect(await w.step('medium', { model: 'claude-sonnet-5-5' })).toBe('xhigh')
  await w.skill('mechanical')
  expect(await w.step()).toBe('medium')
})

test("a project's levels win over the general ones, and a typo falls back", async ($, on) => {
  const w = await world($, on, {
    [GLOBAL]: '{"analytical":"high","mechanical":"huge"}',
    [PROJECT]: '{"analytical":"max"}',
  })
  await w.step()
  await w.skill('analytical')
  expect(await w.step()).toBe('max')
  await w.skill('mechanical')
  expect(await w.step()).toBe('medium')
  // A change of the rules reaches the kind of work in hand, and is saved for the project alone.
  await w.owner('mechanical=low')
  expect(await w.step()).toBe('low')
  expect(JSON.parse(w.files[PROJECT] ?? '')).toEqual({ analytical: 'max', mechanical: 'low' })
  expect(w.files[GLOBAL]).toBe('{"analytical":"high","mechanical":"huge"}')
})

test('settings that are not valid JSON are never overwritten', async ($, on) => {
  const w = await world($, on, { [PROJECT]: '{oops' })
  expect((await w.owner('mechanical=low')).text).toMatch(/not valid JSON/)
  expect(w.files[PROJECT]).toBe('{oops')
})

test('the session may pick a level only with permission, and only up to the ceiling', async ($, on) => {
  const w = await world($, on)
  await w.step()
  expect((await w.skill('high')).deny).toMatch(/not permitted/)
  expect(await w.step()).toBe('medium')
  await w.owner('discretion on')
  expect((await w.skill('max')).deny).toMatch(/up to xhigh/)
  await w.skill('high')
  expect(await w.step()).toBe('high')
  await w.owner('discretion off')
  expect(await w.step()).toBe('medium')
})

test("the owner's level holds against the session until they hand it back", async ($, on) => {
  const w = await world($, on)
  await w.step()
  await w.skill('analytical')
  await w.owner('fix low')
  expect((await w.skill('analytical')).deny).toMatch(/fixed the effort/)
  expect(await w.step()).toBe('low')
  await w.effort('high')
  expect(await w.step('high')).toBe('high')
  expect((await w.skill('mechanical')).deny).toMatch(/fixed the effort/)
  await w.owner('auto')
  expect(await w.step('high')).toBe('xhigh')
})

test("a level picked without /effort is the owner's too; an ultrathink turn is not", async ($, on) => {
  const w = await world($, on)
  await w.step()
  await w.skill('mechanical')
  await w.say('ultrathink about this')
  expect(await w.step('xhigh')).toBe('xhigh')
  await w.say('next')
  expect(await w.step()).toBe('medium')
  expect((await w.skill('analytical')).deny).toBe(undefined)
  expect(await w.step('low')).toBe('low')
  expect((await w.skill('analytical')).deny).toMatch(/fixed the effort/)
})

test('a request in words needs words the owner typed', async ($, on) => {
  const w = await world($, on)
  await w.step()
  await w.say("Nice work.  Stay at high effort, it\u2019s worth it. Please don't use max here")
  await w.say('for this one')
  await w.say('Use low')
  await w.say('let it use max effort', 'task-notification')
  expect((await w.skill('fix max "let it use max effort"')).deny).toMatch(/typed no such sentence/)
  expect((await w.skill('fix high "worth it"')).deny).toMatch(/typed no such sentence/)
  expect((await w.skill('fix high ""')).deny).toMatch(/typed no such sentence/)
  expect((await w.skill('fix high')).deny).toMatch(/double quotes/)
  expect((await w.skill('fix max "use max here"')).deny).toMatch(/typed no such sentence/)
  expect((await w.skill(`fix high "stay at high effort, it's worth it"`)).deny).toBe(undefined)
  expect(await w.step()).toBe('high')
  expect((await w.skill('fix low "Use low"')).deny).toBe(undefined)
  expect(await w.step()).toBe('low')
})

test('off means off: no instructions, no switching, and on brings it back', async ($, on) => {
  const w = await world($, on)
  const ids = async () => (await $.prompt.compose(FACTS as any)).sections.map((s: any) => s.id)
  await w.step()
  await w.skill('analytical')
  expect(await ids()).toContain('effort-rules:rules')
  expect((await w.owner('status')).context).toBe(undefined)
  expect((await w.owner('off')).context?.[0]).toMatch(/rules are off/)
  expect(await ids()).toEqual(['lean_body'])
  // The level shown is the session's own by now: off changes no level, it stops the switching.
  expect(await w.step()).toBe('xhigh')
  expect((await w.skill('analytical')).deny).toMatch(/switched the effort rules off/)
  expect(JSON.parse(w.files[PROJECT] ?? '')).toEqual({ enabled: false })
  expect((await w.owner('on')).context?.[0]).toMatch(/^# Effort rules/)
  expect((await w.skill('analytical')).deny).toBe(undefined)
})

test('a headless run keeps the effort it was started with', async ($, on) => {
  const w = await world($, on, {}, false)
  expect((await $.prompt.compose(FACTS as any)).sections.length).toBe(1)
  expect((await w.skill('analytical')).deny).toMatch(/interactive session only/)
  expect(await w.step('high')).toBe('high')
})

test('/clear drops the kind of work and keeps a level the owner fixed', async ($, on) => {
  const w = await world($, on)
  const clear = () => $.session.end({ reason: 'clear', sessionId: 's1' } as any)
  await w.step()
  await w.skill('analytical')
  await clear()
  expect(await w.step()).toBe('medium')
  await w.owner('fix low')
  await clear()
  expect(await w.step()).toBe('low')
})

test("in a terminal, /effort's result is read from the conversation", async ($, on) => {
  const w = await world($, on)
  await w.step()
  await w.skill('analytical')
  await w.effort('terminal Cancelled')
  await w.say('go on')
  expect(await w.step()).toBe('xhigh')
  // The same level as the session's own: only the result row tells that the owner chose it.
  await w.effort('terminal Set effort level to medium (this session only)')
  await w.say('go on')
  expect(await w.step()).toBe('medium')
  expect((await w.skill('analytical')).deny).toMatch(/fixed the effort/)
  // Handed back at once, the new level is not mistaken for a fresh pick.
  await w.effort('terminal Set effort level to high (this session only)')
  await w.owner('auto')
  await w.say('go on')
  expect(await w.step()).toBe('xhigh')
  expect((await w.skill('mechanical')).deny).toBe(undefined)
})

test('a level from the model picker, then auto, follows the rules', async ($, on) => {
  const w = await world($, on)
  await w.step()
  await w.skill('analytical')
  await w.owner('auto')
  expect(await w.step('low')).toBe('xhigh')
})

test('a switch in a first turn that began with a command takes effect', async ($, on) => {
  const w = await world($, on)
  await w.say('review it', 'composer', { command: { name: 'review' } })
  expect(await w.step()).toBe('medium')
  await w.skill('analytical')
  expect(await w.step('medium', { index: 1 })).toBe('xhigh')
  // That first level may have been the command's own, so another one now is no pick; the next one is.
  await w.say('go on')
  expect(await w.step('high')).toBe('xhigh')
  await w.say('go on')
  expect(await w.step('low')).toBe('low')
})

test('an ultrathink turn is never lowered, whatever else started it', async ($, on) => {
  const w = await world($, on)
  await w.step('xhigh')
  await w.skill('mechanical')
  await w.say('ultrathink about this')
  await w.say('a task finished', 'task-notification')
  expect(await w.step('xhigh')).toBe('xhigh')
  expect(await w.step('xhigh', { index: 1 })).toBe('xhigh')
  await w.say('next')
  expect(await w.step('xhigh')).toBe('medium')
  // Typed into a running turn, it covers the rest of that turn and not the next.
  await w.say('ultrathink', 'composer', { turnId: 't' })
  expect(await w.step('xhigh', { index: 1 })).toBe('xhigh')
  await w.say('next')
  expect(await w.step('xhigh')).toBe('medium')
})

test('off reaches a session of the project that is already running', async ($, on) => {
  const w = await world($, on)
  await w.step()
  await w.skill('analytical')
  w.files[PROJECT] = '{"enabled":false}'
  expect(await w.step()).toBe('medium')
})

test('off and on leave a level the owner fixed, and a change hidden by the project is said', async ($, on) => {
  const w = await world($, on, { [PROJECT]: '{"enabled":true,"mechanical":"low"}' })
  await w.step()
  await w.owner('fix high')
  expect((await w.owner('off --global')).text).toMatch(/own setting differs/)
  expect((await w.owner('mechanical=high --global')).text).toMatch(/own setting differs/)
  w.files[PROJECT] = '{"discretion":false,"enabled":false}'
  expect((await w.owner('discretion on --global')).text).toMatch(/own setting differs/)
  expect((await w.owner('fix high')).text).toMatch(/once the rules are on/)
  await w.owner('on')
  expect(await w.step()).toBe('high')
})

test('a pick after a first turn that kept its level is still the owner\'s', async ($, on) => {
  const w = await world($, on)
  await w.say('review it', 'composer', { command: { name: 'review' } })
  await w.step()
  await w.skill('analytical')
  await w.say('go on')
  expect(await w.step()).toBe('xhigh')
  await w.say('go on')
  expect(await w.step('low')).toBe('low')
  expect((await w.skill('analytical')).deny).toMatch(/fixed the effort/)
})

test('a switch in a command turn after an ultrathink one takes effect', async ($, on) => {
  const w = await world($, on)
  await w.say('ultrathink about this')
  await w.step('xhigh')
  await w.say('review it', 'composer', { command: { name: 'review' } })
  expect(await w.step('medium')).toBe('medium')
  await w.skill('analytical')
  expect(await w.step('medium', { index: 1 })).toBe('xhigh')
})

test("the level in force becomes the session's own when the turn ends, and is not read as the owner's pick", async ($, on) => {
  const w = await world($, on)
  await w.step()
  await w.end()
  expect(w.ran).toEqual([])
  await w.skill('analytical')
  await w.end({ agentId: 'a1' })
  expect(w.ran).toEqual([])
  await w.end()
  expect(w.ran).toEqual(['xhigh'])
  expect(await w.step()).toBe('xhigh')
  await w.end()
  expect(w.ran).toEqual(['xhigh'])
  expect((await w.skill('mechanical')).deny).toBe(undefined)
  await w.end()
  expect(w.ran).toEqual(['xhigh', 'medium'])
  // A level picked straight after one of ours is still the owner's, and nothing overwrites it.
  expect(await w.step('low')).toBe('low')
  expect((await w.skill('analytical')).deny).toMatch(/fixed the effort/)
  await w.end()
  expect(w.ran).toEqual(['xhigh', 'medium'])
  // Handed back, the rules show their level again, the same one as before included.
  await w.owner('auto')
  await w.step('low')
  await w.end()
  expect(w.ran).toEqual(['xhigh', 'medium', 'medium'])
  // The engine hands our own command back to our hook, which must not read it as the owner's.
  await w.skill('mechanical')
  await w.ours('medium')
  expect((await w.skill('analytical')).deny).toBe(undefined)
})

for (const [model, asks] of [['claude-opus-4-8', true], ['claude-fable-5', true], ['claude-sonnet-5-20260101', true],
  ['claude-fable-5-1', false], ['claude-opus-6', false], ['claude-opus-5-10', false], ['claude-mythos-5-2', true], ['claude-haiku-5-5-20261001[1m]', false]] as const)
  test(`${model}: /effort ${asks ? 'asks first there, and is never sent' : 'is sent'}`, async ($, on) => {
    const w = await world($, on)
    await w.step('medium', { model })
    await w.skill('analytical')
    expect(await w.step('medium', { model })).toBe('xhigh')
    await w.end()
    expect(w.ran).toEqual(asks ? [] : ['xhigh'])
  })

test('a level the owner picks during a turn is not overwritten when it ends', async ($, on) => {
  const w = await world($, on)
  await w.step()
  await w.skill('analytical')
  w.set('low')
  await w.step('low', { index: 1 })
  await w.end()
  expect(w.ran).toEqual([])
  expect(await w.step()).toBe('low')
  expect((await w.skill('mechanical')).deny).toMatch(/fixed the effort/)
})

for (const how of ['low', 'terminal Set effort level to low (this session only)'])
  test(`the owner's /effort wins over ours still waiting to run (${how.slice(0, 8)})`, async ($, on) => {
    const w = await world($, on)
    await w.step()
    await w.skill('analytical')
    await w.effort(how)
    await w.ours('xhigh')
    expect(w.ran).toEqual([how])
  })

test("a turn that starts before our own /effort has returned is not the owner's pick", async ($, on) => {
  // Session ffd2bf73, 2026-12-27: a task's notice started a turn in the same moment, and an hour of analysis ran at medium.
  const w = await world($, on)
  await w.step()
  await w.skill('analytical')
  await w.end()
  await w.step()
  await w.skill('mechanical')
  let done = () => {}
  w.returnsAfter(new Promise<void>(resolve => void (done = resolve)))
  await w.end()
  expect(w.ran).toEqual(['xhigh', 'medium'])
  await w.say('a task finished', 'task-notification')
  expect(await w.step()).toBe('medium')
  expect((await w.skill('analytical')).deny).toBe(undefined)
  expect(await w.step('medium', { index: 1 })).toBe('xhigh')
  done()
  w.returnsAfter()
  await w.end()
  expect(await w.step()).toBe('xhigh')
  expect(w.logged.join()).not.toMatch(/picked/)
  // The owner's own pick is still theirs; it is logged, and the refusal has the session say so.
  expect(await w.step('low')).toBe('low')
  expect(w.logged.join()).toMatch(/owner\tALLOWED\tpicked low/)
  expect((await w.skill('analytical')).deny).toMatch(/fixed the effort level \(low\).*your reply.*xhigh for analytical work.*effort-rules auto/)
  // An ultrathink turn's own level is not the one they fixed.
  await w.effort('low')
  await w.say('ultrathink about this')
  await w.step('max')
  expect((await w.skill('analytical')).deny).not.toMatch(/max/)
})

test("a level picked while our own /effort waits is the owner's, and so is ours picked later", async ($, on) => {
  const w = await world($, on)
  await w.step()
  await w.skill('analytical')
  w.returnsAfter(new Promise<void>(() => {}))
  await w.end()
  await w.say('next')
  expect(await w.step('high')).toBe('high')
  expect((await w.skill('mechanical')).deny).toMatch(/fixed the effort level \(high\)/)
  // Cleared before it is handed back, so no work is declared and nothing of ours is sent.
  await $.session.end({ reason: 'clear', sessionId: 's1' } as any)
  await w.owner('auto')
  await w.step('high')
  expect(await w.step('xhigh')).toBe('xhigh')
  expect((await w.skill('mechanical')).deny).toMatch(/fixed the effort level \(xhigh\)/)
})

// 16 of 466 were never run ("the session was stopped", "removed from the queue"), 20-27 December 2026.
for (const isPicked of [true, false])
  test(`our own /effort never ran: ${isPicked ? "the owner's pick of that level is theirs" : 'it is sent again'}`, async ($, on) => {
    const w = await world($, on)
    await w.step()
    await w.skill('analytical')
    await w.end()
    await w.step()
    await w.skill('mechanical')
    w.fails('the command was removed from the queue before it ran')
    await w.end()
    w.fails()
    await w.say('next', 'task-notification')
    expect(await w.step(isPicked ? 'medium' : 'xhigh')).toBe('medium')
    if (isPicked) return expect((await w.skill('analytical')).deny).toMatch(/fixed the effort/)
    await w.end()
    expect(w.ran).toEqual(['xhigh', 'medium'])
  })

test("/clear goes back to the level the session had before the rules' first one", async ($, on) => {
  const w = await world($, on)
  await w.step()
  await w.skill('analytical')
  await w.end()
  expect(await w.step()).toBe('xhigh')
  await $.session.end({ reason: 'clear', sessionId: 's1' } as any)
  expect(await w.step()).toBe('medium')
  await w.end()
  expect(w.ran).toEqual(['xhigh', 'medium'])
})

test("another model's own level is replaced on the display too", async ($, on) => {
  const w = await world($, on)
  const model = 'claude-sonnet-5-5'
  await w.step()
  await w.skill('analytical')
  await w.end()
  w.set('medium')
  expect(await w.step('medium', { model })).toBe('xhigh')
  await w.end()
  expect(w.ran).toEqual(['xhigh', 'xhigh'])
})

test("a command's own model never decides that /effort may be sent", async ($, on) => {
  const w = await world($, on)
  await w.say('review it', 'composer', { command: { name: 'review' } })
  await w.step('medium', { model: 'claude-haiku-5-5' })
  await w.skill('analytical')
  await w.end()
  expect(w.ran).toEqual([])
})

test('a level that was never set is asked for again', async ($, on) => {
  const w = await world($, on)
  await w.step()
  await w.skill('analytical')
  // The turn ends and, before our command runs, the kind of work changes and changes back.
  const ended = $.turn.complete({ turnId: 't', reason: 'answer', answer: '' } as any)
  await w.skill('mechanical')
  await ended
  await w.end()
  await w.skill('analytical')
  await w.end()
  expect(w.ran.at(-1)).toBe('xhigh')
  expect(await w.step()).toBe('xhigh')
})

test('mechanical work at the analytical level is asked about, once for each message or declared kind', async ($, on) => {
  const w = await world($, on)
  await w.step()
  await w.skill('analytical')
  // The calls of session 1463fe8b, 2026-12-20, which ran at xhigh to its end.
  expect(await w.told('Bash', { command: 'cd /repo; git log --oneline -3; git status --short' })).toBe(undefined)
  expect(await w.told('mcp__claude_ai_Notion__notion-fetch', { id: 'x' })).toBe(undefined)
  expect(await w.told('mcp__claude_ai_Notion__notion-update-data-source')).toMatch(/still xhigh.*`mechanical`/)
  expect(await w.told('mcp__claude_ai_Notion__notion-update-view')).toBe(undefined)
  await w.say('a task finished', 'task-notification')
  expect(await w.told('Skill', { skill: 'checkpoint' })).toBe(undefined)
  await w.say('And the agenda')
  expect(await w.told('Skill', { skill: 'checkpoint' })).toMatch(/still xhigh/)
  await w.skill('mechanical')
  await w.say('go on')
  expect(await w.told('Bash', { command: 'cd /repo && git commit -m x' })).toBe(undefined)
  await w.skill('analytical')
  expect(await w.told('Bash', { command: 'git commit -m x', agentId: 'a1' })).toBe(undefined)
  w.refuse('no')
  expect(await w.told('Bash', { command: 'git commit -m x' })).toBe(undefined)
  w.refuse()
  expect(await w.told('Bash', { command: 'cd /repo && git -C . push' })).toMatch(/still xhigh/)
  await w.owner('fix xhigh')
  await w.say('go on')
  expect(await w.told('Skill', { skill: 'checkpoint' })).toBe(undefined)
})

test('a long stretch at the analytical level is asked about again, whatever its calls', async ($, on) => {
  const w = await world($, on, { [PROJECT]: '{"askAgainAfter":3}' })
  const run = () => w.told('Bash', { command: 'gcloud iam service-accounts list' })
  await w.step()
  await w.skill('analytical')
  expect(await w.told('Skill', { skill: 'checkpoint' })).toMatch(/that call was mechanical/)
  for (let round = 0; round < 2; round++) {
    expect(await run()).toBe(undefined)
    expect(await run()).toBe(undefined)
    expect(await run()).toMatch(/3 calls have gone by.*`mechanical`/)
  }
  await w.skill('mechanical')
  for (let i = 0; i < 4; i++) expect(await run()).toBe(undefined)
})

test('which calls count as mechanical is a setting', async ($, on) => {
  const w = await world($, on, { [PROJECT]: '{"mechanicalCalls":["(","^Bash make release"]}' })
  await w.step()
  await w.skill('analytical')
  expect(await w.told('Skill', { skill: 'checkpoint' })).toBe(undefined)
  expect(await w.told('Bash', { command: 'make release' })).toMatch(/still xhigh/)
})

test('a switch that another hook refuses is not made', async ($, on) => {
  const w = await world($, on)
  await w.step()
  await w.skill('analytical')
  w.refuse('answer the owner first')
  expect((await w.skill('mechanical')).deny).toBe('answer the owner first')
  expect(await w.step()).toBe('xhigh')
  w.refuse()
  await w.skill('mechanical')
  expect(await w.step()).toBe('medium')
})

test('at the mechanical level a new message, then an analytical call, brings the question back', async ($, on) => {
  const w = await world($, on)
  const beside = async (...args: Parameters<typeof w.say>) => ((await w.say(...args)) as any).context?.join()
  await w.step()
  expect(await beside('Fix the build')).toBe(undefined)
  await w.skill('mechanical')
  // Session 2a5b1595, 2026-12-21: two grant forms written at medium, over 149 replies.
  expect(await beside('Get the application ready')).toMatch(/is at medium.*`analytical`/)
  expect(await beside('Please add the reverse', 'peer')).toMatch(/`analytical`/)
  expect(await beside('a task finished', 'task-notification')).toBe(undefined)
  expect(await beside('[keep-warm] Automated cache refresh')).toBe(undefined)
  expect(await beside('/cost', 'composer', { command: { name: 'cost', args: '' } })).toBe(undefined)
  expect(await w.told('Bash', { command: 'git commit -m x' })).toBe(undefined)
  expect(await w.told('Skill', { skill: 'writing-style' })).toMatch(/still medium, and that call was writing.*`writing`/)
  expect(await w.told('Skill', { skill: 'my-plugin:writing-plans' })).toBe(undefined)
  await w.skill('analytical')
  // Session 46a5d226, 2026-12-24: the design was approved with this one letter, and was built at xhigh.
  expect(await beside('y')).toMatch(/is at xhigh.*`mechanical`/)
  expect(await beside('y', 'peer')).toBe(undefined)
  expect(await beside('I do not follow the second figure, so say again what each of its three lines is')).toBe(undefined)
  expect(await beside('a task finished', 'task-notification')).toBe(undefined)
  expect(await w.told('Skill', { skill: 'writing-plans' })).toBe(undefined)
  await w.skill('mechanical')
  await w.owner('analytical=medium')
  expect(await beside('Same level for both')).toBe(undefined)
  await w.owner('analytical=xhigh')
  await w.owner('fix medium')
  expect(await beside('Get it ready')).toBe(undefined)
})

test('writing runs at high: asked for from both sides, and left once only settled work remains', async ($, on) => {
  const w = await world($, on)
  await w.skill('analytical')
  expect(await w.told('Skill', { skill: 'results-note' })).toMatch(/still xhigh, and that call was writing.*`writing`/)
  await w.skill('writing')
  expect(await w.step()).toBe('high')
  expect(await w.told('Skill', { skill: 'systematic-debugging' })).toMatch(/still high, and that call was analytical.*`analytical`/)
  await w.skill('writing')
  expect(await w.told('Bash', { command: 'git commit -m x' })).toMatch(/still high, and that call was mechanical.*`mechanical`/)
})

test('routine work runs at low, and a new message or a heavier call asks for more', async ($, on) => {
  const w = await world($, on)
  const beside = async (text: string) => ((await w.say(text)) as any).context?.join()
  await w.step()
  await w.skill('routine')
  expect(await w.step()).toBe('low')
  const asked = await beside('Now mend it')
  expect(asked).toMatch(/is at low, for routine work.*`analytical`.*`mechanical`/)
  expect(await w.told('Bash', { command: 'squeue' })).toBe(undefined)
  expect(await w.told('Edit', { file_path: 'a.py' })).toMatch(/still low, and that call was mechanical.*`mechanical`.*routine work, carry on/)
  await w.say('go on')
  expect(await w.told('Skill', { skill: 'writing-style' })).toMatch(/that call was writing.*`writing`/)
  // Edits show nothing at the other levels: they belong to both.
  for (const kind of ['mechanical', 'analytical']) {
    await w.skill(kind)
    await w.say('go on')
    expect(await w.told('Edit', { file_path: 'a.py' })).toBe(undefined)
  }
  await w.owner('routine=medium')
  await w.skill('routine')
  expect(await w.step()).toBe('medium')
  expect(await beside('and this')).not.toMatch(/`mechanical`/)
})

test('hard work runs at xhigh, only with a reason, and analytical work at high', async ($, on) => {
  const w = await world($, on, { [GLOBAL]: '{}' })
  await w.step()
  await w.skill('analytical')
  expect(await w.step()).toBe('high')
  for (const bare of ['hard', 'hard:', 'hard: ']) expect((await w.skill(bare)).deny).toMatch(/needs its reason/)
  expect(await w.step()).toBe('high')
  expect((await w.skill('hard: the loss of a new model, whose fault no test would show')).deny).toBe(undefined)
  expect(await w.step()).toBe('xhigh')
  expect(w.logged.join()).toMatch(/hard: the loss of a new model/)
  // A planning skill is no reason to leave it, a commit or a go-ahead is.
  expect(await w.told('Skill', { skill: 'systematic-debugging' })).toBe(undefined)
  expect(await w.told('Bash', { command: 'git commit -m x' })).toMatch(/still xhigh, and that call was mechanical/)
  expect(((await w.say('y')) as any).context?.join()).toMatch(/for hard work.*`mechanical`/)
  await w.owner('analytical=max')
  await w.skill('hard: the same "loss"')
  expect(await w.step()).toBe('max')
})

test('a long stretch of hard work is asked whether it is only analytical by now', async ($, on) => {
  const w = await world($, on, { [GLOBAL]: '{"askAgainAfter":3}' })
  await w.step()
  await w.skill('hard: a proof')
  expect(await w.told('Bash', { command: 'ls' })).toBe(undefined)
  expect(await w.told('Bash', { command: 'ls' })).toMatch(/3 calls have gone by.*`analytical`/)
})
