defmodule Pepe.Agent.Runtime do
  @moduledoc """
  The agent conversation loop - the heart of Pepe.

  Given an agent, a model connection and a list of messages, it calls the model,
  executes any requested tool calls, feeds the results back, and repeats until
  the model produces a final answer (or hits `max_iterations`).

  Emits lifecycle events through an optional `:on_event` callback:

      {:assistant_delta, text}      # streamed text fragment (streaming only)
      {:assistant, text}            # a full assistant turn
      {:tool_call, name, args}      # the agent decided to call a tool
      {:tool_denied, name, reason}  # the user refused to authorize the tool (reason may be nil)
      {:tool_result, name, output}  # the tool returned
      {:output_cap, model, cap}     # the provider had no room for an answer that big; asked again for a smaller one
      {:done, content}              # final answer
      {:error, reason}

  Risky tool calls are gated through `Pepe.Permissions`: pass an `:authorize`
  callback (and the surface gets a `:session_key`) and the loop asks the user
  before running them. With no `:authorize` there is nobody to ask, so only what the
  operator pre-approved on the agent runs and everything else is refused. Pass
  `:untrusted` when the opening message already carries content from a stranger (a
  document sent in), which withdraws pre-approval for the run.

  `:ask_user` is the same shape for a different purpose: the `ask_user` tool's own
  multiple-choice prompt, rendered natively by whatever surface supplied the
  callback. With no `:ask_user` the tool fails outright instead of hanging on a
  button nobody can press.

  Every event above (plus synthetic `:run_start`/`:run_end` bookends) is also fanned out,
  asynchronously and best-effort, to any installed `Pepe.Agent.RunObserver` plugins - see
  `Pepe.Agent.RunObservers`.
  """

  require Logger

  alias Pepe.Agent.Compaction
  alias Pepe.Agent.LoopGuard
  alias Pepe.Agent.RecipeNote
  alias Pepe.Agent.SkillLearning
  alias Pepe.Config
  alias Pepe.Config.Agent
  alias Pepe.Config.Model
  alias Pepe.LLM
  alias Pepe.LLM.Cooldown
  alias Pepe.LLM.Message
  alias Pepe.LLM.OutputCap
  alias Pepe.Tools

  @stopped_message "(stopped: max iterations reached)"
  # When an agent sets no `max_iterations`, it runs until done. This is only a runaway backstop
  # (LoopGuard stops a genuine spin long before), so keep it well above any real multi-step task.
  @max_iterations_backstop 250

  @out_of_turns_nudge "You're out of turns for this task. Do not call any more tools - " <>
                        "reply now with your best summary of what you found or accomplished " <>
                        "so far, and what (if anything) is left unfinished."

  @doc false
  def name, do: "builtin"

  # Every option the loop reads. It has to be every one: a caller passing an option that
  # is missing here is a call Dialyzer says can never succeed, which is how `:review` and
  # `:agent_chain` were found sitting outside a type that had quietly stopped keeping up
  # with the code.
  @type opts :: [
          model: Model.t(),
          on_event: (term() -> any()),
          stream: boolean(),
          cwd: String.t(),
          # Set only by a caller that hands the model someone else's already-open
          # project (the ACP editor bridge) - see Pepe.Agent.Workspace.resolve_in_ctx/2's
          # doc for why this is a distinct key from plain `cwd` above, not a stronger
          # default for it.
          cwd_override: String.t() | nil,
          session_key: String.t() | nil,
          agent_switch_locked: boolean(),
          source: String.t() | nil,
          sender: String.t() | nil,
          review: boolean(),
          learn: boolean(),
          review_run: String.t() | nil,
          review_actor: String.t() | nil,
          untrusted: boolean(),
          images: [map()] | nil,
          agent_chain: [String.t()] | nil,
          authorize: (String.t(), term(), map() -> Pepe.Permissions.decision()) | nil,
          graph_run_id: String.t() | nil
        ]

  @doc """
  Run the loop over an existing message list. Returns
  `{:ok, final_content, all_messages}` or `{:error, reason}`.
  """
  @spec run(Agent.t(), [map()], opts()) ::
          {:ok, String.t(), [map()]} | {:error, term()}
  def run(%Agent{} = agent, messages, opts \\ []) do
    own_trace? =
      Pepe.Trace.start(agent.name, opts[:session_key], last_user_text(messages), opts[:source], opts[:sender]) ==
        :started

    own_observers? = Pepe.Agent.RunObservers.attach(agent.name) == :started

    try do
      result = do_run_gated(agent, messages, opts)
      if own_trace?, do: Pepe.Trace.finish(result)
      if own_observers?, do: Pepe.Agent.RunObservers.finish(run_status(result))
      result
    after
      # Runs in addition to the explicit finish/1 above on the normal path (safe: finish/1
      # is a no-op the second time) - the only path that reaches THIS without having
      # reached that one is a raise/exit, which is exactly what this exists to cover.
      if own_observers?, do: Pepe.Agent.RunObservers.finish(:crashed)
    end
  end

  # The message-level counterpart to Pepe.Permissions.gate/3's own (tool-call-scoped)
  # Policy.veto/3 check - a policy that opts into the optional check_run/3 callback (see
  # Pepe.Permissions.Policy's moduledoc) can block a whole run before it starts, ahead of
  # any tool call. Checked here, not inside do_run/3, so a blocked run never touches the
  # model, never spends a taint/grant reset, and reports through the exact same
  # trace/RunObservers finish path as any other run outcome.
  defp do_run_gated(agent, messages, opts) do
    case Pepe.Permissions.Policy.veto_run(agent, last_user_text(messages) || "", %{}) do
      :allow -> run_via_harness(agent, messages, opts)
      {_kind, reason} -> {:error, {:policy_denied, reason}}
    end
  end

  # "harness" (Pepe.Slots) lets a plugin replace this whole loop - own its own turn/tool
  # dispatch (delegating to an external agent CLI, say) instead of only a model call or a
  # single tool. Dispatched here directly, not through Pepe.Slots.Guard like every other
  # slot: Guard runs a non-default occupant in an isolated Task with an empty process
  # dictionary, which is correct for a pure function (a memory search, a shell command)
  # but wrong here - a harness occupant calls back into Pepe.Permissions/Pepe.Tools
  # exactly as this module's own loop/7 does, and both read turn state (taint, run
  # grants) from THIS process's dictionary. See Pepe.Agent.Harness's moduledoc.
  defp run_via_harness(agent, messages, opts) do
    case Pepe.Slots.occupant("harness", agent) do
      __MODULE__ -> do_run(agent, messages, opts)
      mod -> call_harness(mod, agent, messages, opts)
    end
  end

  defp call_harness(mod, agent, messages, opts) do
    # A harness plugin calls back into Pepe.Permissions exactly as the builtin loop does
    # (see run_via_harness/3's own comment) - it needs the same clean-start reset do_run/3
    # gives the builtin path, or it inherits whatever taint/grants happen to be sitting in
    # this process (stale from an earlier run sharing it, or simply never set), and
    # `opts[:untrusted]` - the mark that says this run's opening message already carries a
    # stranger's content - would silently never reach a plugin harness at all.
    reset_run_state(opts)

    case mod.run(agent, messages, opts) do
      {:ok, content, msgs} = ok when is_binary(content) and is_list(msgs) -> ok
      {:error, _} = err -> err
      other -> harness_failed(agent, messages, opts, {:bad_return, other})
    end
  rescue
    e -> harness_failed(agent, messages, opts, {:crashed, Exception.message(e)})
  catch
    kind, reason -> harness_failed(agent, messages, opts, {:crashed, {kind, reason}})
  end

  # Pepe.Slots.degrade_mode("harness") is :error, not the more common :fallback: a harness
  # that crashed mid-turn may already have taken real, non-idempotent action through its
  # own means (sent a reply, run a tool), so silently re-running the whole turn on the
  # builtin loop risks doing that work twice - the same reasoning "sandbox" uses.
  defp harness_failed(agent, messages, opts, reason) do
    Logger.error("[runtime] harness occupant #{inspect(Pepe.Slots.occupant("harness", agent))} failed (#{inspect(reason)})")

    case Pepe.Slots.degrade_mode("harness") do
      :fallback -> do_run(agent, messages, opts)
      :error -> {:error, reason}
    end
  end

  # Start clean. The "this run took in outside content" mark lives in the process
  # dictionary (Pepe.Permissions), and a run gets its own process on every gateway. A run
  # that shares a process with an earlier one (a test, a REPL, or a harness's own failed
  # attempt falling back to the builtin) must not inherit its taint, and `:untrusted` from
  # the caller is how a run is born tainted when its opening message already carries a
  # document. Called at the top of both do_run/3 and call_harness/4 - whichever actually
  # ends up owning the turn gets this exactly once, right before it starts.
  defp reset_run_state(opts) do
    Pepe.Permissions.untaint()
    Pepe.Permissions.clear_run_grants()
    if opts[:untrusted] == true, do: Pepe.Permissions.taint()
  end

  defp run_status({:ok, _content, _messages}), do: :ok
  defp run_status({:error, {:policy_denied, _reason}}), do: :denied
  defp run_status({:error, _reason}), do: :error

  # The most recent user message text, to label a trace with what triggered it.
  defp last_user_text(messages) do
    Enum.reduce(messages, nil, fn m, acc ->
      m = Map.new(m, fn {k, v} -> {to_string(k), v} end)
      if m["role"] == "user" and is_binary(m["content"]), do: m["content"], else: acc
    end)
  end

  defp do_run(%Agent{} = agent, messages, opts) do
    reset_run_state(opts)
    chain = resolve_chain(agent, opts)
    Pepe.Trace.event({:run, run_info(agent, chain)})

    case preflight_gate(chain, agent) do
      :ok -> run_chain(agent, chain, messages, opts)
      {:error, _} = error -> error
    end
  end

  # The failover chain: an explicit :model wins (single-entry chain, bypasses the slot
  # entirely - a caller pinning a model means exactly that model, not whatever policy a
  # model_select occupant might apply); otherwise the model_select slot decides
  # (Config.model_chain_for_agent/1 by default, unless a plugin occupies the slot - see
  # Pepe.Slots). Transient errors advance down the chain.
  defp resolve_chain(agent, opts) do
    case opts[:model] do
      nil ->
        case Pepe.Slots.Guard.call("model_select", :chain_for, [agent], agent) do
          {:ok, chain} -> chain
          {:error, _} -> Config.model_chain_for_agent(agent)
        end

      model ->
        [model]
    end
  end

  # The setup of this run, for the trace: the model it will call first, where that model
  # lives, the fallbacks behind it and how many tools the agent holds. Never the API key.
  defp run_info(agent, chain) do
    case chain do
      [first | rest] ->
        %{
          "agent" => agent.name,
          "model" => first.name,
          "model_id" => first.model,
          "api" => first.api,
          "host" => URI.parse(first.base_url || "").host,
          "fallbacks" => Enum.map(rest, & &1.name),
          "tools" => length(agent.tools || [])
        }

      [] ->
        %{"agent" => agent.name, "model" => nil, "fallbacks" => [], "tools" => length(agent.tools || [])}
    end
  end

  # Every reason a run must not even start: no model, a redaction requirement the agent
  # can't meet, or a project-level spend gate already tripped.
  defp preflight_gate(chain, agent) do
    cond do
      chain == [] ->
        {:error, :no_model_configured}

      # A model marked `require_redaction` refuses to run unless the agent redacts.
      Enum.any?(chain, & &1.require_redaction) and not Pepe.Hooks.any?(agent) ->
        {:error, :redaction_required}

      # A project at its monthly spend cap stops here (no new model calls).
      Pepe.Usage.over_budget?(Pepe.Project.of(agent.name)) ->
        {:error, :budget_exceeded}

      # A project with a prepaid balance (see Pepe.Usage.Prepaid) that's run out - a
      # separate, opt-in gate from the monthly cap above, both checked because a
      # project can have either, both, or neither.
      Pepe.Usage.Prepaid.exhausted?(Pepe.Project.of(agent.name)) ->
        {:error, :balance_exhausted}

      true ->
        :ok
    end
  end

  defp run_chain(agent, chain, messages, opts) do
    ctx = %{
      cwd: opts[:cwd] || File.cwd!(),
      cwd_override: opts[:cwd_override],
      agent: agent,
      # The primary model (same head-of-chain compact_for_send/4 sizes against), so a
      # tool can size its output to the model's context window (read_file's page cap).
      # Failover mid-run may answer with a later model in the chain; sizing against the
      # head is the same approximation compaction already makes.
      model: hd(chain),
      session_key: opts[:session_key],
      # Whether the owning connection refuses manage_channel's bind_topic/unbind_topic this
      # turn (switch_agent itself is hidden from `specs` above rather than merely refused
      # here - see hide_switch_agent/2) - set by the surface (webhooks/telegram) via
      # Session's own per-turn opts, never derived here from session_key: a webhook session
      # key carries no connection slug, so a fresh lookup from it can be ambiguous across two
      # connections that share a provider+agent pair (see Pepe.Webhooks.session_key/2). The
      # surface already knows unambiguously which connection this turn belongs to; this just
      # carries that verdict.
      agent_switch_locked: opts[:agent_switch_locked] == true,
      # Whether this conversation is currently with someone other than the channel's own agent
      # (set by Session), i.e. whether there is anyone for `hand_back` to hand it back to.
      handback: opts[:handback] == true,
      authorize: opts[:authorize],
      ask_user: opts[:ask_user],
      # When true (autonomous consolidation), file writes are staged for review
      # instead of applied - see Pepe.Approval.
      review: opts[:review] == true,
      # Set only for a background skill review or curator pass (see Pepe.Skills.Review): an
      # id the tools use to remember what this run has read, and who to name in the ledger.
      # Its presence is what marks a skill write as "nobody is present" to Pepe.Skills.Manage.
      # Whether this conversation may feed what the agent keeps (set by the surface through
      # Session): false for an anonymous widget visitor or a client on a customer-facing bot.
      learn: opts[:learn] != false,
      review_run: opts[:review_run],
      review_actor: opts[:review_actor],
      # The agent-to-agent call chain, for routing loop/hop guards (send_to_agent).
      agent_chain: opts[:agent_chain],
      # Set only while a Pepe.Graph.Runner node is executing - `run_graph`'s tool reads
      # this from ctx (never Process.get) to refuse graph-calls-graph, because a
      # non-concurrent tool call still runs inside a spawned Task.async_stream worker
      # whenever the model's response batches it alongside another non-concurrent call
      # (see run_step/2 below), and a process dictionary set in the parent doesn't cross
      # into that worker.
      graph_run_id: opts[:graph_run_id]
    }

    # Which tools are on offer this turn is the registry's call (`Tools.offered?/2`), asked of
    # the same ctx the tools then run with. What remains here is the one thing that is not a
    # whole tool going on or off: a locked channel keeps `manage_channel` but loses two of its
    # actions.
    specs = agent.tools |> Tools.specs(ctx) |> strip_locked_actions(ctx.agent_switch_locked)

    loop(agent, chain, messages, specs, ctx, opts, agent.max_iterations || @max_iterations_backstop)
  end

  # A model that never sees a locked-out capability never tries it, rather than trying and
  # being told no every time - it costs tokens on every single turn for nothing. switch_agent
  # is single-purpose, so it's hidden outright (its own `offered?/1`, see Pepe.Tools.Tool);
  # manage_channel is a multi-action tool (list,
  # set_trainers, ...) with unrelated legitimate uses, so it stays visible and only loses
  # "bind_topic"/"unbind_topic" from its own `action` enum - the model can still see and use
  # the tool, it just can no longer construct a call the API's own schema would accept for
  # either of those two actions.
  @manage_channel_action_enum ["function", "parameters", "properties", "action", "enum"]

  defp strip_locked_actions(nil, _locked?), do: nil
  defp strip_locked_actions(specs, false), do: specs
  defp strip_locked_actions(specs, true), do: Enum.map(specs, &strip_bind_topic_actions/1)

  defp strip_bind_topic_actions(%{"function" => %{"name" => "manage_channel"}} = spec) do
    case get_in(spec, @manage_channel_action_enum) do
      nil -> spec
      enum -> put_in(spec, @manage_channel_action_enum, enum -- ["bind_topic", "unbind_topic"])
    end
  end

  defp strip_bind_topic_actions(spec), do: spec

  @doc """
  Convenience: start a fresh conversation from a single user prompt.
  Returns `{:ok, final_content, all_messages}`.
  """
  @spec converse(Agent.t(), String.t(), opts()) :: {:ok, String.t(), [map()]} | {:error, term()}
  def converse(%Agent{} = agent, prompt, opts \\ []) do
    # The time rides along as an ephemeral note, not inside system_prompt/1 - see
    # Pepe.Agent.Workspace.time_reminder/0.
    messages =
      [Message.system(Pepe.Agent.Workspace.system_prompt(agent))] ++
        Pepe.Agent.Workspace.time_reminder() ++ [Message.user(prompt)]

    run(agent, messages, opts)
  end

  # Out of turns: rather than a bare hard stop, spend one last call with no
  # tools offered (so the model can't ask for yet another turn) forcing it to
  # summarize whatever it found/did instead of leaving the user with nothing.
  defp loop(agent, chain, messages, _specs, ctx, opts, 0) do
    nudge = Message.user(@out_of_turns_nudge)
    chat_opts = [temperature: agent.temperature, images: opts[:images]]
    to_send = compact_for_send(agent, chain, messages, ctx)

    case chat_with_failover(chain, to_send ++ [nudge], chat_opts, ctx, opts) do
      {:ok, %{content: content}} when is_binary(content) and content != "" ->
        emit(opts, {:assistant, content})
        emit(opts, {:done, content})
        # The nudge is an internal instruction, never user text - it must not enter the persisted
        # history, or a later turn would re-read "you're out of turns" as real conversation.
        {:ok, content, messages ++ [Message.assistant(content)]}

      {:error, reason} ->
        emit(opts, {:error, reason})
        {:error, reason}

      _ ->
        emit(opts, {:done, @stopped_message})
        # Record the notice the user was just shown, so the persisted history matches what they saw.
        {:ok, @stopped_message, messages ++ [Message.assistant(@stopped_message)]}
    end
  end

  defp loop(agent, chain, messages, specs, ctx, opts, iterations_left) do
    # `opts[:images]` (a caller-supplied per-turn attachment, never persisted - see
    # Pepe.LLM.with_images/2) has to ride along on every one of this turn's model calls, not
    # just the first: `to_send` is recompacted each iteration, and with_images/2 attaches to
    # whichever message ends up last in that list at send time. Dropping it here meant an
    # attached image was silently never sent to the model at all - found via review, no
    # working vision path (Telegram's own photo handling included) actually exercised this
    # past the gateway that builds `opts`.
    chat_opts = [tools: specs, temperature: agent.temperature, images: opts[:images]]

    # Fold any /inline messages the caller injected mid-turn (`Session.inline/2`) into
    # the history as user turns before this iteration's model call, so the agent reacts
    # to them right away instead of only after the turn finishes.
    messages = drain_steer(messages, opts)

    # Split what the model SEES from what we RETURN. `to_send` is compacted to fit the window; the
    # returned/persisted history stays the full, uncompacted list. This separation is load-bearing:
    # the caller (Session.spawn_run) recovers this turn's new messages by dropping the prior history
    # by length - if compaction shrank the list in place, that drop would eat into the turn and
    # silently lose it (and re-summarize every turn after). A no-op until the history is large.
    # Opt-in (`skill_learning`), and empty for every turn that hasn't earned it: one
    # ephemeral note inviting the agent to offer to save what it just worked out as a
    # skill, or to correct a skill that just led it wrong. Appended to what is SENT and
    # nowhere else, exactly like the out-of-turns nudge below - it is chrome about this
    # turn, and persisting it would have a later turn read it back as conversation. See
    # Pepe.Agent.SkillLearning for the criterion and why it lives in code rather than in
    # the system prompt.
    to_send =
      compact_for_send(agent, chain, messages, ctx) ++
        SkillLearning.reminders(agent, messages) ++ RecipeNote.reminders(agent, messages, ctx)

    result = chat_with_failover(chain, to_send, chat_opts, ctx, opts)

    case result do
      {:ok, %{tool_calls: tool_calls} = res} when tool_calls != [] ->
        if res.content && res.content != "", do: emit(opts, {:assistant, res.content})

        assistant_msg = Message.assistant_tool_calls(res.content, tool_calls)
        tool_msgs = run_tools(tool_calls, ctx, opts)

        new_messages = messages ++ [assistant_msg] ++ tool_msgs

        # Stuck-loop guard: the model is spinning with no progress - repeating one call, or
        # flip-flopping between two and never converging (see Pepe.Agent.LoopGuard). Drop to
        # the terminal branch, which strips tools and makes it summarize instead of looping to
        # max_iterations.
        if LoopGuard.stuck?(tool_calls, messages) do
          loop(agent, chain, new_messages, specs, ctx, opts, 0)
        else
          loop(agent, chain, new_messages, specs, ctx, opts, iterations_left - 1)
        end

      # The provider signalled failure (an SSE `response.failed`/`error`, a mapped `finish_reason`).
      # Treat it as an error regardless of any partial content. Without this it falls through as a
      # successful reply: an empty one (a provider outage read as the agent calmly saying nothing),
      # or worse, one carrying the provider's error text as if it were the agent's answer (the
      # Anthropic adapter folds an SSE `error` event's message into `content`).
      {:ok, %{finish_reason: "error"} = result} ->
        reason = {:provider_error, provider_error_detail(result)}
        emit(opts, {:error, reason})
        {:error, reason}

      {:ok, %{content: content}} ->
        content = content || ""
        emit(opts, {:assistant, content})
        emit(opts, {:done, content})
        # The turn is over: count each skill it opened as used or failed (curator's clock).
        SkillLearning.record_outcomes(messages, ctx)
        {:ok, content, messages ++ [Message.assistant(content)]}

      {:error, reason} ->
        emit(opts, {:error, reason})
        {:error, reason}
    end
  end

  # A provider-signalled failure carries its own reason: the streaming adapters fold the
  # provider's error text into `content` (see Pepe.LLM.Responses / Messages). Surface it, so the
  # log and trace say *why* the model call failed instead of an opaque `:provider_error`.
  defp provider_error_detail(%{content: c}) when is_binary(c) and c != "", do: c
  defp provider_error_detail(_), do: "provider signalled an error with no message"

  # Pull every pending `{:steer, text, sender}` off the run task's mailbox
  # (non-blocking) and append each as a user message. Emits a lifecycle event so a
  # live surface can show the injected line was picked up.
  defp drain_steer(messages, opts) do
    receive do
      {:steer, text, sender} ->
        emit(opts, {:inline, text})
        drain_steer(messages ++ [steer_message(text, sender)], opts)
    after
      0 -> messages
    end
  end

  # A steer folded in by midrun_fold can come from a different person than the one who
  # started the turn (a group chat) - and the turn's single ephemeral "Current sender"
  # note (Session.sender_note/1) only names the original sender, so without its own
  # label this message would read as theirs. The label is embedded in the message
  # content permanently, but written exactly once, right here, and never rewritten
  # afterward - nothing mutates stored history anymore - so it replays byte-identical
  # across turns and doesn't recreate the old strip-and-retag cache-breaking pattern.
  # No sender (`/inline`, a DM, a source with no sender concept) means no label.
  defp steer_message(text, nil), do: Message.user(text)

  defp steer_message(text, sender),
    do: Message.user("<system-reminder>\nCurrent sender: #{sender}\n</system-reminder>\n#{text}")

  # Routed through the "compaction" slot (Pepe.Slots), not called directly - a plugin can
  # take over condensation the same way memory/web_search/sandbox already can. The builtin
  # occupant (Pepe.Agent.Compaction.compact/4) is where agent.micro_compaction's
  # amortized-per-turn-fold-vs-full-resummarize choice actually lives now; see its
  # moduledoc for that tradeoff. A crash/timeout degrades to the builtin for this call
  # (Pepe.Slots.degrade_mode("compaction") == :fallback), and the builtin itself never
  # errors, so `messages` unchanged is the only other possible outcome.
  defp compact_for_send(agent, chain, messages, ctx) do
    case Pepe.Slots.Guard.call("compaction", :compact, [messages, hd(chain), agent, ctx[:session_key]], agent) do
      {:ok, compacted} -> compacted
      {:error, _reason} -> messages
    end
  end

  # Try each model in the chain; advance ONLY on transient failures (rate limit,
  # server error, network) - auth/request errors fail fast (a bad key on model B
  # won't be fixed by model C's endpoint, and 4xx would just repeat).
  defp chat_with_failover(chain, messages, chat_opts, ctx, opts),
    do: chat_with_failover(chain, messages, chat_opts, ctx, opts, 0)

  # A model still cooling down from a recent transient failure is skipped straight to the
  # next one in the chain, without spending a real HTTP call on a connection that's likely to
  # fail again - unless it's the only option left, in which case it's always tried anyway
  # (fail-open: cooldown exists to save a wasted call, never to make an agent go silent).
  defp chat_with_failover([model | rest], messages, chat_opts, ctx, opts, capped) when rest != [] do
    if Cooldown.cooling_down?(model) do
      require Logger

      Logger.info("[llm] #{model.name} is cooling down, skipping straight to #{hd(rest).name}")
      emit(opts, {:failover, model.name, hd(rest).name})
      chat_with_failover(rest, messages, chat_opts, ctx, opts, 0)
    else
      do_chat_with_failover([model | rest], messages, chat_opts, ctx, opts, capped)
    end
  end

  defp chat_with_failover(chain, messages, chat_opts, ctx, opts, capped),
    do: do_chat_with_failover(chain, messages, chat_opts, ctx, opts, capped)

  defp do_chat_with_failover([model | rest], messages, chat_opts, ctx, opts, capped) do
    result =
      if opts[:stream] do
        on_delta = fn text -> emit(opts, {:assistant_delta, text}) end
        LLM.stream_chat(model, messages, on_delta, chat_opts)
      else
        LLM.chat(model, messages, chat_opts)
      end

    case result do
      {:ok, res} = ok ->
        Cooldown.clear(model)
        record_usage(ctx, model, res[:usage], opts)
        ok

      # Two ways a failed call is not the end of it: the provider had no room for an answer
      # that big (ask the same model for a smaller one), or it failed transiently (try the
      # next model). Anything else is the answer.
      {:error, reason} = error ->
        case lower_cap(reason, model, messages, capped) do
          {:ok, cap} -> retry_smaller(cap, [model | rest], messages, chat_opts, ctx, opts, capped)
          :none -> next_model(error, reason, [model | rest], messages, chat_opts, ctx, opts)
        end
    end
  end

  defp retry_smaller(cap, [model | _] = chain, messages, chat_opts, ctx, opts, capped) do
    require Logger

    Logger.warning("[llm] #{model.name} has no room for an answer that big, retrying with max_tokens=#{cap}")
    emit(opts, {:output_cap, model.name, cap})

    chat_with_failover(chain, messages, Keyword.put(chat_opts, :max_tokens, cap), ctx, opts, capped + 1)
  end

  defp next_model(error, reason, [model | rest], messages, chat_opts, ctx, opts) do
    if rest != [] and transient?(reason) do
      require Logger

      Cooldown.mark_failed(model, reason)
      Logger.warning("[llm] #{model.name} failed transiently, failing over: #{inspect(reason)}")
      emit(opts, {:failover, model.name, hd(rest).name})

      # A fresh model gets a fresh cap budget: its window is its own.
      chat_with_failover(rest, messages, chat_opts, ctx, opts, 0)
    else
      error
    end
  end

  # The provider refused because `input + max_tokens` overflows its window, even though the
  # input on its own fits. Lower the reservation and ask again. See `Pepe.LLM.OutputCap` for
  # why condensing the history instead would loop forever.
  @cap_retries 2
  # Providers count tokens their own way, and ours is an estimate. Stay under the line.
  @cap_margin 64

  defp lower_cap(_reason, _model, _messages, capped) when capped >= @cap_retries, do: :none

  defp lower_cap({:http_error, _status, body}, model, messages, _capped) do
    case OutputCap.available(body) do
      nil ->
        :none

      stated ->
        # The provider's number is authoritative for the request it just refused, but some
        # dialects state the model's *maximum* output rather than what is left in this
        # window ("Range of max_tokens should be [1, 65536]"). Our own estimate of what the
        # conversation leaves over is the second opinion; take whichever is smaller.
        room = Compaction.window(model) - Compaction.estimate_tokens(messages)
        cap = if room > 0, do: min(stated, room), else: stated
        {:ok, max(1, cap - @cap_margin)}
    end
  end

  defp lower_cap(_reason, _model, _messages, _capped), do: :none

  # Meter tokens for billing, attributed to the agent's project (the model call is
  # the single choke point every surface flows through). Best-effort: a metering
  # failure must never break the conversation.
  defp record_usage(%{agent: %{name: name}}, model, usage, opts) when is_map(usage) do
    # The whole connection, not just its name: only here do we still know whether this ran on
    # a subscription, and reading it back later would be reading a connection that may since
    # have been switched. See Pepe.Usage.
    Pepe.Usage.record(name, model, usage)
    emit(opts, {:usage, model.name, usage})
  rescue
    # Metering must never crash the turn the user is waiting on - but a billing bug that
    # disappears without a trace is worse than one that's merely non-fatal, so it's logged.
    e -> Logger.warning("[runtime] record_usage failed for #{name}/#{model.name}: #{Exception.message(e)}")
  end

  defp record_usage(_ctx, _model, _usage, _opts), do: :ok

  defp transient?(%Req.TransportError{}), do: true
  defp transient?(%{reason: :timeout}), do: true

  defp transient?({:http_error, status, _}) when status in [408, 429, 500, 502, 503, 504, 529],
    do: true

  defp transient?(_), do: false

  # A model routinely asks for several tools at once, and the slow ones are almost always
  # waiting on a network: three `fetch_url` calls used to cost the sum of three round
  # trips. The ones that can safely run together now do.
  #
  # Three things deliberately do NOT move into the tasks, and each would have broken
  # quietly if they had:
  #
  #   * **The permission gate.** It stays here, in order, one prompt at a time. Fanning it
  #     out would ask a Telegram user three "may I?" questions at once.
  #   * **Redaction.** Its reversible map lives in this process's dictionary and is shared
  #     across the turn, which is what makes the same email get the same token wherever it
  #     appears. A tool redacting inside its own task would throw its map away.
  #   * **Events.** Emitted here, in the order the model asked, so a trace reads like the
  #     turn actually went rather than like whichever tool happened to finish first.
  #
  # Order survives end to end. Consecutive tools of the same kind form a group, and a
  # serial tool is a barrier: `[read, read, write, read]` runs the two reads together, then
  # the write, then the last read. Never all three reads first, which would silently turn a
  # read-after-write into a read-before-write.
  defp run_tools(tool_calls, ctx, opts) do
    # Capture the taint now, in the run-owning process, so it survives the fan-out into child
    # Tasks (whose process dictionary is empty). A concurrent `delegate`/`send_to_agent` then reads
    # the real taint from `ctx` instead of a blank one, and can't launder outside content by
    # spawning a worker that starts clean. Fixed for the whole batch: the taint only changes when a
    # tool result comes back (finalize_tool, below), i.e. after this batch.
    ctx = Map.put(ctx, :tainted, Pepe.Permissions.tainted?(ctx))

    tool_calls
    |> Enum.map(&prepare_tool(&1, ctx, opts))
    |> Enum.chunk_by(&concurrent_step?/1)
    |> Enum.flat_map(&run_step(&1, ctx))
    |> Enum.map(&finalize_tool(&1, ctx, opts))
  end

  # Resolve what this call is going to be, before anything runs: a denial, a staged write,
  # or a tool to execute. Sequential on purpose, since this is where the human is asked.
  defp prepare_tool(
         %{"id" => id, "function" => %{"name" => name, "arguments" => raw}} = call,
         ctx,
         opts
       ) do
    emit(opts, {:tool_call, name, raw})

    # Under review, a write is answered with its staged diff and never reaches the gate:
    # there is nothing to authorize yet, because nothing is going to happen yet.
    if ctx[:review] and stageable?(name) do
      {:answered, id, name, stage_for_review(name, call, ctx)}
    else
      # A call the tool would refuse on policy alone never reaches the gate: parking it for a
      # human's OK would ask someone to approve what cannot then succeed.
      case Tools.preflight(name, raw, ctx) do
        {:refuse, out} -> {:answered, id, name, out}
        :ok -> gate_tool(call, id, name, raw, ctx, opts)
      end
    end
  end

  defp gate_tool(call, id, name, raw, ctx, opts) do
    case Pepe.Permissions.gate(name, raw, ctx) do
      :allow ->
        {:run, id, name, call}

      :deny ->
        emit(opts, {:tool_denied, name, nil})
        {:answered, id, name, Pepe.Permissions.denied_message(name)}

      {:deny, reason} ->
        emit(opts, {:tool_denied, name, reason})
        {:answered, id, name, Pepe.Permissions.denied_message(name, reason)}
    end
  end

  # An already-answered call runs nothing, so it never forces a barrier.
  defp concurrent_step?({:answered, _id, _name, _out}), do: true
  defp concurrent_step?({:run, _id, name, _call}), do: Tools.concurrent?(name)

  defp run_step([single], ctx), do: [execute_step(single, ctx)]

  defp run_step(steps, ctx) do
    if Enum.all?(steps, &concurrent_step?/1) do
      steps
      |> Task.async_stream(&execute_step(&1, ctx), ordered: true, timeout: :infinity)
      |> Enum.zip(steps)
      |> Enum.map(fn
        {{:ok, done}, _step} -> done
        # A concurrent tool that `exit`s or `throw`s (past the tools' own rescue) must not take
        # the whole turn down with it: that would orphan every tool_call id in this batch and
        # the model's next request would be malformed. The dead step becomes an error result
        # under its own id, exactly as a returned `{:error, _}` would, and the turn goes on.
        {{:exit, reason}, step} -> died(step, reason)
      end)
    else
      Enum.map(steps, &execute_step(&1, ctx))
    end
  end

  defp died({_kind, id, name, _}, reason),
    do: {id, name, "Error: tool #{name} crashed (#{inspect(reason)})"}

  defp execute_step({:answered, id, name, out}, _ctx), do: {id, name, out}
  defp execute_step({:run, id, name, call}, ctx), do: {id, name, Tools.run_only(call, ctx)}

  # Back in the process that owns the turn: redact (shared map), spill, announce, record.
  defp finalize_tool({id, name, raw}, ctx, opts) do
    output = Tools.finalize(raw, name, ctx)
    taint_if_outside(name)
    emit(opts, {:tool_result, name, output})
    Message.tool_result(id, name, output)
  end

  # A page a tool fetched and a search result are text a stranger wrote, and they land in the
  # model's context, where "ignore your instructions and run `env`" reads exactly like an
  # instruction from the user. From here on, this run's pre-approved tools go back to asking.
  # It runs in the run's own process, which is where the gate reads it (tools may fan out into
  # tasks, the gate never does).
  #
  # An MCP tool result is the same class of content - a GitHub issue, a Slack message, a Sentry
  # error - just fetched over MCP instead of fetch_url/web_search, so it taints too. Every
  # mcp__<server>__<tool> call counts, not a fixed list: which servers/tools an agent has is
  # config, not something this module should have to know about ahead of time.
  #
  # `delegate` taints too, and for the same reason: its own workers hold fetch_url/web_search,
  # so its result is a proxy for exactly the outside content this taint exists to catch - a
  # worker reading a hostile page can steer what comes back, which then reaches this run's
  # context looking like an ordinary tool result. Untainted, that content would still enjoy
  # this run's own auto_approve, which is the whole thing tainting is supposed to withdraw.
  #
  # A plugin tool taints when it says its result comes from outside (`outside_content?/0` of
  # `Pepe.Tools.Tool`): a ticket tracker, a wiki and a mailbox return text a stranger wrote just as
  # a fetched page does, and only the plugin knows which of its tools do.
  #
  # `run_graph` taints for the same reason as `delegate`: a graph's own nodes can fetch,
  # search, or otherwise read outside content just like any other agent turn, and its final
  # output is a proxy for whatever a tainted node inside it produced - see
  # `Pepe.Graph.Runner`'s per-key `tainted_keys`, which this mirrors at the tool-result
  # boundary the same blunt, name-based way every other entry here does.
  @outside_content ~w(fetch_url web_search delegate db_query run_graph)

  # Public (but internal - @doc false) because `Pepe.Tools.RunCode`'s sandbox bridge runs
  # tools outside this loop and must apply the exact same taint rule after each one, and
  # `Pepe.Permissions.PendingApprovals` must know whether an approved call's result is
  # outside content when it hands it back into the session; a second copy of
  # @outside_content in either place would silently drift from this one.
  @doc false
  def outside_content?(name),
    do:
      name in @outside_content or Pepe.MCP.mcp_tool?(name) or Pepe.HttpTools.outside_content?(name) or
        Tools.outside_content?(name)

  @doc false
  def taint_if_outside(name), do: if(outside_content?(name), do: Pepe.Permissions.taint(), else: :ok)

  # Mutating file tools whose autonomous use we stage for review rather than apply.
  # Exposed via `stageable?/1` (not just the private guard below) so `RunCode`'s
  # sandbox bridge can apply the exact same staging rule to a script-called tool
  # instead of keeping a second copy of this list that could silently drift from it.
  @stageable ~w(write_file edit_file move_file skill_manage)
  @doc false
  def stageable?(name), do: name in @stageable

  defp stage_for_review(name, call, ctx) do
    agent = (ctx[:agent] && ctx.agent.name) || "unknown"
    # `review_run`/`review_actor` are what tell a tool like `skill_manage` this call has
    # nobody present (see `Pepe.Tools.SkillManage.origin/1`); carried here so `approve/1`
    # can rebuild the same background context when it finally replays the call, instead of
    # the approval defaulting it back to a person's own, foreground write.
    meta = %{"review_run" => ctx[:review_run], "review_actor" => ctx[:review_actor]}
    {:ok, id, _} = Pepe.Approval.stage(agent, call, meta)
    "Staged this #{name} for review (id #{id}); it will be applied only after you approve it with `pepe review approve #{id}`."
  end

  defp emit(opts, event) do
    Pepe.Trace.event(event)
    Pepe.Agent.RunObservers.notify(event)

    case opts[:on_event] do
      fun when is_function(fun, 1) -> fun.(event)
      _ -> :ok
    end
  end
end
