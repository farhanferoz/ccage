import { atom, read, update } from 'claude-code'
import type { EngineInterface, Register } from 'claude-code'

import type { Kind, Level, Session } from '../types'

type Config = {
  enabled: boolean
  hard: Level
  analytical: Level
  writing: Level
  mechanical: Level
  routine: Level
  /** May the session pick a level by its own judgement? */
  discretion: boolean
  /** The highest level that judgement may reach. */
  discretionCeiling: Level
  /** Patterns for the calls that show mechanical work has begun, matched against what `signature` gives. */
  mechanicalCalls: readonly string[]
  /** The same for analytical work. */
  analyticalCalls: readonly string[]
  /** The same for writing. */
  writingCalls: readonly string[]
  /** Calls that are mechanical work when the kind in force is routine; from any other kind they show nothing. */
  beyondRoutineCalls: readonly string[]
  /** At the hard, the analytical and the writing level the question comes back after this many calls, whatever they were. */
  askAgainAfter: number
  /** At those three levels a message of the owner's of up to this many words brings the question: a "yes, do it". */
  goAheadWords: number
}
type Scope = 'session' | 'project' | 'global'
type Outcome = { text: string; isRefused?: true }

const LEVELS: readonly Level[] = ['low', 'medium', 'high', 'xhigh', 'max']
// From the hardest down: a switch to an earlier one is a step up.
const KINDS: readonly Kind[] = ['hard', 'analytical', 'writing', 'mechanical', 'routine']
const DEFAULTS: Config = {
  enabled: true,
  hard: 'xhigh',
  analytical: 'high',
  writing: 'high',
  mechanical: 'medium',
  routine: 'low',
  discretion: false,
  discretionCeiling: 'xhigh',
  mechanicalCalls: [
    String.raw`^Bash (?:[\s\S]*[;&|\n]\s*)?git (?:-C \S+ )?(?:commit|push)\b`,
    '^Skill (?:checkpoint|commit|pr-writer)$',
    '^mcp__.*[_-](?:create|update|delete|move|append|insert|write|send)',
  ],
  // No worker dispatch: over 47 mechanical stretches (20-21 December 2026) it added 11 replies to what a message or
  // these skills showed, and most were "commit and push".
  analyticalCalls: [
    '^EnterPlanMode$',
    String.raw`^Skill (?:\S+:)?(?:brainstorming|systematic-debugging|writing-plans|research-plan|programme-plan|methodology-review)$`,
  ],
  writingCalls: [String.raw`^Skill (?:\S+:)?(?:writing-style|research-report|results-note|explainer-page|figure-workflow)$`],
  beyondRoutineCalls: ['^(?:Edit|Write|NotebookEdit)$'],
  askAgainAfter: 25,
  goAheadWords: 12,
}
const PLUGIN = 'effort-rules'
const SKILL = 'effort-rules:set'
const TYPED_KEPT = 30
// Who can hand the session new work: the owner, or another session. Notices and scheduled prompts cannot.
const OWNERS: readonly string[] = ['composer', 'bridge', 'sdk']
const SENDERS: readonly string[] = [...OWNERS, 'peer', 'peer-send-message']
// Fact (bin/ccage-auto): what the wrapper types itself begins with one of these.
const IS_WRAPPERS = /^\[(?:auto-checkpoint|keep-warm|supervisor|weekly-limit floor)\]/
const LEFT_ALONE = 'Left as it is: the level was changed meanwhile.'
// Fact (code.claude.com/docs/en/prompt-caching): from these versions on, another level keeps the cache. On an older
// model /effort opens a box that asks first, which would stop a session nobody is watching (seen on Opus 4.8).
const ASKS_NOTHING_FROM: Record<string, number> = { fable: 501 }
const ASKS_NOTHING_FROM_ELSE = 505

const IS_SET = /^(<local-command-stdout>)?set effort level to (\w+)/i

const USAGE =
  'status | auto | fix <level> | hard=<level> analytical=<level> writing=<level> mechanical=<level> routine=<level> | discretion on|off | on | off' +
  ' (add --session, --project or --global to say how far it reaches)'

