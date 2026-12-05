defmodule Pepe.Config.Agent do
  @moduledoc """
  An agent definition: a persona (system prompt) bound to a model connection,
  with an allowlist of tools and loop limits.
  """

  # The seed persona an agent gets before the user defines its own. Treated as
  # "no identity yet" by Pepe.Agent.Workspace, which swaps in onboarding guidance.
  @default_prompt "You are Pepe, a helpful AI agent."

  @derive Jason.Encoder
  # An agent's config record is one flat row, and every on/off option added to it is a field
  # (see `@switches` below): it legitimately outgrew the default field budget.
  # credo:disable-for-next-line Credo.Check.Warning.StructFieldAmount
  defstruct id: nil,
            # The agent's stable identity is its `id`; `name` is a mutable label and `project` is
            # the owning project's id. `.name` as read back from Pepe.Config is the derived display
            # **handle** (`<project-slug>/<name>`), so existing callers keep seeing a handle; the
            # bare label lives in `bare` and the owning project in `project`.
            name: nil,
            bare: nil,
            project: nil,
            description: nil,
            model: nil,
            system_prompt: @default_prompt,
            tools: [],
            auto_approve: [],
            can_message: [],
            # Which agents this one may administer (see Pepe.Config.can_manage?/2):
            # nil = itself only, [] = nobody (not even itself), [names] = exactly those,
            # ["*"] = everyone.
            can_manage: nil,
            # Privacy/transform hooks this agent runs on the message flow (redaction,
            # ...), by name - see `Pepe.Hooks`. Empty = none (raw, the default).
            hooks: [],
            # Per-agent override of an exclusive slot's occupant (see `Pepe.Slots`), by slot
            # name: `%{"memory" => "plugin_name"}`. Resolution is agent override -> project's
            # own `default_slots` -> the installation-wide `slots` config -> the builtin.
            # Empty = no override, inherit like every agent did before this existed.
            slots: %{},
            # Which accounts of a plugin this agent may use, by plugin name:
            # `%{"google" => ["default", "sales"]}`, with `"*"` for all of them. A plugin with
            # no entry means the default account only. See `Pepe.Plugins.Accounts`.
            plugin_accounts: %{},
            # Tool-call rounds a task may take. `nil` (the default) imposes no task budget: an
            # agent runs until it is done, with `Pepe.Agent.LoopGuard` stopping a genuine spin
            # and a high backstop ceiling catching a runaway. Set a number to cap it deliberately.
            # A low default here was what made agents quit multi-step work halfway and reply with
            # a "what's left unfinished" summary instead of the answer.
            max_iterations: nil,
            # How much of this agent's tool activity a chat surface shows while it works
            # ("reaction" | "ambient" | "verbose" | "off"). nil = inherit the channel's own
            # setting. Lets one agent be verbose and another quiet on the same bot.
            tool_progress: nil,
            temperature: nil,
            # Per-agent override of the model connection's own `fallbacks` chain (see
            # Pepe.Config.Model): nil = inherit the connection's chain (the default),
            # [] = explicitly no fallback for this agent even if the connection has
            # one, [names] = use exactly this chain instead. See
            # Pepe.Config.model_chain_for_agent/1.
            fallbacks: nil,
            # Complexity-based model routing: nil = off (the default). When set, a raw
            # classification call to this model connection judges a session's first
            # message before the real turn starts (a fixed, Pepe-authored prompt - no
            # agent, no persona to configure). This agent's own `model` is treated as
            # the "good" default; a SIMPLE verdict downgrades the session to
            # `simple_model` (and keeps it there) to save cost, instead of the more
            # common "upgrade on complex" framing - most agents are already set up on
            # a model worth defaulting to. A best-effort optimization, never a
            # blocking dependency: any triage failure (bad name, network error,
            # timeout) just means the turn proceeds on this agent's own model exactly
            # as if triage weren't configured at all.
            triage_model: nil,
            # The model connection to downgrade to (and stay on, for the rest of the
            # session) when `triage_model` judges a chat simple. Only meaningful when
            # `triage_model` is set - triage is skipped entirely if this is unset,
            # since there would be nowhere to switch to on a SIMPLE verdict.
            simple_model: nil,
            # The cheap model connection for the small talk the agent has with itself
            # rather than with the user: naming a conversation, and whatever chrome comes
            # after it. Not for anything whose output the agent then has to *reason from* -
            # a summary written badly poisons every turn that reads it, so compaction
            # deliberately stays on the agent's own model. nil = use the agent's own model.
            # See Pepe.Agent.Utility.
            utility_model: nil,
            # nil (the default) = this agent's persona is whatever SOUL.md/config already
            # resolve to, same as every agent before this existed. Set to a Langfuse prompt
            # name to make THAT the persona instead - fetched (cached) at session start,
            # taking priority over both SOUL.md and this agent's own `system_prompt`, since
            # opting in here is an explicit "manage this one centrally" decision. Falls back
            # to the local resolution untouched if Langfuse is unreachable or the fetch
            # fails - this is never a hard dependency. See Pepe.Langfuse.
            langfuse_prompt: nil,
            # Skip the project's monthly customer-message cap for this agent (see
            # Pepe.Config.project_message_limit/1) - an always-on agent (e.g. an
            # escalation/on-call agent) that must never be throttled by it. Doesn't
            # affect the project's separate spend cap (over_budget?/1).
            exempt_message_limit: false,
            # Let this agent ACT on content from outside (a document a client sent, a page a
            # tool fetched). Off by default, and the default is the safe one: normally, once a
            # run has taken in a stranger's content, the agent's pre-approved tools go back to
            # asking, so an injected "ignore your instructions and run this" cannot quietly
            # fire a tool this agent was trusted with (see Pepe.Permissions). Turn this on only
            # for an agent you have decided to trust to act on what strangers send it - which
            # is a real decision, not a convenience: it reopens exactly that path. Reading and
            # answering never needed it; this is only for a document that must trigger an
            # action on the system.
            trust_untrusted_content: false,
            # A message that arrives while a turn is already running normally waits in the
            # queue and runs as its own turn after. With this on, a classification call
            # checks whether the new message is a correction/clarification of the turn
            # already in progress ("wait, make it 3pm instead") rather than an unrelated new
            # question - and if so, folds it into the running turn instead of waiting.
            # Prefers `triage_model` (a cheap connection dedicated to this, same one
            # complexity-triage uses) but falls back to this agent's own `model` when
            # `triage_model` isn't set, so the flag works standalone - at that agent's own
            # cost and speed on every mid-turn message, which is what the dashboard/CLI/
            # `manage_agent` text warns about when no `triage_model` is configured. Biased
            # hard toward queueing on any doubt, timeout, or classifier failure - folding in
            # an unrelated message derails the running turn, which is the worse of the two
            # failure modes. See Pepe.Agent.Session.
            midrun_fold: false,
            # Off by default. When on, a cheap `utility_model` call after each turn notices a
            # stated follow-up ("me lembra sexta", "I'll check and tell you tomorrow") and
            # tracks it - a user's own reminder gets a message back at the right time, an
            # agent's own promise gets its session re-run so the work actually happens before
            # anything is said to have been done. See Pepe.Agent.CommitmentExtract.
            commitments: false,
            # How far `session_search` can see: "self" (the default, and the safe one) - only
            # the calling session's own history - or "project" - every session in the same
            # project, the old, always-on behavior. An agent talking to one operator/team is
            # fine widened to "project" (there's nobody else's conversation to leak); an agent
            # serving several different end customers under one project must stay "self", or
            # one customer asking "search my past conversations" can read another's. See
            # Pepe.Tools.SessionSearch.
            session_search_scope: "self",
            # Off by default. When on, Pepe.Agent.Compaction folds exactly the oldest
            # not-yet-summarized exchange into a running summary every turn once the window's
            # crossed, instead of resummarizing the whole (ever-growing) middle from scratch
            # each time it retriggers - smaller, steadier per-turn cost instead of a sawtooth.
            # Off by default because the tradeoff is real, not just an upside: the running
            # summary changes every turn once active, which breaks a provider's prompt-cache
            # prefix stability turn over turn. See Pepe.Agent.Compaction.micro_compact/4.
            micro_compaction: false,
            # Off by default. When on, Pepe.Agent.Workspace adds a system-prompt convention
            # telling the agent it may add one short, natural mention of a related capability
            # (Watches, Scheduled tasks, Goals, an installed skill) right after it successfully
            # helps with something, when one genuinely fits - not a menu, not every turn.
            # Discovery through use, not an onboarding blast. Off by default because an agent
            # built to be terse/transactional should stay that way unless its owner opts in.
            capability_nudge: false,
            # Off by default. When on, Pepe.Agent.SkillLearning watches what a turn actually
            # did and, only when it crossed a measured bar, appends one ephemeral note to
            # that model call: after a multi-step task worked out from scratch, offering to
            # save the procedure as a skill; after an existing skill was read and something
            # then failed, offering to correct that skill. Unlike capability_nudge this costs
            # nothing on an ordinary turn - there is no system-prompt paragraph, only a note
            # on the turns that earn one. The agent never writes a skill file off the back of
            # it without an explicit yes from the user.
            skill_learning: false,
            # Off by default. When on, and this conversation is with an agent other than the
            # channel's own (the router `/new` returns to), the runtime offers the agent a
            # `hand_back` tool plus a short system-prompt convention: when the user's message
            # is clearly outside what this agent covers, ask them yes/no whether to move the
            # conversation, and on yes hand it back to the channel's own agent, which routes
            # the message. The agent only judges its own scope, so nothing here lists the
            # other agents. See Pepe.Tools.HandBack.
            topic_reroute: false,
            # On by default, unlike the flags above: recording what a file tool changed costs
            # one small snapshot of the one file it names, and it is what lets `/rewind`
            # put files back as well as the conversation (see Pepe.Checkpoints). Turn it
            # off for an agent whose workspace should never be copied into the checkpoint
            # store.
            checkpoints: true,
            # Off by default. Also snapshot the working directory around `bash` and
            # `run_script`, so a rewind can undo what a shell command changed too. It is
            # bounded (a file-count and byte cap, build output and dependencies skipped) and
            # costs a directory walk per command, which is why it is opt-in.
            checkpoint_shell: false

  @type t :: %__MODULE__{}

  # The on/off options of an agent, each with the value it has when nothing says otherwise.
  # The one place that lists them: the config reader below, the dashboard form, the CLI's
  # `agent add` switches and `manage_agent`'s `set_flag` all derive their list from here, so a
  # new option is declared once (plus its struct field and the text that explains it).
  # `session_search_scope` is not one of them: it is "self"/"project", not a boolean.
  @switches [
    exempt_message_limit: false,
    trust_untrusted_content: false,
    midrun_fold: false,
    commitments: false,
    micro_compaction: false,
    capability_nudge: false,
    skill_learning: false,
    topic_reroute: false,
    checkpoints: true,
    checkpoint_shell: false
  ]

  @doc "Every on/off option of an agent, with its default (see the list above)."
  @spec switch_defaults() :: keyword(boolean())
  def switch_defaults, do: @switches

  @doc "The names of every on/off option of an agent."
  @spec switches() :: [atom()]
  def switches, do: Keyword.keys(@switches)

  @doc "The default seed persona - the marker for an agent with no identity set yet."
  @spec default_prompt() :: String.t()
  def default_prompt, do: @default_prompt

  # A hand-edited config.json can carry anything where a map belongs.
  defp map_or_empty(map) when is_map(map), do: map
  defp map_or_empty(_other), do: %{}

  # Which accounts an agent may use fails closed: an entry that cannot be read means no account,
  # never "nothing listed", which would be the default one.
  defp grants(nil), do: %{}

  defp grants(map) when is_map(map),
    do: Map.new(map, fn {plugin, list} -> {plugin, if(is_list(list), do: Enum.filter(list, &is_binary/1), else: [])} end)

  defp grants(_unreadable), do: %{Pepe.Plugins.Accounts.unreadable() => []}

  @spec from_map(map()) :: t()
  def from_map(map) when is_map(map) do
    %__MODULE__{
      id: map["id"],
      name: map["name"],
      bare: map["bare"],
      project: map["project"],
      description: map["description"],
      model: map["model"],
      system_prompt: map["system_prompt"] || @default_prompt,
      # No "tools" key at all (a hand-written config.json entry, or one predating this field)
      # means "not decided yet" - default to every tool, same as the CLI and dashboard already
      # do for a freshly created agent. An operator removes what they don't want, rather than
      # having to remember and list everything they do.
      tools: map["tools"] || Pepe.Tools.names(),
      auto_approve: map["auto_approve"] || [],
      can_message: map["can_message"] || [],
      # Preserve nil (the "itself only" default) vs [] (nobody) - don't coalesce.
      can_manage: map["can_manage"],
      hooks: map["hooks"] || [],
      slots: map_or_empty(map["slots"]),
      plugin_accounts: grants(map["plugin_accounts"]),
      max_iterations: map["max_iterations"],
      tool_progress: map["tool_progress"],
      temperature: map["temperature"],
      # Preserve nil (inherit the connection's chain) vs [] (explicitly none).
      fallbacks: map["fallbacks"],
      triage_model: map["triage_model"],
      simple_model: map["simple_model"],
      utility_model: map["utility_model"],
      langfuse_prompt: map["langfuse_prompt"]
    }
    |> put_flags(map)
  end

  # A switch missing or null in the file takes its default; anything else counts as on unless
  # it is literally `false`.
  defp put_flags(agent, map) do
    agent = Enum.reduce(@switches, agent, fn {key, default}, acc -> Map.put(acc, key, switch_value(map[Atom.to_string(key)], default)) end)
    %{agent | session_search_scope: map["session_search_scope"] || "self"}
  end

  defp switch_value(nil, default), do: default
  defp switch_value(false, _default), do: false
  defp switch_value(_value, _default), do: true
end
