export type Level = 'low' | 'medium' | 'high' | 'xhigh' | 'max'
export type Kind = 'hard' | 'analytical' | 'writing' | 'mechanical' | 'routine'

export type Session = {
  /** The kind of work the session last declared. */
  kind?: Kind
  /** The level the rules (or a permitted own choice) ask for. */
  level?: Level
  /** The level the owner fixed in words or with `/effort-rules fix`. */
  fixed?: Level
  /** The owner used /effort or the model picker: their level is sent untouched. */
  isOwners?: boolean
  /** /effort ran and its result is still to be read from the conversation. */
  isPending?: boolean
  /** This session's answer to `discretion`, over the settings files. */
  discretion?: boolean
  /** This session's answer to `enabled`, over the settings files. */
  enabled?: boolean
  /** The session's own level and model, as last seen before any rewrite. */
  baseline?: string
  model?: string
  /** The level last handed to /effort, so that one it cannot set is not asked for at every turn. */
  shown?: Level
  /** The level our own /effort was sent for and has not answered yet: its arrival is no pick of the owner's. */
  asking?: Level
  /** The session's own level before the plugin's first /effort: what it goes back to when no level is asked for. */
  before?: string
  /** `baseline` was read in a turn that may have had a level of its own. */
  isProvisional?: boolean
  /** A call of the other kind of work was seen and the session was asked about it, since the owner's last message. */
  isAsked?: boolean
  /** Calls made at the hard, analytical or writing level since the session was last asked, or last declared its work. */
  calls?: number
  /** What the owner typed lately, for checking a quote. */
  typed?: string[]
}

declare module 'claude-code' {
  interface PluginState {
    'effort-rules': { session: Shaped<Session> }
  }
}