const SECTION = `# Effort rules
This session's effort level follows the kind of work, by rules the user set. You switch it yourself: do not ask the user to run /effort. When the kind of work changes, also in the middle of a turn, and before you start it, call the Skill tool with skill \`${SKILL}\` and one of these as args:
- \`analytical\`: design, planning, debugging, finding a cause, unclear trade-offs, review, interpreting results. This is the level for nearly all thinking.
- \`hard: <reason>\`: the rare analytical piece where a wrong answer is expensive AND would not show by itself: designing a new model, method or architecture, a derivation or proof that later work rests on, a cause still unclear after a real try at \`analytical\`. Name the piece and why in one line after the colon; without it the call is refused. Long, important or unfamiliar work is not hard for that alone, nor is reading results against a bar fixed beforehand. Declare \`analytical\` again as soon as that piece is done. In doubt, take \`analytical\`.
- \`writing\`: writing or explaining for a reader what is already settled: a note, a document, a figure's message and layout, a long answer; reviewing a small change. If the facts are still open, that part is \`analytical\`.
- \`mechanical\`: carrying out a settled spec, editing code or documents, commits, pushes, installs, checkpoints, writing to a shared service. Once a cause is found or a design is settled, building it is mechanical. A choice that comes up inside it, about what to say, show or build, is not: switch before you make it.
- \`routine\`: very straightforward work, where the steps are known, a mistake shows at once and is easily undone: looking up a value, reading a job's or a repository's state, waiting on something and reporting it, running one known command, moving or renaming files, formatting. If a result is a surprise, or a choice comes up, it is no longer routine. In doubt between this and \`mechanical\`, take \`mechanical\`.
Make that call alone and wait for its result: anything sent beside it still runs at the old level. Call it at the first piece of work too. Do not call it again while the kind stays the same, nor for a one-line answer. Say the new level in one short line of your reply. A level name as args (\`high\`) is your own choice, and is refused unless the user has permitted that. If a call is refused, carry on at the level in force. An \`/effort\` line for the level you last declared was run by this plugin to show that level on screen: the user did not type it, and it comes when the turn ends, later than the switch itself. A level the user picks themselves makes your next call refused, and the refusal says so.
When the user asks for something about effort in their own words, call the same skill with the request, then their whole sentence copied exactly in double quotes: \`fix <level> "<words>"\` (stay at one level), \`auto "<words>"\` (back to these rules), \`discretion on "<words>"\` or \`discretion off "<words>"\` (you may choose levels yourself, or not), \`hard=<level> analytical=<level> writing=<level> mechanical=<level> routine=<level> "<words>"\` (this project's rules; any of the five), \`off "<words>"\` or \`on "<words>"\` (this project). Never quote words that do not ask for it.`

const session = atom({ plugin: 'effort-rules', key: 'session' } as const, {} as Session, {
  shape: 'session-1',
})

const isLevel = (x: unknown): x is Level => LEVELS.includes(x as Level)
const isKind = (x: unknown): x is Kind => KINDS.includes(x as Kind)
/** What the session declares: a kind, and for hard work the reason after the colon. */
const declared = (asked: string): { kind: Kind; reason: string } | undefined => {
  const [, name, reason = ''] = /^(\w+)(?:\s*:\s*([\s\S]*))?$/.exec(asked) ?? []
  return isKind(name) ? { kind: name, reason: reason.trim() } : undefined
}
/** A message as its sentences, so that spacing, case, curly quotes and a final full stop do not matter. */
const sentences = (text: string): string[] =>
  text
    .replace(/[\u2018\u2019]/g, "'")
    .replace(/[\u201c\u201d]/g, '"')
    .toLowerCase()
    .split(/(?<=[.!?])\s+|\n+/)
    .map(part => part.replace(/\s+/g, ' ').trim().replace(/[.!?;:]+$/, ''))
    .filter(Boolean)
/** Whole sentences only: a part could drop the "don't" before it. */
const isQuoted = (words: string, message: string): boolean => {
  const wanted = sentences(words)
  const had = sentences(message)
  return wanted.length > 0 && had.some((_, at) => wanted.every((part, i) => had[at + i] === part))
}

const isUnasked = (model: string | undefined): boolean => {
  const [, name, major, minor] = /claude-([a-z]+)-(\d+)(?:-(\d{1,2})(?!\d))?/.exec(model ?? '') ?? []
  // 5.10 is above 5.5: major and minor are compared as one whole number, 510 and 505.
  return name !== undefined && Number(major) * 100 + Number(minor ?? 0) >= (ASKS_NOTHING_FROM[name] ?? ASKS_NOTHING_FROM_ELSE)
}

/** The level to send in place of the session's own, or undefined to leave it. */
const target = (s: Session): Level | undefined =>
  s.fixed ?? (s.isOwners ? undefined : (s.level ?? (isLevel(s.before) ? s.before : undefined)))

const isPattern = (x: unknown): x is string => {
  try {
    return typeof x === 'string' && Boolean(new RegExp(x))
  } catch {
    return false
  }
}
/** A call as one line of text: the tool, then the command or the skill it runs. */
const signature = (e: any): string => [e.tool, e.tool === 'Bash' ? e.command : e.tool === 'Skill' ? e.skill : ''].join(' ').trim()

