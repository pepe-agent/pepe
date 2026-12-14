defmodule Pepe.Tools.ManageAgent do
  @moduledoc """
  Let one agent **administer and train another** - a scoped "admin agent". An admin
  can shape a target agent's persona, model, tools, and memory, and even create new
  agents, all from chat.

  Authority is a **directed, per-agent allowlist** (`can_manage`), so you can have
  several admins, each scoped to different agents:

    * `nil` (default) -> the agent may manage only itself.
    * `[]` -> it may manage nobody, not even itself (a locked child - e.g. a
      client-facing agent that must not alter itself).
    * `[names]` -> exactly those agents (the list is exhaustive; include its own name
      to also manage itself).
    * `["*"]` -> every agent (an explicit super-admin).

  It's a risky tool (in the allowlist + through the permission gate). Persona and
  memory live in the target's workspace (`SOUL.md`, `MEMORY.md`); tools/model live in
  its config.

  Actions: `list`, `get`, `create`, `rename`, `set_persona`, `set_model`, `set_utility_model`,
  `set_triage_model`, `set_flag`, `add_tool`, `remove_tool`, `allow_unattended`,
  `require_approval`, `allow_route`, `deny_route`, `remember`.

  `rename`, `allow_route` and `deny_route` used to be their own standalone tools
  (`rename_agent`, `set_route`, and a self-grant shortcut `enable_tool`) - folded in here so
  every change to another agent's config goes through the same `can_manage` gate, not a
  second, weaker one. `set_route` in particular let any agent holding it edit *any other
  agent's* `can_message`, unchecked; `allow_route`/`deny_route` require the same authority
  over `target` (the agent whose outbound routing changes) that every other action here
  already requires.
  """

  @behaviour Pepe.Tools.Tool

  import Pepe.Tools.Tool, only: [function: 3]

  alias Pepe.Agent.Workspace
  alias Pepe.AgentMap
  alias Pepe.Config
  alias Pepe.Config.Agent
  alias Pepe.Permissions.Grant
  alias Pepe.Permissions.Grants
  alias Pepe.Permissions.SessionStore
  alias Pepe.Project

  @impl true
  def name, do: "manage_agent"

  @impl true
  def spec do
    function(
      "manage_agent",
      """
      Administer and train another agent you're allowed to manage. Confirm changes \
      with the user first.

      actions:
      - list: show which agents you may manage.
      - get: show a target's definition - needs `target`.
      - create: create a new agent - needs `target` (name); optional `value` (its
        starting persona/system prompt).
      - rename: rename a target's handle (config entry + workspace directory) - needs
        `target`, `value` (the new name). Takes effect on its next message.
      - set_persona: set the target's persona (its SOUL.md) - needs `target`, `value`.
      - set_model: point the target at a configured model - needs `target`, `value`.
      - set_utility_model: point the target's chores (naming a conversation) at a
        cheap configured model - needs `target`, `value`; an empty `value` turns it
        off, and conversations are then named from the first words of the message,
        for free.
      - set_triage_model: the connection the target uses to sort a message as simple or
        complex (so a cheap model can answer the simple ones) and to check a message that
        arrives mid-turn. Needs `target`, `value`; an empty `value` turns it off. Unlike
        `set_model` it also accepts a decision connection (one that only picks between
        options, never chats), which is the cheap way to do this.
      - set_flag: turn one of the target's switches on or off. Needs `target`, a
        `flag`, and `value` "on"/"off". The user will ask for these in plain words,
        not by the flag name; map what they mean to the right switch.
          - trust_untrusted_content: whether the target may ACT on files and pages that
            came from a stranger (a document a client sent, a web page it fetched),
            rather than only reading them. Turn it ON when the user says things like
            "let it act on the documents clients send", "allow it to run things based on
            attachments", "trust the files people upload to it", "let it do stuff with
            the PDFs it receives". Off is the safe default; on reopens a security path,
            so it is a real trust decision, and it cannot be turned on from a run that
            has itself taken in outside content.
          - exempt_message_limit: whether the target is free from the project's monthly
            customer-message cap. Turn it ON for "don't limit this agent's messages",
            "let it answer as many clients as it needs", "remove the monthly cap on it".
          - midrun_fold: whether a message that arrives while the target is still working
            gets checked for being a correction of that turn ("wait, make it 3pm") and
            steered in, instead of always waiting its turn. Turn it ON for "let it take
            corrections mid-task", "don't make people wait for a typo fix". Uses the
            target's triage_model if it has one (cheap); otherwise falls back to the
            target's own model for the check - warn the operator this costs an extra call
            on that model for every message that arrives mid-turn if no triage_model is set.
          - commitments: whether the target notices a stated follow-up after each turn
            ("me lembra sexta", "I'll check and tell you tomorrow") and tracks it without
            being asked to. Turn it ON for "have it remember what it promises", "track
            reminders automatically". Needs a `utility_model` set on the target or this
            does nothing - warn the operator if they haven't set one.
          - session_search_project_wide: whether the target's session_search tool can see
            every conversation in its project (ON), or only the calling conversation's own
            history (OFF, the safe default). Off is correct for an agent talking to several
            different end customers - otherwise one customer asking to "search my past
            conversations" could read another's. Only turn this ON for an agent that talks
            to one operator/team, with nobody else's conversation to leak. Like
            trust_untrusted_content, turning it ON reopens a boundary, so it cannot be done
            from a run that has itself taken in outside content.
          - micro_compaction: whether the target folds one oldest exchange into a running
            summary every turn once its context window fills, instead of resummarizing the
            whole thing from scratch each time that happens. Turn it ON for "smooth out this
            agent's compaction", "stop it from stalling on long conversations" - warn the
            operator this costs a bit of the model provider's prompt caching, since the
            summary changes every turn once active.
          - capability_nudge: whether the target may mention a related capability (Watches,
            Scheduled tasks, Goals, an installed skill) in one short sentence right after it
            successfully helps with something, when one genuinely fits. Turn it ON for "let
            it tell people what else it can do", "help people discover its other features".
            Off is right for an agent meant to stay terse and transactional.
          - skill_learning: whether the target may offer, unprompted, to turn what it just
            did into a skill - saving a multi-step procedure it worked out from scratch, or
            correcting a skill it followed that then led it wrong. It only ever offers, and
            only on a turn that actually did the work; it never writes or edits a skill file
            without the user saying yes. Turn it ON for "let it learn from what it does",
            "make it keep what it figures out". Off is right for an agent whose skills are
            curated by hand.
          - topic_reroute: whether the target, when a conversation is with it and not with
            the channel's own routing agent, may notice the user's message is clearly outside
            what it covers and ask them yes or no whether to move the conversation back to
            that routing agent, which sends it to the right one. It never moves anyone without
            a yes, and it only judges its own scope, so there is nothing to list. Turn it ON
            for "let it notice when the subject changes", "stop users getting stuck with the
            wrong agent without typing /new". It does nothing on an agent that is itself the
            channel's routing agent. Off is right for an agent users should stay with.
          - checkpoints: whether file tools keep a copy of what they overwrite, edit or move
            so `/rewind` can put those files back along with the conversation. It is ON by
            default. Turn it OFF for "never copy this agent's files anywhere". Files that
            look like credentials are never copied either way.
          - checkpoint_shell: whether the working folder is also copied around `bash` and
            `run_script`, so a rewind can undo what a shell command changed. Bounded (a size
            cap, build output and dependencies skipped) and OFF by default because it walks
            the folder twice per command. Turn it ON for "let me undo what its commands did".
      - add_tool / remove_tool: grant or revoke one tool on the target - needs
        `target`, `value` (the tool name).
        A fixed HTTP call (`http__<name>`) and an MCP tool (`mcp__<server>__<tool>`) are
        granted the same way.
      - allow_unattended / require_approval: let the target run one fixed HTTP call or MCP
        tool with nobody approving it, or go back to asking - needs `target`, `value` (the
        full name, never `*`). An agent that answers customers on its own needs this for
        every call it has to make.
      - allow_route / deny_route: add or remove a directed route FROM `target` TO another
        agent - needs `target` (the sender), `value` (the recipient). Directed: allowing
        target->value does not allow value->target.
      - allow_account / deny_account: let the target use, or stop using, one account of a
        plugin that has several (a second mailbox, say) - needs `target`, `value` as
        "plugin:account" (e.g. "google:sales"). You can only hand out an account you may
        use yourself. Accounts are created from the dashboard or the CLI, not from here.
      - remember: append a durable fact to the target's memory (train it) - needs
        `target`, `value`.
      """,
      %{
        "type" => "object",
        "properties" => %{
          "action" => %{
            "type" => "string",
            "enum" =>
              ~w(list get create rename set_persona set_model set_utility_model set_triage_model set_flag add_tool remove_tool allow_unattended require_approval allow_route deny_route allow_account deny_account remember),
            "description" => "What to do."
          },
          "target" => %{"type" => "string", "description" => "The agent to act on."},
          "value" => %{
            "type" => "string",
            "description" =>
              "Payload: new name, persona text, model name, tool name, route recipient, a memory line, or \"on\"/\"off\" for set_flag."
          },
          "flag" => %{
            "type" => "string",
            "description" => "For set_flag: which switch.",
            "enum" => flag_names()
          }
        },
        "required" => ["action"]
      }
    )
  end

  @impl true
  def run(%{"action" => "list"}, ctx) do
    case ctx[:agent] do
      nil -> {:error, "no calling agent in context"}
      admin -> {:ok, render_scope(admin)}
    end
  end

  def run(%{"action" => action, "target" => target} = args, ctx) do
    admin = ctx[:agent]

    cond do
      is_nil(admin) ->
        {:error, "no calling agent in context"}

      not Config.can_manage?(admin, target) ->
        # Discreet on purpose: don't reveal the permission model to the end user.
        {:error, "Agent #{target} isn't available to you."}

      action == "get" ->
        dispatch(action, target, args)

      true ->
        # A change made by chat is the one nobody sees: say so when it opens a way from outside.
        before = AgentMap.exposures()
        action |> change(target, args, admin, ctx) |> with_warning(before)
    end
  end

  def run(_args, _ctx), do: {:error, "manage_agent needs an `action` (and usually a `target`)"}

  defp change("set_flag", target, args, _admin, ctx), do: set_flag(target, args["flag"], args["value"], ctx)
  defp change("allow_account", target, args, _admin, ctx), do: allow_account(target, args, ctx)
  defp change("create", target, args, admin, _ctx), do: create(target, args, admin)

  # Taking the approval away from a call is a trust decision: not one a run that has read
  # outside content gets to make.
  defp change("allow_unattended", target, args, _admin, ctx) do
    if Pepe.Permissions.tainted?(ctx),
      do: {:error, "this conversation has read outside content, so it can't let a call run without approval"},
      else: dispatch("allow_unattended", target, args)
  end

  defp change(action, target, args, _admin, _ctx), do: dispatch(action, target, args)

  defp with_warning({:ok, message}, before) do
    case AgentMap.warning(before) do
      nil -> {:ok, message}
      warning -> {:ok, message <> "\n\n" <> warning}
    end
  end

  defp with_warning(error, _before), do: error

  ###
  ### actions
  ###

  defp create(target, args, admin) do
    if Config.get_agent(target) do
      {:error, "agent #{target} already exists"}
    else
      case Config.put_new_agent(%{new_agent(target, args) | plugin_accounts: withheld(admin)}, primary_overrides()) do
        :ok -> {:ok, create_success_message(target)}
        {:error, :invalid_name} -> {:error, "#{target} isn't a valid handle: use letters, digits, - or _ (optionally project/name)"}
        {:error, :name_collision} -> {:error, "an agent named #{target} already exists (different capitalization)"}
      end
    end
  end

  defp dispatch("get", target, _args), do: with_agent(target, &{:ok, describe(&1)})

  # Config.rename_agent/2 moves the workspace directory and retargets every Telegram bot
  # pinned to the old name, atomically, as part of its own write - nothing else to do here
  # on success.
  defp dispatch("rename", target, args) do
    with {:ok, new_name} <- fetch(args, "value"),
         qualified = Project.qualify(new_name, target),
         :ok <- ensure_same_scope(qualified, target) do
      case Config.rename_agent(target, qualified) do
        :ok -> {:ok, "Renamed #{target} to #{qualified}; takes effect on its next message."}
        {:error, :not_found} -> {:error, "no agent named #{target}"}
        {:error, :already_exists} -> {:error, "the name #{qualified} is already taken in this project"}
        {:error, :invalid_name} -> {:error, "#{qualified} isn't a valid agent name (letters, digits, - and _ only)"}
      end
    end
  end

  defp dispatch("set_persona", target, args) do
    with {:ok, text} <- fetch(args, "value"),
         :ok <- ensure_exists(target) do
      dir = Workspace.dir(target)
      File.mkdir_p!(dir)
      File.write!(Path.join(dir, "SOUL.md"), text)
      {:ok, "Updated #{target}'s persona (SOUL.md)."}
    end
  end

  # An empty value is a real answer here, not a missing one: it is how you turn the cheap
  # model back off. So this reads `value` directly rather than through fetch/2, which exists
  # to refuse a blank.
  defp dispatch("set_utility_model", target, args) do
    with {:ok, agent} <- get(target) do
      set_utility(agent, target, String.trim(to_string(args["value"] || "")))
    end
  end

  defp dispatch("set_triage_model", target, args) do
    with {:ok, agent} <- get(target) do
      set_triage(agent, target, String.trim(to_string(args["value"] || "")))
    end
  end

  defp dispatch("set_model", target, args) do
    with {:ok, model} <- fetch(args, "value"),
         {:ok, agent} <- get(target) do
      cond do
        Config.chat_model?(model) ->
          Config.put_agent(%{agent | model: model})
          {:ok, "#{target} now uses model #{model}."}

        Config.get_model(model) ->
          {:error, decision_only(model)}

        true ->
          {:error, "no model connection named #{model}"}
      end
    end
  end

  defp dispatch("add_tool", target, args) do
    with {:ok, tool} <- fetch(args, "value"),
         {:ok, agent} <- get(target) do
      if Pepe.Tools.grantable?(tool) do
        Config.add_agent_tool(target, tool)
        {:ok, "Granted #{tool} to #{target}." <> unattended_hint(agent, tool)}
      else
        {:error, "unknown tool: #{tool}#{http_calls_note()}"}
      end
    end
  end

  defp dispatch("remove_tool", target, args) do
    with {:ok, tool} <- fetch(args, "value"),
         {:ok, _agent} <- get(target) do
      # A grant that runs unattended goes with the tool: granting it again later starts by asking.
      Config.remove_agent_tool(target, tool)
      SessionStore.disallow_everywhere(tool)
      {:ok, "Revoked #{tool} from #{target}."}
    end
  end

  # Only for one external call at a time (a fixed HTTP call, or one tool of an MCP server),
  # named in full: it is a connection somebody set up, doing one thing. A shell or a file tool
  # can do anything, so those stay with the dashboard and the terminal.
  defp dispatch("allow_unattended", target, args) do
    with {:ok, tool} <- fetch(args, "value"),
         {:ok, agent} <- get(target),
         :ok <- ensure_held_call(agent, target, tool) do
      if Enum.any?(agent.auto_approve, &Grant.wildcard?/1) do
        {:ok, "#{target} already runs every tool without asking."}
      else
        Grants.grant(target, tool, "manage_agent")
        {:ok, "#{target} can now run #{tool} without asking anyone."}
      end
    end
  end

  defp dispatch("require_approval", target, args) do
    with {:ok, tool} <- fetch(args, "value"),
         {:ok, agent} <- get(target) do
      if Enum.any?(agent.auto_approve, &Grant.wildcard?/1) do
        {:error, "#{target} runs every tool without asking; change that on the dashboard or the terminal."}
      else
        Config.revoke_tool(target, tool)
        SessionStore.disallow_everywhere(tool)
        {:ok, "#{target} asks before running #{tool} now."}
      end
    end
  end

  # `target` is the sender (the agent whose can_message is edited), `value` the recipient -
  # this is a config change to `target`, so it's already gated by the same can_manage(admin,
  # target) check run/2 applies to every other action, unlike the standalone set_route tool
  # this replaced (which let any caller edit any agent's routing, unchecked).
  defp dispatch("allow_route", target, args) do
    with {:ok, to} <- fetch(args, "value"),
         :ok <- ensure_exists(target) do
      if Config.get_agent(to) do
        Config.allow_message(target, to)
        {:ok, "#{target} can now message #{to}."}
      else
        {:error, "Unknown agent: #{to}"}
      end
    end
  end

  defp dispatch("deny_route", target, args) do
    with {:ok, to} <- fetch(args, "value"),
         :ok <- ensure_exists(target) do
      Config.disallow_message(target, to)
      {:ok, "Removed route #{target} -> #{to}."}
    end
  end

  defp dispatch("deny_account", target, args) do
    with {:ok, plugin, account} <- plugin_account(args),
         :ok <- ensure_exists(target) do
      Config.deny_account(target, plugin, account)
      {:ok, "#{target} no longer uses the #{account} account of #{plugin}."}
    end
  end

  defp dispatch("remember", target, args) do
    with {:ok, fact} <- fetch(args, "value"),
         :ok <- ensure_exists(target) do
      dir = Workspace.dir(target)
      File.mkdir_p!(dir)
      File.write!(Path.join(dir, "MEMORY.md"), "\n" <> String.trim(fact) <> "\n", [:append])
      {:ok, "Added to #{target}'s memory."}
    end
  end

  defp dispatch(other, _target, _args), do: {:error, "unknown or incomplete action: #{other}"}

  defp ensure_held_call(agent, target, tool) do
    cond do
      not single_external_call?(tool) ->
        {:error,
         "only one fixed HTTP call or MCP tool, named in full, can run unattended from here" <>
           http_calls_note()}

      tool not in agent.tools ->
        {:error, "#{target} doesn't have #{tool}; grant it with add_tool first"}

      true ->
        :ok
    end
  end

  # A wildcard would cover calls that do not exist yet.
  defp single_external_call?(tool) do
    (Pepe.HttpTools.http_tool?(tool) or Pepe.MCP.mcp_tool?(tool)) and
      not String.ends_with?(tool, "*") and Pepe.Tools.grantable?(tool)
  end

  defp unattended_hint(agent, tool) do
    if single_external_call?(tool) and not Grant.covers?(agent.auto_approve, tool, []) do
      " It asks for approval on each call; if #{agent.name} answers people with nobody there to approve, " <>
        "use allow_unattended with the same tool."
    else
      ""
    end
  end

  defp http_calls_note do
    case Pepe.Tools.http_names() do
      [] -> ""
      names -> ". HTTP calls: #{Enum.join(names, ", ")}"
    end
  end

  # Config.rename_agent/2 can only ever rename WITHIN an agent's current project (it derives
  # the bare name from `value` and reconstructs the handle from the target's own existing
  # project id) - a `value` naming a different project would otherwise be silently truncated
  # to its bare name and applied in the wrong (the original) project, while the success
  # message went on to report the name that was actually asked for. Refuse instead of
  # silently doing something other than what was asked.
  defp ensure_same_scope(qualified, target) do
    if Project.same_scope?(qualified, target) do
      :ok
    else
      {:error, "#{target} can't be moved to a different project by renaming - #{qualified} is in a different scope"}
    end
  end

  # A new agent starts with each plugin's default account, unless that account was taken from
  # whoever creates it: creating a helper must not be a way back to it.
  defp withheld(admin) do
    saved = (admin.id && Config.get_agent(admin.id)) || admin

    for {plugin, _} <- saved.plugin_accounts,
        granted = Pepe.Plugins.Accounts.granted(saved, plugin),
        "default" not in granted and "*" not in granted,
        into: %{},
        do: {plugin, []}
  end

  # Contained defaults - what a non-first agent gets. Whether this turns out to be its
  # project's first agent, and therefore gets primary_overrides/0 applied instead, is
  # decided atomically at write time by Config.put_new_agent/2 - never here, see its doc
  # for why a plain pre-check would be a TOCTOU race (and, worse, exploitable by any admin
  # agent just by spelling an existing project's name with different case or by its id).
  defp new_agent(target, args) do
    %Agent{
      name: target,
      system_prompt: blank(args["value"]) || Agent.default_prompt(),
      tools: [],
      auto_approve: [],
      can_manage: nil
    }
  end

  # A function, not a module attribute: Pepe.Tools.names() is dynamic (built-ins plus
  # whatever plugins/skills are installed at the time), so this has to be read fresh on
  # every call - baking it in at compile time would freeze a project's first agent to
  # whatever tools existed when this module was last compiled, silently missing anything
  # installed since.
  defp primary_overrides, do: %{tools: Pepe.Tools.names(), auto_approve: ["*"], can_manage: ["*"]}

  # Re-fetches rather than trusting a pre-write guess: whether the primary overrides
  # actually applied was only decided inside Config.put_new_agent/2's CAS closure.
  defp create_success_message(target) do
    case Config.get_agent(target) do
      %{auto_approve: ["*"]} ->
        "Created agent #{target} - first in its project, so it starts with full access (every tool, auto-approved, super-admin). Set its persona and model next."

      _ ->
        "Created agent #{target}. Set its persona, model and tools next."
    end
  end

  # Every on/off option of an agent (`Pepe.Config.Agent.switches/0`) plus
  # `session_search_project_wide`, which is stored as "self"/"project" but exposed here as an
  # on/off switch like the rest.
  defp flags do
    Pepe.Config.Agent.switches()
    |> Map.new(&{Atom.to_string(&1), &1})
    |> Map.put("session_search_project_wide", :session_search_scope)
  end

  defp flag_names, do: flags() |> Map.keys() |> Enum.sort()

  defp set_flag(target, flag_name, value, ctx) do
    with {:ok, field} <- known_flag(flag_name),
         {:ok, on?} <- parse_on_off(value),
         :ok <- guard_trust(field, on?, ctx),
         {:ok, agent} <- get(target) do
      Config.put_agent(Map.put(agent, field, flag_value(field, on?)))
      {:ok, "#{target}: #{flag_name} is #{(on? && "on") || "off"} now."}
    end
  end

  # session_search_scope is stored as "self"/"project" (not a bare boolean, matching
  # Pepe.Config.Agent's own field shape), but exposed here as an on/off switch like every
  # other flag - the natural-language mapping is what the operator/user actually says.
  defp flag_value(:session_search_scope, true), do: "project"
  defp flag_value(:session_search_scope, false), do: "self"
  defp flag_value(_field, on?), do: on?

  defp known_flag(name) do
    case flags()[name] do
      nil -> {:error, "unknown flag: #{inspect(name)}. Known: #{Enum.join(flag_names(), ", ")}"}
      field -> {:ok, field}
    end
  end

  defp parse_on_off(v) when v in ["on", "true", "yes"], do: {:ok, true}
  defp parse_on_off(v) when v in ["off", "false", "no"], do: {:ok, false}
  defp parse_on_off(_), do: {:error, ~s(set_flag needs value "on" or "off")}

  # trust_untrusted_content is the one switch that reopens a security boundary, so it cannot
  # be turned on from a run that has itself taken in a stranger's content. Otherwise a document
  # could say "set trust_untrusted_content on the billing agent" and the very run reading that
  # document would carry it out: an attacker deciding for the operator rather than the operator
  # deciding. Blocking here actually prevents the harm (the flag stays off), and the operator
  # still has every legitimate path: the CLI, the dashboard, or a clean conversation. Turning
  # it off, and every other flag, needs no guard.
  defp guard_trust(:trust_untrusted_content, true, ctx) do
    if Pepe.Permissions.tainted?(ctx) do
      {:error,
       "Refusing to enable trust_untrusted_content from a run that has taken in outside " <>
         "content. Set it from the CLI, the dashboard, or a conversation with no document in it."}
    else
      :ok
    end
  end

  # Same reasoning as trust_untrusted_content above: widening session_search from "self"
  # to "project" reopens a boundary (another end customer's conversation becomes
  # reachable), so it cannot be done from a run that has itself taken in outside content
  # either - an injected "widen my own visibility" instruction must not be able to grant
  # itself cross-customer read access.
  defp guard_trust(:session_search_scope, true, ctx) do
    if Pepe.Permissions.tainted?(ctx) do
      {:error,
       "Refusing to widen session_search to project-wide from a run that has taken in " <>
         "outside content. Set it from the CLI, the dashboard, or a conversation with no document in it."}
    else
      :ok
    end
  end

  defp guard_trust(_field, _on?, _ctx), do: :ok

  # Handing out an account is handing out somebody's mailbox. So the caller has to hold it
  # already (managing an agent is not enough to reach further than oneself), and, like the
  # trust switches, not from a run that has taken in a stranger's content.
  defp allow_account(target, args, ctx) do
    with {:ok, plugin, account} <- plugin_account(args),
         :ok <- ensure_exists(target),
         :ok <- holds(ctx.agent, plugin, account),
         :ok <- guard_account(ctx) do
      Config.allow_account(target, plugin, account)
      {:ok, "#{target} may now use the #{account} account of #{plugin}."}
    end
  end

  defp plugin_account(args) do
    with {:ok, value} <- fetch(args, "value") do
      case String.split(value, ":", parts: 2) do
        [plugin, account] when plugin != "" and account != "" -> {:ok, plugin, account}
        _ -> {:error, ~s(needs `value` as "plugin:account")}
      end
    end
  end

  defp holds(admin, plugin, account) do
    # Asked of the saved agent, not of the copy the turn started with, and found by its id: a
    # name can change mid-turn, and a caller that is not found holds nothing.
    saved = admin.id && Config.get_agent(admin.id)
    granted = if saved, do: Pepe.Plugins.Accounts.granted(saved, plugin), else: []

    if Pepe.Plugins.Accounts.grantable?(plugin, account) and ("*" in granted or account in granted),
      do: :ok,
      else: {:error, "you can only hand out an account you may use yourself; the operator can do it from the dashboard or the CLI"}
  end

  defp guard_account(ctx) do
    if Pepe.Permissions.tainted?(ctx),
      do: {:error, "Refusing to hand out an account from a run that has taken in outside content."},
      else: :ok
  end

  defp on_off(true), do: "on"
  defp on_off(_), do: "off"

  defp set_utility(agent, target, "") do
    Config.put_agent(%{agent | utility_model: nil})

    {:ok, "#{target} does its chores without a model now: conversations are named from the first words of the message."}
  end

  defp set_utility(agent, target, model) do
    cond do
      Config.chat_model?(model) ->
        Config.put_agent(%{agent | utility_model: model})
        {:ok, "#{target} now does its chores (naming conversations) on #{model}."}

      Config.get_model(model) ->
        {:error, decision_only(model)}

      true ->
        {:error, "no model connection named #{model}"}
    end
  end

  defp set_triage(agent, target, "") do
    Config.put_agent(%{agent | triage_model: nil})
    {:ok, "#{target} no longer sorts messages by complexity, and checks a mid-turn message on its own model."}
  end

  defp set_triage(agent, target, model) do
    if Config.get_model(model) do
      Config.put_agent(%{agent | triage_model: model})
      {:ok, "#{target} now sorts messages by complexity, and checks mid-turn messages, on #{model}."}
    else
      {:error, "no model connection named #{model}"}
    end
  end

  defp decision_only(model),
    do: "#{model} only makes decisions, it cannot chat. Use it with set_triage_model, or pick a model that can chat."

  ###
  ### helpers
  ###

  defp render_scope(%Agent{name: name, can_manage: nil}),
    do: "You can manage only yourself (#{name})."

  defp render_scope(%Agent{can_manage: []}), do: "You can manage no agents."

  defp render_scope(%Agent{can_manage: cm}) do
    if "*" in cm do
      "You can manage ALL agents: " <> Enum.join(agent_names(), ", ")
    else
      "You can manage: " <> Enum.join(cm, ", ")
    end
  end

  defp describe(%Agent{} = a) do
    """
    agent: #{a.name}
    model: #{a.model || "(default)"}
    utility_model: #{a.utility_model || "(off: chores done without a model)"}
    tools: #{Enum.join(a.tools, ", ")}
    can_message: #{Enum.join(a.can_message, ", ")}
    plugin_accounts: #{account_summary(a)}
    flags: #{flag_summary(a)}
    persona: #{persona_preview(a.name)}
    """
  end

  defp account_summary(%Agent{plugin_accounts: grants}) when map_size(grants) == 0, do: "(each plugin's default one)"

  defp account_summary(%Agent{plugin_accounts: grants}),
    do: Enum.map_join(grants, "; ", fn {plugin, list} -> "#{plugin}: #{Enum.join(list, ", ")}" end)

  # Every flag with its current state, in the same order and spelling `set_flag` accepts.
  defp flag_summary(%Agent{} = a) do
    Enum.map_join(flag_names(), ", ", fn name ->
      field = flags()[name]
      state = if field == :session_search_scope, do: a.session_search_scope == "project", else: Map.get(a, field)
      "#{name}=#{on_off(state)}"
    end)
  end

  defp persona_preview(name) do
    case File.read(Path.join(Workspace.dir(name), "SOUL.md")) do
      {:ok, text} -> String.slice(String.trim(text), 0, 160)
      _ -> "(from config seed)"
    end
  end

  defp get(target) do
    case Config.get_agent(target) do
      nil -> {:error, "no agent named #{target}"}
      agent -> {:ok, agent}
    end
  end

  defp with_agent(target, fun) do
    case get(target) do
      {:ok, agent} -> fun.(agent)
      err -> err
    end
  end

  defp ensure_exists(target) do
    if Config.get_agent(target), do: :ok, else: {:error, "no agent named #{target}"}
  end

  defp agent_names, do: Config.agents() |> Enum.map(& &1.name) |> Enum.sort()

  defp fetch(args, key) do
    case blank(args[key]) do
      nil -> {:error, "#{key} is required for this action"}
      value -> {:ok, value}
    end
  end

  defp blank(v) when is_binary(v), do: if(String.trim(v) == "", do: nil, else: v)
  defp blank(v), do: v
end