/** Keeps the settings a file may hold and drops the rest; a typo falls back to the default. */
const checked = (raw: any): Partial<Config> => {
  const out: Partial<Config> = {}
  for (const key of [...KINDS, 'discretionCeiling'] as const)
    if (isLevel(raw?.[key])) out[key] = raw[key]
  for (const key of ['enabled', 'discretion'] as const)
    if (typeof raw?.[key] === 'boolean') out[key] = raw[key]
  for (const key of ['mechanicalCalls', 'analyticalCalls', 'writingCalls', 'beyondRoutineCalls'] as const)
    if (Array.isArray(raw?.[key])) out[key] = raw[key].filter(isPattern)
  if (Number.isInteger(raw?.askAgainAfter) && raw.askAgainAfter > 0) out.askAgainAfter = raw.askAgainAfter
  if (Number.isInteger(raw?.goAheadWords) && raw.goAheadWords >= 0) out.goAheadWords = raw.goAheadWords
  return out
}

const files = async ($: EngineInterface) => {
  const home = (await $.env.get('HOME')) ?? ''
  const root = await $.session.cwd()
  return {
    global: (await $.env.get('CCAGE_EFFORT_GLOBAL_FILE')) ?? `${home}/.claude/effort-rules.json`,
    project: (await $.env.get('CCAGE_EFFORT_PROJECT_FILE')) ?? `${root}/.claude/effort-rules.json`,
  }
}
const load = async ($: EngineInterface, path: string): Promise<any> => {
  if (!(await $.fs.exists(path))) return {}
  try {
    return JSON.parse(await $.fs.read(path))
  } catch {
    $.ui.toast(`effort rules: ${path} is not valid JSON and is ignored`)
    return {}
  }
}
const config = async ($: EngineInterface): Promise<Config> => {
  const at = await files($)
  const s = await read($, session)
  const set = { ...checked(await load($, at.global)), ...checked(await load($, at.project)) }
  const merged = { ...DEFAULTS, ...set }
  // Where only the analytical level was lowered, writing is not left above it.
  if (!set.writing && LEVELS.indexOf(merged.writing) > LEVELS.indexOf(merged.analytical)) merged.writing = merged.analytical
  // Where only the analytical level was raised, hard work is not left below it.
  if (!set.hard && LEVELS.indexOf(merged.hard) < LEVELS.indexOf(merged.analytical)) merged.hard = merged.analytical
  return {
    ...merged,
    enabled: s.enabled ?? merged.enabled,
    discretion: s.discretion ?? merged.discretion,
  }
}
const save = async ($: EngineInterface, scope: 'project' | 'global', change: Partial<Config>) => {
  const path = (await files($))[scope]
  if (await $.fs.exists(path)) {
    try {
      JSON.parse(await $.fs.read(path))
    } catch {
      throw new Error(`${path} is not valid JSON; mend or delete it first`)
    }
  }
  await $.fs.write(path, `${JSON.stringify({ ...(await load($, path)), ...change }, null, 2)}\n`)
}
const log = async ($: EngineInterface, who: string, asked: string, outcome: Outcome) => {
  const dir = (await $.env.get('CLAUDE_CONFIG_DIR')) ?? `${await $.env.get('HOME')}/.claude`
  const line = [
    new Date().toISOString(),
    await $.session.id(),
    who,
    outcome.isRefused ? 'REFUSED' : 'ALLOWED',
    asked.replace(/\s+/g, ' '),
    outcome.text.replace(/\s+/g, ' '),
  ].join('\t')
  await $.process
    .run(['sh', '-c', 'mkdir -p "$1" && printf "%s\\n" "$2" >> "$1/effort_rules.log"', 'sh', `${dir}/logs`, line])
    .catch(() => undefined)
}
const show = async ($: EngineInterface) => {
  const s = await read($, session)
  const level = target(s)
  const why = s.fixed ? 'fixed by you' : (s.kind ?? (s.level ? 'own choice' : 'your level'))
  $.ui.status(level === undefined ? undefined : `effort ${level} (${why})`)
}

/** The owner set a level themselves: it is sent untouched from here on. */
const lock = async ($: EngineInterface, asked: string) => {
  await update($, session, (s: Session) => ({
    ...s,
    fixed: undefined,
    isOwners: true,
    isPending: false,
    baseline: undefined,
    shown: undefined,
    asking: undefined,
    before: undefined,
  }))
  await log($, 'owner', asked, { text: "the level is the owner's" })
  await show($)
}

/** In a terminal /effort answers a hook nothing, slider or not; its result is the row after it. */
const lastSet = async ($: EngineInterface): Promise<string | undefined> => {
  const rows = await $.session.messages()
  const at = rows.findLastIndex(row => row.text.includes('<command-name>/effort</command-name>'))
  return at < 0 ? undefined : IS_SET.exec(rows[at + 1]?.text ?? '')?.[2]?.toLowerCase()
}
const settle = async ($: EngineInterface) => {
  if (!(await read($, session)).isPending) return
  if (await lastSet($)) return lock($, '/effort')
  await update($, session, (s: Session) => ({ ...s, isPending: false }))
}

/**
 * Makes the level in force the session's own, so that every display shows it (the terminal, the status line, the
 * phone): a level put on a request alone is shown nowhere. Claude Code runs the command once the session is idle.
 */
const display = async ($: EngineInterface) => {
  let level: Level | undefined
  let undo = async () => {}
  try {
    await settle($)
    const s = await read($, session)
    level = target(s)
    if (level === undefined || level === s.baseline || level === s.shown) return
    // A command's turn may have had a model and a level of its own: neither is the session's.
    if (s.isProvisional || !isUnasked(s.model) || !(await config($)).enabled) return
    await update($, session, (was: Session) => ({ ...was, shown: level, asking: level, before: was.before ?? was.baseline }))
    undo = async () => {
      await update($, session, (was: Session) => (was.shown === level ? { ...was, shown: s.shown, asking: undefined, before: s.before } : was))
    }
    const { text } = await $.command.run({ command: 'effort', args: level })
    if (text === LEFT_ALONE) {
      await undo()
      return log($, 'plugin', `/effort ${level}`, { text, isRefused: true })
    }
    const own = IS_SET.exec(text ?? '')?.[2]?.toLowerCase() ?? (await lastSet($))
    await update($, session, (was: Session) => (was.asking === level ? { ...was, asking: undefined } : was))
    // The level it names may be lower than the one asked for: a cap, or a model without it.
    if (own) await update($, session, (was: Session) => (was.isOwners ? was : { ...was, baseline: own }))
    await log($, 'plugin', `/effort ${level}`, { text: own ? `the session's own level is ${own}` : 'not set' })
  } catch (error) {
    // It never ran: it is sent again when the next turn ends, and that level, should it come, is the owner's pick.
    await undo()
    await log($, 'plugin', `/effort ${level}`, { text: String(error), isRefused: true })
  }
}

const levels = (c: Config): string => `Hard work: ${c.hard}. Analytical work: ${c.analytical}. Writing: ${c.writing}. Mechanical work: ${c.mechanical}. Routine work: ${c.routine}`

const status = async ($: EngineInterface): Promise<string> => {
  const c = await config($)
  const s = await read($, session)
  const at = await files($)
  const now = s.fixed
    ? `fixed at ${s.fixed} by you`
    : s.isOwners
      ? 'your own /effort level, which the session may not change (/effort-rules auto hands it back)'
      : s.level
        ? `${s.level} (${s.kind ?? 'the session chose it'})`
        : "the session's starting level; no kind of work declared yet"
  return [
    `Effort rules are ${c.enabled ? 'on' : 'off'}. Now: ${now}.`,
    `${levels(c)}.`,
    `The session's own choice: ${c.discretion ? `permitted, up to ${c.discretionCeiling}` : 'not permitted'}.`,
    `Settings: ${at.project} (this project), over ${at.global} (every project).`,
  ].join('\n')
}

/** Says so when a change for every project is not what this project does. */
const hidden = async ($: EngineInterface, reach: Scope, change: Partial<Config>): Promise<string> => {
  const c = await config($)
  const isHidden = reach === 'global' && Object.entries(change).some(([key, value]) => c[key as keyof Config] !== value)
  return isHidden ? " This project's own setting differs and wins here." : ''
}

/** What the owner may ask, from /effort-rules or in quoted words. */
const ownerRequest = async ($: EngineInterface, line: string): Promise<Outcome> => {
  const words = line.split(/\s+/).filter(Boolean)
  const scopes = words.filter(w => /^--(session|project|global)$/.test(w))
  const [verb, value, ...rest] = words.filter(w => !scopes.includes(w))
  const scope = scopes[0]?.slice(2) as Scope | undefined
  const usage: Outcome = { text: `Not understood. Use: ${USAGE}`, isRefused: true }
  if (scopes.length > 1) return usage

  if (verb === undefined || (verb === 'status' && value === undefined)) return { text: await status($) }

  if (verb === 'fix' && isLevel(value) && rest.length === 0 && (scope ?? 'session') === 'session') {
    await update($, session, (s: Session) => ({ ...s, fixed: value, isOwners: false }))
    return {
      text: (await config($)).enabled
        ? `Effort stays at ${value} until you change it.`
        : `Effort stays at ${value} once the rules are on again (/effort-rules on); /effort sets it now.`,
    }
  }
  if (verb === 'auto' && value === undefined && (scope ?? 'session') === 'session') {
    await update($, session, (s: Session) => ({ ...s, fixed: undefined, isOwners: false }))
    return { text: 'Effort follows the rules again.' }
  }
  if ((verb === 'on' || verb === 'off') && value === undefined) {
    const enabled = verb === 'on'
    const reach = scope ?? 'project'
    if (reach !== 'session') await save($, reach, { enabled })
    // The session's own answer goes, or it would outrank the file just written.
    await update($, session, (s: Session) => ({
      ...s,
      kind: undefined,
      level: undefined,
      enabled: reach === 'session' ? enabled : undefined,
    }))
    return { text: `Effort rules are ${verb} (${reach}).${await hidden($, reach, { enabled })}` }
  }
  if (verb === 'discretion' && (value === 'on' || value === 'off') && rest.length === 0) {
    const discretion = value === 'on'
    const reach = scope ?? 'session'
    if (reach !== 'session') await save($, reach, { discretion })
    await update($, session, (s: Session) => ({
      ...s,
      discretion: reach === 'session' ? discretion : undefined,
      // A level the session chose for itself goes with the permission.
      ...(discretion || s.kind ? {} : { level: undefined }),
    }))
    return {
      text: discretion
        ? `The session may choose its own level, up to ${(await config($)).discretionCeiling} (${reach}).${await hidden($, reach, { discretion })}`
        : `The session may no longer choose its own level (${reach}).${await hidden($, reach, { discretion })}`,
    }
  }
  const pairs = [verb, value, ...rest].filter(w => w !== undefined).map(w => (w as string).split('='))
  if (pairs.every(p => p.length === 2 && isKind(p[0]) && isLevel(p[1])) && scope !== 'session') {
    const change = Object.fromEntries(pairs) as Partial<Config>
    const reach = scope ?? 'project'
    await save($, reach, change)
    const c = await config($)
    await update($, session, (s: Session) => (s.kind ? { ...s, level: c[s.kind] } : s))
    return { text: `${levels(c)} (${reach}).${await hidden($, reach, change)}` }
  }
  return usage
}

/** What the session may ask by itself, and the owner's requests it passes on with a quote. */
const sessionRequest = async ($: EngineInterface, args: string): Promise<Outcome> => {
  // A reason may hold quotation marks of its own: they are no words of the user's.
  const quoted = declared(args.trim())?.kind === 'hard' ? null : /^([^"]*?)\s*"([\s\S]*)"\s*$/.exec(args)
  const s = await read($, session)
  if (quoted) {
    if (!(s.typed ?? []).some((message: string) => isQuoted(quoted[2] ?? '', message)))
      return {
        text: 'The user typed no such sentence in this session. Copy the whole sentence exactly, or ask them to type /effort-rules.',
        isRefused: true,
      }
    return ownerRequest($, quoted[1] ?? '')
  }
  const c = await config($)
  if (!c.enabled) return { text: 'The user switched the effort rules off. Carry on.', isRefused: true }
  const asked = args.trim()
  const work = declared(asked)
  if (s.fixed || s.isOwners) {
    // A turn with a level of its own (ultrathink, a command) says nothing about the one they fixed.
    const level = s.fixed ?? (s.isProvisional ? undefined : s.baseline)
    const wanted = work ? ` (${c[work.kind]} for ${work.kind} work)` : ''
    return {
      text:
        `The user fixed the effort level${level ? ` (${level})` : ''}. Carry on at it until they hand it back, and say so ` +
        `in your reply: the level this work runs at, the one the rules would give it${wanted}, and that /effort-rules auto hands it back.`,
      isRefused: true,
    }
  }

  if (work) {
    const { kind, reason } = work
    if (kind === 'hard' && !reason)
      return {
        text: 'Hard work needs its reason: `hard: <the piece, and why a wrong answer would be expensive and not show>`. Nothing was switched: call again with the reason, or with `analytical`.',
        isRefused: true,
      }
    await update($, session, (was: Session) => ({ ...was, kind, level: c[kind], isAsked: false, calls: 0 }))
    const back = kind === 'hard' ? ' Tell the user the reason in one line, and declare `analytical` again once this piece is done.' : ''
    return { text: `Effort is now ${c[kind]} (${kind} work).${back}` }
  }
  if (isLevel(asked)) {
    if (!c.discretion)
      return {
        text: 'Choosing a level yourself is not permitted. Use analytical, `hard: <reason>`, writing, mechanical or routine.',
        isRefused: true,
      }
    if (LEVELS.indexOf(asked) > LEVELS.indexOf(c.discretionCeiling))
      return { text: `Your own choice goes up to ${c.discretionCeiling}.`, isRefused: true }
    await update($, session, (was: Session) => ({ ...was, kind: undefined, level: asked }))
    return { text: `Effort is now ${asked} (your own choice).` }
  }
  return {
    text: 'Use analytical, `hard: <reason>`, writing, mechanical or routine. Anything else needs the words the user typed, in double quotes.',
    isRefused: true,
  }
}

type Next = { level: Level; from: Kind; to: Kind; calls: readonly string[] }
/**
 * The kinds the work may have turned into, when the session may switch and the switch would change the level the right
 * way; the first is the one asked about when no call shows which. Nothing asks for hard work: it is the exception, and
 * needs a reason of the session's own. Nothing asks for routine: a missed step down from
 * mechanical costs little.
 */
const TURNS: Record<Kind, readonly Kind[]> = {
  hard: ['analytical', 'mechanical', 'writing'],
  analytical: ['mechanical', 'writing'],
  writing: ['mechanical', 'analytical'],
  mechanical: ['analytical', 'writing'],
  routine: ['analytical', 'writing', 'mechanical'],
}
const others = async ($: EngineInterface): Promise<{ all: Next[]; askAgainAfter: number }> => {
  const none = { all: [], askAgainAfter: 0 }
  const s = await read($, session)
  if (s.fixed || s.isOwners || (s.level && !s.kind)) return none
  const c = await config($)
  const level = s.level ?? s.baseline
  if (!c.enabled || !isLevel(level)) return none
  const from = s.kind ?? 'analytical'
  const isUp = (to: Kind) => KINDS.indexOf(to) < KINDS.indexOf(from)
  const patterns: Record<Kind, readonly string[]> = {
    hard: [],
    // A planning or debugging skill says nothing against hard work.
    analytical: from === 'hard' ? [] : c.analyticalCalls,
    writing: c.writingCalls,
    mechanical: [...c.mechanicalCalls, ...(from === 'routine' ? c.beyondRoutineCalls : [])],
    routine: [],
  }
  const all = TURNS[from]
    .filter(to => (isUp(to) ? LEVELS.indexOf(c[to]) > LEVELS.indexOf(level) : LEVELS.indexOf(c[to]) < LEVELS.indexOf(level)))
    .map(to => ({ level, from, to, calls: patterns[to] }))
  return { all, askAgainAfter: c.askAgainAfter }
}
/** The kinds whose level is worth leaving as soon as the work is settled. */
const isDear = (kind: Kind): boolean => kind === 'hard' || kind === 'analytical' || kind === 'writing'
const NEEDS: Record<Kind, string> = {
  hard: '',
  analytical: 'needs design, planning, finding a cause, weighing options or review',
  writing: 'needs writing or explaining for a reader, or a figure',
  mechanical: 'edits code or documents, commits, installs or writes to a shared service',
  routine: '',
}
const asked = async ($: EngineInterface, about: string, { level, to }: Pick<Next, 'level' | 'to'>): Promise<string> => {
  await update($, session, (was: Session) => ({ ...was, calls: 0 }))
  await log($, 'plugin', about.slice(0, 80), { text: `asked whether the work is ${to} now (${level})` })
  return `call the Skill tool with skill \`${SKILL}\` and args \`${to}\`, alone, before anything else.`
}

/**
 * The question the session did not ask itself: a call of the other kind of work than the one in force. The rule
 * alone, read once at the start, let 13 of 22 analytical stretches run on into mechanical work (2026-12-20). Asked
 * once for each message of the owner's and each declared kind: one commit inside analytical work is no reason to switch.
 * At the hard, the analytical and the writing level it also comes back after `askAgainAfter` calls: on 2026-12-24 accounts
 * were set up and a settled script written at xhigh, by commands no pattern names.
 */
const question = async ($: EngineInterface, e: any): Promise<string | undefined> => {
  const { all, askAgainAfter } = await others($)
  const call = signature(e)
  const match = all.find(one => one.calls.some(pattern => new RegExp(pattern).test(call)))
  const next = match ?? all[0]
  if (!next) return
  let isShown = false
  let isLong = false
  let calls = 0
  // Decided and noted in one step: of two calls that run side by side, one asks.
  await update($, session, (was: Session) => {
    calls = (was.calls ?? 0) + 1
    isShown = match !== undefined && !was.isAsked
    isLong = isDear(next.from) && calls >= askAgainAfter
    return { ...was, calls: isShown || isLong ? 0 : calls, isAsked: was.isAsked || isShown || isLong }
  })
  if (!isShown && !isLong) return
  const how = await asked($, call, next)
  const why = isShown ? `that call was ${next.to} work` : `${calls} calls have gone by since the kind of work was last considered`
  return `Effort is still ${next.level}, and ${why}. If what is left to do now is ${next.to} too, ${how} If ${isShown ? 'it was one step inside' : 'it is still'} ${next.from} work, carry on.`
}

/**
 * The same beside a new message. At the mechanical level: 19 of the 23 long mechanical stretches of 20-21 December
 * had one, and most that drifted into design or writing did so there, with no call to show it. It comes before the
 * work, and does not use up the question a call may bring. At the hard, the analytical and the writing level, a "yes" or
 * "go on" is where a design ends and its carrying out begins (2026-12-24: a build ran on at xhigh after a "y"). Only
 * beside the owner's short messages: asked beside every one, from 24 to 27 December, it was followed by a switch in
 * 8% of those of up to 12 words, 3% of the longer ones and 5% of other sessions' messages, 860 questions for nothing.
 */
const messageQuestion = async ($: EngineInterface, from: string, text: string): Promise<string | undefined> => {
  const { all } = await others($)
  const [first] = all
  const next = first?.from === 'hard' ? all.find(({ to }) => to === 'mechanical') : first
  if (!next) return
  const isGoAhead = OWNERS.includes(from) && sentences(text).join(' ').split(' ').length <= (await config($)).goAheadWords
  if (isDear(next.from) && !(isGoAhead && next.to === 'mechanical')) return
  const how = await asked($, `message (${from})`, next)
  if (isDear(next.from))
    return `Effort is at ${next.level}, for ${next.from} work. If only carrying out what is settled is left, ${how}`
  const or = all.slice(1).map(({ to }) => ` If it only ${NEEDS[to]}, make the same call with \`${to}\`.`).join('')
  return `Effort is at ${next.level}, for ${next.from} work. If this message ${NEEDS[next.to]}, ${how}${or} If it carries on ${next.from === 'routine' ? 'routine' : 'settled'} work or needs only a short answer, carry on.`
}

export const register: Register = on => {
  // A headless run (a review, a worker, a script) was started at the effort its caller chose.
  let isActive = false

  let outcomeText = ''
  // The last step came in at another level than the session's: the next turn tells whether the owner picked it.
  let isMoved = false

  on('session.start', async ($, e, next) => {
    isActive = e.isInteractive || (await $.env.get('CCAGE_EFFORT_HEADLESS')) === '1'
    if (isActive) {
      await $.command.register({
        name: 'effort-rules',
        description: 'Show or change how the session sets its own effort level',
        argumentHint: '[status | auto | fix <level> | hard=<level> | analytical=<level> | writing=<level> | routine=<level> | discretion on|off | on | off]',
      })
      await show($)
    }
    return next(e)
  })

  on('prompt.compose', async ($, e, next) => {
    const made = await next(e)
    if (!isActive || !(await config($)).enabled) return made
    return {
      ...made,
      sections: [...made.sections, { id: 'effort-rules:rules', text: SECTION, scope: 'session' as const }],
    }
  })

  // /clear starts new work in the same process: what the owner fixed stays, the declared kind goes.
  on('session.end', async ($, e, next) => {
    if (e.reason === 'clear' || e.reason === 'resume') {
      await update($, session, (s: Session) => ({ ...s, kind: undefined, level: undefined, isAsked: false, calls: 0 }))
      await show($)
    }
    return next(e)
  })

  // What was submitted since the last turn began, and the turn in hand. Several messages can start one turn.
  const NOTHING = { isCommand: false, isUltrathink: false, isMidTurn: false }
  let waiting = NOTHING
  let turn = waiting
  on('prompt.submit', async ($, e, next) => {
    const isUltrathink = /\bultrathink\b/i.test(e.text)
    const isMidTurn = e.turnId !== undefined
    // What went into the running turn says nothing about the one this message starts.
    if (!isMidTurn && waiting.isMidTurn) waiting = NOTHING
    waiting = {
      isMidTurn,
      isCommand: waiting.isCommand || e.command !== undefined,
      isUltrathink: waiting.isUltrathink || isUltrathink,
    }
    if (isUltrathink) turn = { ...turn, isUltrathink }
    if (isActive) await settle($)
    const kind = e.origin.kind
    if (isActive && OWNERS.includes(kind))
      await update($, session, (s: Session) => ({
        ...s,
        typed: [...(s.typed ?? []), e.text].slice(-TYPED_KEPT),
        isAsked: false,
      }))
    const isWork = isActive && SENDERS.includes(kind) && !e.command && !isUltrathink && !IS_WRAPPERS.test(e.text)
    const beside = isWork ? await messageQuestion($, kind, e.text).catch(() => undefined) : undefined
    return next(beside === undefined ? e : { ...e, context: [...(e.context ?? []), beside] })
  })

  on('command.run', { command: 'effort-rules' }, async ($, e) => {
    await settle($)
    const was = await config($)
    const outcome = await ownerRequest($, e.args.trim()).catch(
      (error: unknown): Outcome => ({ text: String(error), isRefused: true }),
    )
    // A level picked before this command is already answered by it, so the next turn's is taken as read.
    await update($, session, (s: Session) => ({ ...s, baseline: undefined }))
    await log($, 'owner', e.args, outcome)
    await show($)
    void display($)
    // A conversation keeps the system prompt it began with, so a switch on or off is told here.
    const { enabled } = await config($)
    if (enabled === was.enabled) return { text: outcome.text }
    return { text: outcome.text, context: [enabled ? SECTION : `The effort rules are off: do not call ${SKILL}.`] }
  })

  on('command.run', { command: 'effort' }, async ($, e, next) => {
    const isOurs = e.origin.kind === 'plugin' && e.origin.name === PLUGIN
    if (isOurs) {
      // It waited for the session to be idle, and the owner may have chosen a level meanwhile.
      const s = await read($, session)
      if (s.isPending || target(s) !== e.args) return { text: LEFT_ALONE }
    }
    const ran = await next(e)
    if (!isActive || isOurs) return ran
    if (IS_SET.test(ran.text ?? '')) await lock($, `/effort ${e.args}`)
    else if (ran.text === undefined) await update($, session, (s: Session) => ({ ...s, isPending: true }))
    return ran
  })

  on('tool.call', { tool: 'Skill' }, async ($, e, next) => {
    if (e.skill !== SKILL) return next(e)
    if (!isActive || e.agentId !== undefined)
      return { deny: 'Effort rules cover the main interactive session only. Carry on.' }
    const args = e.args ?? ''
    const { kind, level } = await read($, session)
    const outcome = await sessionRequest($, args).catch(
      (error: unknown): Outcome => ({ text: String(error), isRefused: true }),
    )
    if (outcome.isRefused) {
      await log($, 'session', args, outcome)
      return { deny: outcome.text }
    }
    outcomeText = outcome.text
    const ran = await next(e)
    // Another hook may refuse the call: the session is then told it has no new level, and must have none. What the
    // owner asked for in their own words stands.
    const isUndone = ran.deny !== undefined && !args.includes('"')
    if (isUndone) await update($, session, (was: Session) => ({ ...was, kind, level }))
    await log($, 'session', args, isUndone ? { text: `undone, another hook refused the call: ${ran.deny}`.slice(0, 200), isRefused: true } : outcome)
    await show($)
    return ran
  }).catch(($, e, next) =>
    next.called || e.skill !== SKILL ? next(e) : { deny: 'The effort rules failed. Carry on at the level in force.' },
  )

  on('tool.call', async ($, e, next) => {
    const ran = await next(e)
    if (!isActive || e.agentId !== undefined || ran.deny !== undefined) return ran
    const beside = await question($, e).catch(() => undefined)
    return beside === undefined ? ran : { ...ran, context: [...(ran.context ?? []), beside] }
  })

  // The skill's text enters the running turn as a message: the API takes a new level only with one.
  on('skill.prompt', { skill: SKILL }, ($, e, next) =>
    next({ ...e, text: `${outcomeText} Carry on with the task.` }),
  )

  on('turn.complete', async ($, e, next) => {
    const ended = await next(e)
    // Not awaited: the command waits for this turn to be over.
    if (isActive && e.agentId === undefined && !isMoved) void display($)
    return ended
  })

  on('turn.step', async function* ($, e, next) {
    if (!isActive || e.agentId !== undefined) return yield* next(e)
    if (e.index === 0) {
      turn = waiting
      waiting = NOTHING
    }
    const own = e.effort === undefined ? undefined : String(e.effort)
    // A command or ultrathink may bring a level of its own, which says nothing about the session's.
    const isPlain = !turn.isCommand && !turn.isUltrathink
    let s = await read($, session)
    // The level our own /effort asked for has arrived, though the command has not returned: a turn can start in the
    // same moment (a task's notice), and on 2026-12-27 that level was taken for the owner's pick. One the model caps still is:
    // it cannot be told from a pick, and none of 450 answers was capped.
    if (isPlain && own !== s.baseline && s.model === e.model && own !== undefined && own === s.asking)
      s = await update($, session, (was: Session) => ({ ...was, baseline: own, asking: undefined }))
    const isStale = isPlain && (s.baseline !== own || s.model !== e.model)
    if (e.index === 0 && (isStale || s.isProvisional || s.baseline === undefined)) {
      // Same model, another level, and nobody ran a command: the owner used a picker or their phone.
      const isPicked = isPlain && s.baseline !== undefined && !s.isProvisional && s.model === e.model
      s = await update($, session, (was: Session) => ({
        ...was,
        baseline: own,
        isProvisional: !isPlain,
        model: e.model,
        // Each model keeps a level of its own.
        ...(was.model !== e.model ? { shown: undefined, before: undefined } : {}),
        ...(isPicked ? { fixed: undefined, isOwners: true, shown: undefined, asking: undefined, before: undefined } : {}),
      }))
      if (isPicked) {
        await log($, 'owner', `picked ${own}`, { text: "the level is the owner's" })
        await show($)
      }
    }
    isMoved = own !== s.baseline
    const level = target(s)
    // A step already at another level belongs to a skill that sets its own.
    if (level === undefined || turn.isUltrathink || own !== s.baseline) return yield* next(e)
    // Another session of this project may have switched the rules off since.
    if (!(await config($)).enabled) return yield* next(e)
    return yield* next({ ...e, effort: level })
  })
}
