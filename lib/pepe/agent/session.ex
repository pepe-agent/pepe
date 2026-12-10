defmodule Pepe.Agent.Session do
  @moduledoc """
  A live conversation. One GenServer per session key (e.g. `"telegram:12345"` or
  a WebSocket connection id), holding the running message history and the bound
  agent. Concurrency, isolation and crash recovery come for free from OTP.
  """

  # Temporary: a session is never auto-restarted by the supervisor. A crashed
  # conversation just ends (the next message recreates it via `ensure`, reloading any
  # persisted history), and TTL eviction can stop the process without a restart loop.
  # Persisted sessions are re-spawned explicitly on boot by `SessionSupervisor.restore`.
  use GenServer, restart: :temporary

  alias Pepe.Agent.CommitmentExtract
  alias Pepe.Agent.Runtime
  alias Pepe.Agent.Session.AfterTurn
  alias Pepe.Agent.SessionTitles
  alias Pepe.Agent.Workspace
  alias Pepe.Checkpoints
  alias Pepe.Config
  alias Pepe.Decide
  alias Pepe.LLM.Message

  # Sources that are the owner/operator using their own runtime, not a customer
  # messaging it - never counted or blocked by Pepe.Config.project_message_limit/1.
  # Everything else (telegram, a webhook provider, widget:...) counts by default,
  # so a newly added channel is covered without having to list it here.
  #
  # `acp` belongs with `tui` for the same reason it is here at all: it is a person at
  # their own keyboard, in their own editor, driving their own agent (see Pepe.ACP) -
  # not somebody being served by it.
  @internal_sources ~w(tui web api acp)

  ###
  ### client API
  ###

  def start_link(opts) do
    key = Keyword.fetch!(opts, :key)
    GenServer.start_link(__MODULE__, opts, name: via(key))
  end

  defp via(key), do: {:via, Registry, {Pepe.Agent.Registry, key}}

  @doc "Send a user message; runs the loop and returns `{:ok, reply}`."
  def chat(key, text, opts \\ []) do
    GenServer.call(via(key), {:chat, text, opts}, :infinity)
  end

  @doc """
  `chat/3` without the wait: the message is in the session's mailbox when this returns, and
  the reply comes back later as an ordinary response message that the caller matches with
  `:gen_server.check_response/3` against the request collection it passed in (`label` rides
  along, so the caller can tell which message a reply belongs to). The collection API is
  Erlang's: Elixir's `GenServer` only wraps the single-request form.

  The point is order. Two callers of `chat/3` reach the session in whatever order their own
  processes happen to run, which is not the order their messages were *received* in; a
  single process that calls this for each message in turn puts them in the session's queue
  in exactly that turn, and is still free to do something else while a turn runs.
  """
  @spec send_chat(term(), String.t(), keyword(), term(), :gen_server.request_id_collection()) ::
          :gen_server.request_id_collection()
  def send_chat(key, text, opts, label, collection) do
    :gen_server.send_request(via(key), {:chat, text, opts}, label, collection)
  end

  @doc "Reset the conversation history (keeps the system prompt)."
  def reset(key), do: GenServer.call(via(key), :reset)

  @doc """
  Ask the session to clear its context **after the current turn** - how an agent
  ends its own conversation (the `end_session` tool). The in-flight reply is still
  delivered; the next message starts fresh.
  """
  def end_session(key), do: GenServer.cast(via(key), :end_session)

  @doc "Return the current message history."
  def history(key), do: GenServer.call(via(key), :history)

  @doc "Switch the bound agent."
  def set_agent(key, agent_name), do: GenServer.call(via(key), {:set_agent, agent_name})

  @doc """
  Ask the session to switch its bound agent **after the current turn**: how an agent
  hands its own conversation to another agent (the `switch_agent` tool), triggered by
  a plain request in chat rather than the human typing `/agent NAME`. Like
  `end_session/1`, the in-flight reply still goes out under the agent that's already
  answering; the next message is the first one the new agent sees, with a fresh
  context (same as `set_agent/2`'s own immediate-switch behavior).
  """
  def switch_agent(key, agent_name, opts \\ []),
    do: GenServer.cast(via(key), {:switch_agent, agent_name, opts[:forward] == true})

  @doc """
  Hand the conversation back to the agent this session started under (the channel's own
  agent, the one `/new` returns to), after the current turn - the `hand_back` tool's half
  of `topic_reroute`. `forward?` also re-sends the message that is being answered right now
  to that agent, as the same caller's next turn, instead of answering it here (see
  `forward_turn/2`).
  """
  def hand_back(key, forward?), do: GenServer.cast(via(key), {:hand_back, forward?})

  @doc """
  Remember the message being answered right now as the one a later "yes" should send on:
  how `hand_back` works on a surface with no buttons (a webhook), where the question is asked
  in plain text and the user's answer arrives as a new message ("yes"), not the request
  itself. `hand_back(key, :remembered)` then forwards this stored message instead of the yes.
  """
  def remember_handback(key), do: GenServer.cast(via(key), :remember_handback)

  @doc """
  Override the model connection for this session only - the agent's own config on
  disk is never touched. `model_name` is a connection name (as stored on
  `Pepe.Config.Agent.model`); pass `nil` to clear the override and fall back to the
  agent's own model. Deliberately in-memory only (lost on process restart) - a
  "just for now" experiment, not a durable setting.
  """
  def set_model(key, model_name), do: GenServer.call(via(key), {:set_model, model_name})

  # Internal-only variant used by the triage downgrade - see the handle_call clause.
  defp set_model_if_unset(key, model_name), do: GenServer.call(via(key), {:set_model_if_unset, model_name})

  @doc """
  Whether this session currently waives its surface's normal "must be addressed"
  gate (e.g. Telegram's @mention-in-groups requirement - see `mention_optional?/1`
  and Gateways.Telegram's `/mention` command). Lives on the session, not the bot, so
  toggling it in one group chat never affects any other; `reset/1` clears it back to
  the default (required), the same way a fresh conversation forgets everything else
  turn-scoped.
  """
  @spec mention_optional?(term()) :: boolean()
  def mention_optional?(key), do: mention_setting(key) == true

  @doc """
  The raw setting behind `mention_optional?/1`: `true` (waived), `false` (a mention is required,
  explicitly) or `nil` (nothing said, so whatever the surface's own default says). A webhook
  channel needs the difference: an explicit `/mention on` has to beat a channel that was set to
  answer without one for good, while `nil` lets that setting show through.
  """
  @spec mention_setting(term()) :: boolean() | nil
  def mention_setting(key), do: GenServer.call(via(key), :mention_setting)

  @doc "Set this session's mention waiver: `true`, `false`, or `nil` to say nothing (see `mention_setting/1`)."
  @spec set_mention_optional(term(), boolean() | nil) :: :ok
  def set_mention_optional(key, waived?), do: GenServer.call(via(key), {:set_mention_optional, waived?})

  @doc "Drop the last user turn (and its responses) from the history."
  @spec undo(term()) :: :ok | {:error, :busy}
  def undo(key), do: GenServer.call(via(key), :undo)

  @doc """
  Rewind the conversation by `count` turns: the last `count` user messages and
  everything that came after each of them (the agent's answers, its tool calls and
  their results) are dropped, and the conversation carries on from there. The
  history-level counterpart of `undo/1` (which is exactly `rewind(key, 1)`) for
  when an agent went down a bad path several exchanges ago and the person wants to
  try again from before it, without losing the conversation to `reset/1`.

  Returns `{:ok, dropped}` with the number of turns actually removed, which is
  `count` unless the conversation was shorter - asking to go back further than the
  history reaches rewinds everything it has and reports the smaller number, rather
  than refusing and leaving the person to guess the right value. `{:ok, 0}` means
  there was nothing to rewind. `{:error, :busy}` while a turn is in flight.

  ## Why turns, and not a message id

  The unit is "the last N turns", not "back to message #7". Every surface this runs
  on is plain text with no UI (a Telegram chat, the CLI REPL), so a message id would
  have to be printed on every single reply, on every channel, to be usable at all -
  a permanent cost on every conversation to serve a rare command. Counting back the
  turns a person can see in their own scrollback needs nothing printed anywhere, and
  "go back two questions" is how someone actually describes it.

  ## Why it is irreversible

  A rewound turn is gone: no undo stack, no redo. Keeping one would mean a second
  copy of the history per live session, plus invalidation rules for every other thing
  that rewrites `messages` (compaction, `/new`, an agent switch, a fork seed) - a lot
  of machinery guarding a command whose whole point is "that path was wrong, drop it".
  Branching without losing the original is what `fork/2` is for, and the full
  transcript still lives in `Pepe.Trace` either way.

  ## What it does to a compaction summary

  A history condensed by `/compact` carries the summary as a `<system-reminder>`
  message near the head. It is deliberately not counted as a turn and never
  dropped: it stands in for turns compaction *already* discarded, which no rewind
  can bring back, so removing it would only lose context without undoing anything.
  What the rewind does drop can therefore never be described by it - the summary
  covers strictly older conversation than the tail being cut.

  The cross-turn micro-compaction cache (`Pepe.Agent.MicroCompaction`) is cleared
  instead. Its running summary is folded from the oldest exchanges of a message
  list that just changed length, and its `covered` counter is an index into that
  list, so after a rewind it can both mis-index and describe turns that no longer
  exist. Dropping it is safe by that module's own design (the next turn simply
  folds again from scratch) and is what `/compact` already does for the same reason.
  """
  @spec rewind(term(), pos_integer()) :: {:ok, non_neg_integer()} | {:error, :busy}
  def rewind(key, count \\ 1), do: GenServer.call(via(key), {:rewind, count})

  @doc """
  Read the argument of a `/rewind` command: `{:ok, count}`, or `:error` for anything
  that isn't a whole number of turns (`0`, `-2`, `"two"`, trailing junk). A bare
  `/rewind` with no argument means one turn, so the shortest form still does the
  obvious thing. Lives here, next to `rewind/2`, so every surface that offers the
  command agrees on what a valid count is instead of each inventing its own parse.
  """
  @spec parse_rewind_count(String.t()) :: {:ok, pos_integer()} | :error
  def parse_rewind_count(args) do
    case String.trim(to_string(args)) do
      "" ->
        {:ok, 1}

      trimmed ->
        case Integer.parse(trimmed) do
          {count, ""} when count > 0 -> {:ok, count}
          _ -> :error
        end
    end
  end

  @doc """
  The newest `limit` person turns of the conversation, newest first, for a `/rewind` listing:
  `%{n:, preview:, files:}` (`n` is what to pass to `rewind_to/4`; `files` is how many files
  that turn changed and can still be put back, `0` for none, `nil` when nothing is known
  about it).
  """
  @spec turns(term(), pos_integer()) :: [map()]
  def turns(key, limit \\ 10), do: GenServer.call(via(key), {:turns, limit})

  @doc """
  `rewind/2` that can also put files back. `mode` is what to undo:

    * `:both` (the default) - the conversation and the files those turns changed, as if they
      had never happened;
    * `:chat` - the conversation only, exactly `rewind/2`; the files stay as they are;
    * `:files` - the files only; the conversation stays, and a note is added to it so the
      agent knows they were put back.

  Options: `:roots`, extra directories a file may be restored into (an editor's working
  directory). Returns `{:ok, %{dropped:, files:, kept:}}`: how many turns left the conversation,
  the `Pepe.Checkpoints.Restore` report (with `:unreached` and `:expired` counts) or `nil` when
  files were not asked for, and, for `:chat`, how many files a full rewind would have put back
  (`kept`). `{:error, :busy}` while a turn is in flight.

  Files are put back per file and only when nothing else touched them since; everything it
  skipped or could not cover is in the report, never silently ignored. See `Pepe.Checkpoints`.
  """
  @spec rewind_to(term(), pos_integer(), :both | :chat | :files, keyword()) ::
          {:ok, %{dropped: non_neg_integer(), files: map() | nil, kept: non_neg_integer() | nil, roots: [Path.t()]}}
          | {:error, :busy}
  def rewind_to(key, count, mode \\ :both, opts \\ []),
    do: GenServer.call(via(key), {:rewind_to, count, mode, opts}, 30_000)

  @doc """
  Take back the last person turn so it can be asked again: drops it like `rewind/2` and
  returns its text for the caller to send as a new message. `mode` `:both` also puts back the
  files that turn changed, so the retry starts from the same files it did.

  The result also carries `:untrusted` and `:sender_tag`, the trust context the original
  turn was given (see the `:untrusted` opt on `chat/3`) - the caller must pass both back
  into its resubmission so a retried turn keeps the same authority the original had,
  rather than silently defaulting to trusted.

  `{:error, :nothing}` when there is no turn to retry, `{:error, :not_text}` when the turn
  carried attachments (it cannot be replayed exactly), `{:error, :busy}` mid-turn.
  """
  @spec retry(term(), :chat | :both, keyword()) ::
          {:ok, %{text: String.t(), files: map() | nil, roots: [Path.t()], untrusted: boolean(), sender_tag: term()}}
          | {:error, :nothing | :not_text | :busy}
  def retry(key, mode \\ :chat, opts \\ []), do: GenServer.call(via(key), {:retry, mode, opts}, 30_000)

  @doc "Cancel the in-flight run for this session, if any."
  @spec stop(term()) :: :ok | {:error, :not_running}
  def stop(key), do: GenServer.call(via(key), :stop)

  @doc """
  Fold `text` into the turn already running (the `/inline` command): it's picked up as
  a user message before the next model call of that same turn, instead of waiting in
  the queue. Returns `{:error, :not_running}` when nothing is in flight (send it as a
  normal `chat/3` message instead).
  """
  @spec inline(term(), String.t()) :: :ok | {:error, :not_running}
  def inline(key, text), do: GenServer.call(via(key), {:inline, text})

  @doc """
  Fork this session into `new_key`: the new session starts with a copy of this
  conversation's history (plus this session's model override and PII map) and then
  evolves independently - the original is left untouched. Branching a conversation
  to explore a different direction without losing where you were. Used by the
  dashboard `/fork`. Returns `{:ok, new_key}` or `{:error, reason}`.
  """
  @spec fork(term(), term()) :: {:ok, term()} | {:error, term()}
  def fork(key, new_key), do: GenServer.call(via(key), {:fork, new_key})

  # Replace a session's history (and overrides) with a snapshot - the seeding half of
  # fork/2, called on the freshly-spawned branch. Internal.
  @doc false
  def seed(key, snapshot), do: GenServer.call(via(key), {:seed, snapshot})

  @doc """
  Resume a turn that was cut off mid-run by a process restart (a `pending` marker
  survived to this session's init - see `Pepe.Agent.SessionPersistence`). Runs an
  internal, invisible prompt referencing the interrupted message and returns
  whatever the agent replies; like `heartbeat/1`, only the reply joins the visible
  history, not the internal prompt. Returns `{:ok, text}`, `:nothing_pending` (the
  session ended cleanly, nothing to resume), or `{:error, reason}`.
  """
  @spec resume(term()) :: {:ok, String.t()} | :nothing_pending | {:error, term()}
  def resume(key), do: GenServer.call(via(key), :resume, 120_000)

  @doc "Run the memory/skill review now over this session (the `/learn` trigger)."
  @spec learn(term(), (term() -> any()) | nil) :: :ok | {:error, :no_agent | :not_allowed}
  def learn(key, on_done \\ nil), do: GenServer.call(via(key), {:learn, on_done})

  @doc """
  Run one heartbeat pulse on this session's live context - the agent decides, on its
  own, whether anything is worth proactively saying. Returns `{:ok, text}` when it
  wants to speak, `:silent` when it chose not to, or `{:error, reason}`
  (`:busy` when a normal turn is already running - the pulse is simply skipped).
  """
  @spec heartbeat(term()) :: {:ok, String.t()} | :silent | {:error, term()}
  def heartbeat(key), do: GenServer.call(via(key), :heartbeat, 120_000)

  @doc "Return `%{agent:, model:, turns:, running:}` for the session."
  def status(key), do: GenServer.call(via(key), :status)

  @doc "Return the configured model connection name currently used by the session."
  @spec model_name(term()) :: String.t() | nil
  def model_name(key), do: GenServer.call(via(key), :model_name)

  @doc "Summarize older turns into one message to free up context."
  @spec compact(term()) :: {:ok, String.t()} | {:error, term()}
  def compact(key), do: GenServer.call(via(key), :compact, :infinity)

  @doc """
  Answer a one-off **side question** against the live context without recording it.

  The question and the reply are run on top of the current history but are *not*
  stored, so they never influence future turns - this powers the Telegram `/btw`
  (a.k.a. `/side`) command. Returns `{:ok, reply}` or `{:error, reason}`.
  """
  @spec aside(term(), String.t(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def aside(key, text, opts \\ []), do: GenServer.call(via(key), {:aside, text, opts}, :infinity)

  ###
  ### server
  ###

  alias Pepe.Agent.SessionPersistence

  # An anonymous widget visitor's tab left open doesn't need to hold a live session
  # (or accumulate on disk) forever - see the moduledoc note on `init/1`'s merge.
  @widget_idle_ttl_ms 30 * 60_000

  @doc false
  @spec default_ephemeral?(String.t()) :: boolean()
  def default_ephemeral?(key), do: String.starts_with?(key, "widget:")

  @doc false
  @spec default_ttl_ms(String.t()) :: pos_integer() | nil
  def default_ttl_ms(key), do: if(default_ephemeral?(key), do: @widget_idle_ttl_ms, else: nil)

  @impl true
  def init(opts) do
    key = Keyword.fetch!(opts, :key)
    default_agent = Keyword.get(opts, :agent_name) || Config.default_agent_name()

    state =
      case persist?(Keyword.get(opts, :persist, false)) && SessionPersistence.load(key) do
        {:ok, name, messages, pii_map, pending} ->
          # A crash mid-tool-call can persist an assistant turn whose tool calls were
          # never answered; replaying it as-is makes the model loop. Repair it first.
          messages = Pepe.LLM.Message.sanitize_replay(messages)

          %{
            key: key,
            agent_name: name || default_agent,
            default_agent_name: default_agent,
            messages: messages,
            running: nil,
            pending_resume: pending,
            pii_map: pii_map
          }

        _ ->
          %{
            key: key,
            agent_name: default_agent,
            default_agent_name: default_agent,
            messages: init_messages(default_agent, key),
            running: nil,
            idle_ref: nil,
            pending_resume: nil
          }
      end

    # `learn_allowed` gates the memory/skill review for THIS conversation. The
    # surface sets it per turn (Telegram computes it from the bot's `trainers`
    # allowlist + the sender), so a client's chat never becomes memory. Defaults to
    # true (an owner console/API conversation learns unless told otherwise).
    #
    # `ttl_ms` evicts the session after that much inactivity (nil = never, the
    # default). `ephemeral` skips persistence and clears on eviction - used by
    # customer-facing channels so support conversations don't accumulate. Falls back
    # to a key-derived default (see `default_ephemeral?/1`), not just `false`: a
    # session is a Registry-wide singleton keyed by `key` - "the already-running
    # session keeps the options it was created with" (see SessionSupervisor.ensure/3)
    # means whichever caller reaches `ensure/3` FIRST for a given key wins, and not
    # every caller passes ephemeral/ttl_ms explicitly (e.g. the dashboard's own
    # session viewer just wants to look at whatever's there). Deriving the default
    # from the key itself makes the policy the key's own property, not a race.
    state =
      state
      |> Map.put_new(:idle_ref, nil)
      |> Map.put_new(:learn_allowed, true)
      |> Map.put_new(:agent_switch_locked, false)
      |> Map.put_new(:model_override, nil)
      |> Map.put_new(:mention_optional, nil)
      # Messages sent while a turn is running wait here (FIFO) and run right after it,
      # instead of being rejected - each carries its caller's `from` so the reply lands
      # with whoever sent it. See handle_call({:chat...}) below.
      |> Map.put_new(:queue, [])
      # A message that arrives mid-turn and is being classified fold-vs-queue (see
      # `midrun_fold` on Pepe.Config.Agent). At most one in flight at a time - a message
      # arriving while this is set just queues directly, no second classification race.
      |> Map.put_new(:classifying, nil)
      # Reversible redaction map (pseudonym -> real) accumulated by inbound hooks and applied to
      # outbound replies. `put_new`, not a fixed value in the merge below: a restored session brings
      # its own map in from disk (see the load branch above), and clobbering it to [] here would
      # reintroduce the "user sees PERSON_1 after restart" bug. A fresh session has none, so [].
      |> Map.put_new(:pii_map, [])
      # The trust context (`:untrusted`, `:sender_tag`) the most recently STARTED turn
      # was given - not persisted across a restart, only kept for as long as this
      # process runs. `/retry` reads it back so a retried turn is resubmitted with the
      # same authority the original had, instead of quietly defaulting to trusted (see
      # `handle_call({:retry, ...})`).
      |> Map.put_new(:last_turn_meta, nil)
      |> Map.merge(%{
        ttl_ms: Keyword.get(opts, :ttl_ms, default_ttl_ms(key)),
        ephemeral: Keyword.get(opts, :ephemeral, default_ephemeral?(key)),
        persist: Keyword.get(opts, :persist, false),
        after_turn: AfterTurn.new(),
        ttl_ref: nil
      })

    {:ok, arm_ttl(state)}
  end

  # Sessions are only persisted in long-running surfaces (serve/gateway), so local
  # `run`/`tui` and tests don't write files. The :env check is a hard backstop on
  # top of :persist_sessions - a test that inadvertently ends up with that flag
  # true (a stray `with_app(serve: true, ...)` call, a race on the shared
  # Application env between concurrent test files, ...) must never be able to
  # write into a real ~/.pepe.
  #
  # A session can also opt in on its own (`persist: true` to `SessionSupervisor.ensure/3`):
  # a surface that owns a whole family of sessions but is not itself a long-running
  # server (the ACP editor adapter) needs its conversations on disk without switching on
  # the global flag, which would also start the schedulers and re-spawn every other
  # surface's sessions in that process. The caller decides; the :env backstop above
  # guards only the global flag, the accident it was written for.
  defp persist?(explicit?),
    do: explicit? == true or (Application.get_env(:pepe, :env) != :test and Application.get_env(:pepe, :persist_sessions, false))

  defp persist(state) do
    if persist?(Map.get(state, :persist, false)) and not Map.get(state, :ephemeral, false),
      do: SessionPersistence.save(state.key, state.agent_name, state.messages, Map.get(state, :pii_map, []))

    state
  end

  # What agent (and history) the session carries into its NEXT turn, once this one has
  # actually landed in `state.messages` (see the `handle_info({:run_done, ...})` clause
  # below). Priority: a pending agent switch (`switch_agent/2`, deferred while this turn
  # was running) beats a pending reset (`end_session`) beats the normal history carry-
  # over: a switch already starts fresh under the new agent, so there's nothing left to
  # additionally reset. Re-checks the target still exists at apply time (the window
  # between the tool call and the turn finishing is small, but not zero) and falls back
  # to staying on the agent that just answered if it's gone in the meantime, rather than
  # binding the conversation to a ghost.
  defp resolve_post_turn_agent(decision, state, agent_name, all_messages, entries) do
    case decision do
      {:switch, target, _forward} -> {target, init_messages(target, state.key), []}
      :reset -> {agent_name, init_messages(agent_name, state.key), []}
      :carry -> {agent_name, cap_retained_tool_results(all_messages), state.pii_map ++ entries}
    end
  end

  # Mark a turn as in flight right before running it, so a crash mid-turn leaves a
  # durable trace `Pepe.Agent.SessionSupervisor.restore/0` can pick up on the next
  # boot. Same persist?/ephemeral guard as `persist/1`.
  defp mark_pending(state, text) do
    if persist?(Map.get(state, :persist, false)) and not Map.get(state, :ephemeral, false),
      do: SessionPersistence.mark_pending(state.key, text)
  end

  # A run ended without going through the normal `persist/1` path (stopped, crashed,
  # or errored) - clear the pending marker on disk too, so it isn't mistaken for an
  # interrupted turn on the next boot.
  defp clear_pending(state) do
    if persist?(Map.get(state, :persist, false)) and not Map.get(state, :ephemeral, false),
      do: SessionPersistence.clear_pending(state.key)

    %{state | pending_resume: nil, after_turn: AfterTurn.clear(state.after_turn)}
  end

  defp resume_prompt(pending_text) do
    """
    [Automatic recovery - the user does not see this note, only your reply if you send one.]

    The conversation was interrupted by a server restart before you could respond to the user's last message:

    "#{pending_text}"

    You may have already taken some action for it before being cut off. If you're unsure whether something \
    risky was already done (a message sent, a file changed, an email sent), check before repeating it rather \
    than assuming a clean slate. Pick up naturally from here and reply to the user now.
    """
  end

  # Seed a session with the system prompt built from the agent's CURRENT config/soul.
  # Called at session start and on /new (reset), so a fresh session always picks up
  # the latest persona/config - a live session keeps its prompt stable until then.
  defp init_messages(agent_name, key) do
    case agent_name && Config.get_agent(agent_name) do
      nil -> []
      agent -> [Message.system(Workspace.system_prompt(agent, key: key))]
    end
  end

  # Two agent references identify the same agent when they resolve to the same stored id. Compared
  # by id, not raw string: the canonical handle written after a turn ("default/eng") must still match
  # the raw string a binding stored ("eng"), and a rename can't split them (ids are rename-stable).
  defp same_agent?(a, b) do
    if a == b do
      true
    else
      case {resolved_agent_id(a), resolved_agent_id(b)} do
        {id, id} when is_binary(id) -> true
        _ -> false
      end
    end
  end

  defp resolved_agent_id(ref) do
    case Config.get_agent(ref) do
      %{id: id} -> id
      _ -> nil
    end
  end

  # Cap tool RESULTS before they enter the *retained* history. The turn that ran a tool already
  # saw its full output and answered from it; but keeping a 20KB file read or a noisy command whole
  # in history means a later short follow-up ("which are they?") gets drowned by stale tool bulk,
  # and the model binds the ambiguous question to the biggest recent blob (the schema doc, the
  # credentials) instead of the one-line answer. So a retained tool result keeps a head + tail and
  # elides the middle; if a later turn needs the rest, the agent re-runs or re-reads. This only
  # shapes what *future* turns re-read - the turn that produced the output was untouched.
  @retained_tool_head 4_000
  @retained_tool_tail 1_000
  @retained_tool_cap @retained_tool_head + @retained_tool_tail + 500

  @doc false
  def cap_retained_tool_results(messages) do
    Enum.map(messages, fn
      %{"role" => "tool", "content" => content} = msg
      when is_binary(content) and byte_size(content) > @retained_tool_cap ->
        Map.put(msg, "content", elide_middle(content))

      msg ->
        msg
    end)
  end

  defp elide_middle(content) do
    head = String.slice(content, 0, @retained_tool_head)
    tail = String.slice(content, -@retained_tool_tail, @retained_tool_tail)

    head <>
      "\n\n[... #{byte_size(content)} bytes; middle elided from history to keep the conversation " <>
      "readable. Re-run or re-read the source if you need the omitted part.]\n\n" <> tail
  end

  # One run at a time per session. While a run is in flight, a new message either
  # queues (FIFO, the default) or - when the responding agent has `midrun_fold` on -
  # gets classified first: a correction/clarification of the turn already running
  # folds in via the same mechanism `/inline` uses; anything else (including "not
  # sure") queues exactly like today. Classifying prefers `triage_model` (cheap,
  # dedicated to this) but falls back to the agent's own model when unset, so the
  # flag works standalone - at that agent's own cost and speed, which is the
  # tradeoff the dashboard/CLI/tool text warns about when `triage_model` is empty.
  @impl true
  def handle_call({:chat, text, opts}, from, %{running: %{}, classifying: nil} = state) do
    case resolve_agent(state) do
      %{midrun_fold: true} = agent ->
        task = classify_midrun([agent.triage_model, agent.model], state.pending_resume, text, agent.name)
        {:noreply, %{state | classifying: %{from: from, text: text, opts: opts, ref: task.ref}}}

      _ ->
        {:noreply, %{state | queue: state.queue ++ [{from, text, opts}]}}
    end
  end

  # A classification is already in flight - don't stack a second one, just queue this
  # one directly (today's behavior). The one already classifying still gets its shot.
  def handle_call({:chat, text, opts}, from, %{running: %{}} = state) do
    {:noreply, %{state | queue: state.queue ++ [{from, text, opts}]}}
  end

  def handle_call({:chat, text, opts}, from, state), do: start_turn(state, text, opts, from)

  def handle_call(:stop, _from, %{running: %{}} = state) do
    # Stop cancels the in-flight turn and drops anything queued behind it.
    {:reply, :ok, state |> cancel_queue({:error, :stopped}) |> cancel_running({:error, :stopped})}
  end

  def handle_call(:stop, _from, state), do: {:reply, {:error, :not_running}, state}

  def handle_call({:inline, text}, _from, %{running: %{task: pid}} = state) do
    # `/inline` is an operator/API correction, not a channel message - there is no
    # sender concept, so the steer carries `nil` and lands unlabeled (see
    # Runtime.drain_steer/2 for the labeled counterpart, a midrun_fold from a group).
    send(pid, {:steer, text, nil})
    {:reply, :ok, state}
  end

  def handle_call({:inline, _text}, _from, state), do: {:reply, {:error, :not_running}, state}

  def handle_call({:fork, new_key}, _from, state) do
    # Spawn the branch under its own key (same agent), then seed it with a snapshot of
    # this conversation. Running in the source process, so `seed` is a call to a
    # *different* GenServer - no self-deadlock. This session is left as-is.
    case Pepe.Agent.SessionSupervisor.ensure(new_key, state.agent_name) do
      {:ok, _pid} ->
        snapshot = %{messages: state.messages, model_override: state.model_override, pii_map: state.pii_map}
        :ok = seed(new_key, snapshot)
        {:reply, {:ok, new_key}, state}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  # No running-guard needed (unlike :undo/:compact/:set_agent): seed only ever targets a freshly
  # minted fork key (`fork` -> SessionSupervisor.ensure(new_key) -> seed), which cannot have a run
  # in flight, so `run_done` can never race it.
  def handle_call({:seed, snapshot}, _from, state) do
    state = %{state | messages: snapshot.messages, model_override: snapshot.model_override, pii_map: snapshot.pii_map}
    {:reply, :ok, persist(state)}
  end

  def handle_call({:learn, _on_done}, _from, %{learn_allowed: false} = state) do
    {:reply, {:error, :not_allowed}, state}
  end

  def handle_call({:learn, on_done}, _from, state) do
    case Config.get_agent(state.agent_name) || Config.default_agent() do
      nil ->
        {:reply, {:error, :no_agent}, state}

      agent ->
        Pepe.Agent.Reflect.review_async(agent, state.messages, on_done: on_done)
        {:reply, :ok, cancel_idle(state)}
    end
  end

  def handle_call(:resume, _from, %{pending_resume: nil} = state) do
    {:reply, :nothing_pending, state}
  end

  def handle_call(:resume, _from, %{running: %{}} = state) do
    {:reply, {:error, :busy}, state}
  end

  def handle_call(:resume, _from, state) do
    case resolve_agent(state) do
      nil ->
        {:reply, {:error, :no_agent}, state}

      agent ->
        # Own the trace here too (same reasoning as spawn_run): started BEFORE the
        # inbound hook, with the raw text as a placeholder, so the hook's own
        # Trace.event/1 call actually lands instead of silently no-op'ing on a
        # not-yet-started trace. Runtime.run then sees :nested and leaves finishing
        # to this handler.
        Pepe.Trace.start(agent.name, state.key, state.pending_resume, "resume")

        # The interrupted text is real user input captured before the crash, so it
        # goes through the same inbound/outbound redaction hooks a normal turn
        # applies (spawn_run) - a resume must not be the one path that leaks PII a
        # configured hook would otherwise have caught.
        {redacted, entries} = Pepe.Hooks.transform(:inbound, state.pending_resume, agent, %{"map" => state.pii_map})
        Pepe.Trace.set_prompt(redacted)

        messages =
          ensure_system(state.messages, agent, state.key, state.learn_allowed) ++
            Workspace.time_reminder() ++
            goal_reminder(state.key) ++ [Message.user(resume_prompt(redacted))]

        opts = [session_key: state.key, agent_switch_locked: state.agent_switch_locked]

        Pepe.Hooks.start_map(state.pii_map ++ entries)

        case Runtime.run(agent, messages, opts) do
          {:ok, reply, _all} = result ->
            Pepe.Trace.finish(result)
            map = Pepe.Hooks.take_map()
            {shown, _} = Pepe.Hooks.transform(:outbound, reply, agent, %{"map" => map})
            text = Pepe.Hooks.restore(shown, map)

            # Only the agent's own reply joins the visible history - the internal
            # recovery note stays invisible, like a heartbeat pulse.
            new_state = %{
              state
              | messages: state.messages ++ [Message.assistant(text)],
                pending_resume: nil,
                pii_map: map
            }

            {:reply, {:ok, text}, persist(new_state)}

          {:error, reason} = result ->
            Pepe.Hooks.take_map()
            Pepe.Trace.finish(result)
            {:reply, {:error, reason}, clear_pending(state)}
        end
    end
  end

  # Skip a pulse outright while a normal turn is in flight - never collide with it.
  def handle_call(:heartbeat, _from, %{running: %{}} = state) do
    {:reply, {:error, :busy}, state}
  end

  def handle_call(:heartbeat, _from, state) do
    case resolve_agent(state) do
      nil ->
        {:reply, {:error, :no_agent}, state}

      agent ->
        prompt = Pepe.Heartbeat.build_prompt(state.key, agent.name)

        messages =
          ensure_system(state.messages, agent, state.key, state.learn_allowed) ++ Workspace.time_reminder() ++ [Message.user(prompt)]

        opts = [session_key: state.key, agent_switch_locked: state.agent_switch_locked]

        # The pulse prompt itself is internal (never user text, so no inbound
        # transform), but the agent can still call tools during a heartbeat - same
        # tool_result protection and restore as a normal turn.
        Pepe.Hooks.start_map(state.pii_map)

        case Runtime.run(agent, messages, opts) do
          {:ok, reply, _all} ->
            handle_pulse_reply(reply, agent, state)

          {:error, reason} ->
            Pepe.Hooks.take_map()
            {:reply, {:error, reason}, state}
        end
    end
  end

  # Refuse mid-run. An aside runs `Runtime.run` synchronously inside this handler, which blocks the
  # GenServer for the whole side-question - delaying the in-flight turn's `run_done` and any `/stop`.
  # It would also answer against the pre-turn history (stale). Let the caller retry once idle.
  def handle_call({:aside, _text, _opts}, _from, %{running: %{}} = state) do
    {:reply, {:error, :busy}, state}
  end

  def handle_call({:aside, text, opts}, _from, state) do
    case resolve_agent(state) do
      nil ->
        {:reply, {:error, :no_agent}, state}

      agent ->
        # An aside is real user text on its way to the provider, so it gets the same
        # inbound/outbound redaction a normal turn does (spawn_run/resume) - it must not be the
        # one path that leaks PII a configured hook would have caught, or leaves tool-result
        # hook entries stranded in the process dictionary. It stays ephemeral: `state` (its
        # `pii_map` included) is left untouched, so the aside changes nothing about the session.
        {redacted, entries} = Pepe.Hooks.transform(:inbound, text, agent, %{"map" => state.pii_map})

        messages =
          ensure_system(state.messages, agent, state.key, state.learn_allowed) ++ Workspace.time_reminder() ++ [Message.user(redacted)]

        opts = Keyword.put(opts, :session_key, state.key)

        Pepe.Hooks.start_map(state.pii_map ++ entries)

        case Runtime.run(agent, messages, opts) do
          {:ok, reply, _all} ->
            map = Pepe.Hooks.take_map()
            {shown, _} = Pepe.Hooks.transform(:outbound, reply, agent, %{"map" => map})
            {:reply, {:ok, Pepe.Hooks.restore(shown, map)}, state}

          {:error, reason} ->
            Pepe.Hooks.take_map()
            {:reply, {:error, reason}, state}
        end
    end
  end

  def handle_call(:reset, _from, state) do
    # A fresh conversation cancels any in-flight run (so a stuck one can't leave the
    # session wedged) and any queued turns, and forgets "allow for this session" grants.
    Pepe.Permissions.SessionStore.clear(state.key)
    state = state |> cancel_queue({:error, :stopped}) |> cancel_running({:error, :stopped})

    Checkpoints.forget_session(state.key)
    Pepe.ChatFiles.delete_session(state.key)

    # A reset also undoes a switch_agent/`/agent` handoff, back to whichever agent this
    # session actually started under (the connection's own default) - the "receptionist"
    # model: /new is a fresh start with whoever answers first, not a fresh start with
    # whoever you were last routed to.
    agent_name = state.default_agent_name

    {:reply, :ok,
     persist(%{
       state
       | agent_name: agent_name,
         messages: init_messages(agent_name, state.key),
         pii_map: [],
         mention_optional: nil,
         after_turn: AfterTurn.new()
     })}
  end

  def handle_call(:history, _from, state) do
    {:reply, state.messages, state}
  end

  # Re-asserting the agent the session already runs KEEPS the conversation; only a genuine switch
  # to a different agent starts fresh. A per-topic binding re-asserts its agent on every turn to
  # stay authoritative - without this, the history was wiped each message, so a follow-up ("which
  # are they?") arrived with no context and the model answered against the system prompt.
  #
  # The two names must be compared by *resolved identity*, not raw string: after a turn,
  # `agent_name` is the canonical handle ("default/eng"), while a binding stores the raw string the
  # user typed ("eng" / "Eng"). A bare-string compare would miss the match and wipe every turn.
  #
  # While a turn is in flight, never mutate: `run_done` will overwrite agent_name/messages with the
  # finishing run's values, so a mid-run switch would be silently reverted (and its history wipe
  # would corrupt the queued turn, which would then execute on the OLD agent). A same-agent
  # re-assert is a no-op anyway; a genuine switch is deferred - the per-topic binding re-asserts its
  # agent every turn, so it lands on the next (idle) turn instead of racing this one.
  def handle_call({:set_agent, _agent_name}, _from, %{running: %{}} = state) do
    {:reply, :ok, state}
  end

  def handle_call({:set_agent, agent_name}, _from, state) do
    if same_agent?(agent_name, state.agent_name) do
      {:reply, :ok, state}
    else
      Checkpoints.forget_session(state.key)
      {:reply, :ok, persist(%{state | agent_name: agent_name, messages: init_messages(agent_name, state.key)})}
    end
  end

  # Not `persist/1`-wrapped: SessionPersistence only saves agent_name/messages, and
  # a model override is deliberately ephemeral - reverting to the agent's own model
  # on a process restart is correct, not a bug.
  def handle_call({:set_model, model_name}, _from, state) do
    {:reply, :ok, %{state | model_override: model_name}}
  end

  # Same effect as :set_model, but only when nothing else already set an override -
  # used by the triage downgrade below so it can never clobber an explicit /model
  # the caller issued while a triage classification (up to @triage_timeout_ms) was
  # still in flight for the current turn.
  def handle_call({:set_model_if_unset, model_name}, _from, %{model_override: nil} = state) do
    {:reply, :ok, %{state | model_override: model_name}}
  end

  def handle_call({:set_model_if_unset, _model_name}, _from, state) do
    {:reply, :ok, state}
  end

  def handle_call(:mention_setting, _from, state) do
    {:reply, state.mention_optional, state}
  end

  # Not `persist/1`-wrapped, same reasoning as :set_model: a live-conversation
  # waiver, not a durable setting - reverting to "must be addressed" on a process
  # restart is correct, not a bug (and :reset clears it explicitly too, see above).
  def handle_call({:set_mention_optional, waived?}, _from, state) do
    {:reply, :ok, %{state | mention_optional: waived?}}
  end

  # Refuse mid-run: `run_done` would restore the pre-undo history anyway, so the undo would silently
  # do nothing. Better to tell the caller the turn is busy (chat_live already guards on its side).
  def handle_call(:undo, _from, %{running: %{}} = state) do
    {:reply, {:error, :busy}, state}
  end

  # `/undo` is `/rewind 1` with a plain `:ok` - it predates the count and its callers
  # don't care how many turns went, but there is one implementation of "drop a turn".
  def handle_call(:undo, _from, state) do
    {_dropped, state} = do_rewind(state, 1)
    {:reply, :ok, state}
  end

  # Same mid-run refusal as `:undo`, and for the same reason.
  def handle_call({:rewind, _count}, _from, %{running: %{}} = state) do
    {:reply, {:error, :busy}, state}
  end

  def handle_call({:rewind, count}, _from, state) do
    {dropped, state} = do_rewind(state, count)
    {:reply, {:ok, dropped}, state}
  end

  def handle_call({:turns, limit}, _from, state) do
    {:reply, Checkpoints.turns(state.key, state.messages, limit), state}
  end

  def handle_call({:rewind_to, _count, _mode, _opts}, _from, %{running: %{}} = state) do
    {:reply, {:error, :busy}, state}
  end

  def handle_call({:rewind_to, count, mode, opts}, _from, state) do
    roots = Checkpoints.allowed_roots(state.agent_name, List.wrap(opts[:roots]))
    {files, state} = restore_files(state, count, mode, opts)
    kept = if mode == :chat, do: kept_files(state, count, opts)
    {dropped, state} = if mode in [:both, :chat], do: do_rewind(state, count), else: {0, state}
    {:reply, {:ok, %{dropped: dropped, files: files, kept: kept, roots: roots}}, note_restore(state, files, count, mode)}
  end

  def handle_call({:retry, _mode, _opts}, _from, %{running: %{}} = state) do
    {:reply, {:error, :busy}, state}
  end

  def handle_call({:retry, mode, opts}, _from, state) do
    case last_person_message(state.messages) do
      nil ->
        {:reply, {:error, :nothing}, state}

      %{"content" => text} when not is_binary(text) ->
        {:reply, {:error, :not_text}, state}

      %{"content" => text} ->
        roots = Checkpoints.allowed_roots(state.agent_name, List.wrap(opts[:roots]))
        meta = state.last_turn_meta || %{untrusted: false, sender_tag: nil}
        {files, state} = restore_files(state, 1, mode, opts)
        {_dropped, state} = do_rewind(state, 1)

        reply = %{text: text, files: files, roots: roots, untrusted: meta.untrusted, sender_tag: meta.sender_tag}
        {:reply, {:ok, reply}, state}
    end
  end

  def handle_call(:status, _from, state) do
    turns = Enum.count(state.messages, &Pepe.LLM.Message.person_turn?/1)

    {:reply,
     %{
       agent: state.agent_name,
       model: model_id(state.agent_name, state.model_override),
       turns: turns,
       running: state.running != nil
     }, state}
  end

  def handle_call(:model_name, _from, state) do
    {:reply, model_name(state.agent_name, state.model_override), state}
  end

  # Refuse mid-run: a compaction computed from the pre-turn history would be overwritten by
  # `run_done` restoring the full history - a wasted (paid) summarize call that changes nothing.
  def handle_call(:compact, _from, %{running: %{}} = state) do
    {:reply, {:error, :busy}, state}
  end

  def handle_call(:compact, _from, state) do
    case state.agent_name && Config.get_agent(state.agent_name) do
      nil ->
        {:reply, {:error, :no_agent}, state}

      agent ->
        agent = apply_model_override(agent, state.model_override)
        # Review before compacting, while the full detail is still here.
        if state.learn_allowed, do: Pepe.Agent.Reflect.review_async(agent, state.messages)

        case Pepe.Agent.Compaction.compact_now(state.messages, Config.model_for_agent(agent), agent.name) do
          {:ok, messages, summary} ->
            # A manual /compact just replaced the real running summary wholesale - any
            # micro_compaction cache keyed to this session (an index into the old message
            # list, plus a summary that's no longer the one in effect) is now meaningless.
            Pepe.Agent.MicroCompaction.clear(state.key)
            {:reply, {:ok, summary}, persist(%{state | messages: messages})}

          {:error, reason} ->
            {:reply, {:error, reason}, state}
        end
    end
  end

  defp start_chat_run(state, agent, project, counts?, text, opts, from) do
    if counts?, do: Pepe.Usage.record_message(project)

    # Tag the run with this session's key so `:session` approvals are scoped to it.
    opts = Keyword.put(opts, :session_key, state.key)
    # Whether this conversation may feed the memory/skill review (set by the surface).
    state = %{state | learn_allowed: Keyword.get(opts, :learn, state.learn_allowed)}
    opts = Keyword.put(opts, :learn, state.learn_allowed)
    state = drop_personal_notes_if_not_learning(state, agent)
    # Whether the owning connection refuses agent-switching this turn (set by the surface,
    # same pattern as learn_allowed above) - remembered on state so a heartbeat/resume turn
    # (which builds its own opts with no surface in the loop) still carries it forward.
    state = %{state | agent_switch_locked: Keyword.get(opts, :agent_switch_locked, state.agent_switch_locked)}
    opts = Keyword.put(opts, :agent_switch_locked, state.agent_switch_locked)
    # Whether there is anyone to hand this conversation back to: it is with someone other
    # than the agent this session started under (`topic_reroute`'s `hand_back`).
    opts = Keyword.put(opts, :handback, not same_agent?(agent.name, state.default_agent_name))
    # Remember this turn's trust context for `/retry` - see `last_turn_meta`'s own doc above.
    state = %{state | last_turn_meta: %{untrusted: opts[:untrusted] == true, sender_tag: opts[:sender_tag]}}
    # A new message cancels any pending idle review and re-arms the TTL.
    state = state |> cancel_idle() |> arm_ttl()
    # Run off-process so the session stays responsive (e.g. to `/stop`). The raw
    # user text and the reversible map go in; the task redacts (inbound hooks)
    # before the model sees anything and restores the reply on the way out.
    base = state.messages |> ensure_system(agent, state.key, state.learn_allowed) |> maybe_add_lang_hint(opts, state.messages)
    mark_pending(state, text)
    # Complexity-triage only ever runs on a session's first-ever turn (same
    # boundary as the lang hint above), never when a model override is already
    # in play (an explicit `/model` switch always wins over an automatic one),
    # and only when there's actually somewhere to downgrade to on a SIMPLE
    # verdict.
    should_triage? =
      agent.triage_model && agent.simple_model && is_nil(state.model_override) &&
        first_turn?(state.messages)

    {pid, ref} = spawn_run(state.key, agent, base, text, state.pii_map, opts, should_triage?)
    # Counted as work in flight until it exits, so a shutdown waits for this turn (Pepe.Drain).
    Pepe.Drain.enter(pid)

    running = %{task: pid, ref: ref, from: from, on_event: opts[:on_event], folded_froms: [], text: text, opts: opts}
    {:noreply, %{state | running: running, pending_resume: text}}
  end

  # Unblock every caller whose message was folded into the turn that just finished (see
  # `midrun_fold`). The turn has ONE answer and the caller that started it already got it, so
  # a folded caller is told `{:error, :folded}`: "your message was heard, the answer is the
  # other one". Handing each of them a copy of the same text made a channel send the same
  # reply once per message the person had typed while the agent was busy.
  defp reply_folded(froms, {:error, :stopped} = stopped), do: Enum.each(froms, &GenServer.reply(&1, stopped))
  defp reply_folded(froms, _answer), do: Enum.each(froms, &GenServer.reply(&1, {:error, :folded}))

  # True on a session's first-ever turn: an empty history or just the base system prompt.
  defp first_turn?(messages), do: Enum.count_until(messages, 2) <= 1

  defp handle_pulse_reply(reply, agent, state) do
    map = Pepe.Hooks.take_map()

    if Pepe.Heartbeat.silent?(reply) do
      {:reply, :silent, %{state | pii_map: map}}
    else
      {shown, _} = Pepe.Hooks.transform(:outbound, reply, agent, %{"map" => map})
      text = Pepe.Hooks.restore(shown, map)

      # Only the agent's own message joins the visible history - the
      # internal pulse prompt stays invisible, like a cron/system trigger.
      new_state = %{state | messages: state.messages ++ [Message.assistant(text)], pii_map: map}
      {:reply, {:ok, text}, persist(new_state)}
    end
  end

  # A finished run reports here. Reply to the waiting caller (and anyone whose message
  # got folded into this same turn - see `midrun_fold`) and absorb the new history. A
  # stale `:run_done` (the run was stopped meanwhile) is ignored.
  @impl true
  def handle_info({:run_done, result, agent_name}, %{running: %{from: from, ref: ref} = running} = state) do
    Process.demonitor(ref, [:flush])
    folded = Map.get(running, :folded_froms, [])
    decision = decide_after_turn(state, running, agent_name, result)

    state =
      case result do
        {:ok, turn_reply, all_messages, entries} ->
          # A forwarded turn's own reply is dropped: the caller is still waiting, and gets the
          # answer of the agent the message is being re-sent to instead.
          if is_nil(forward_of(decision)), do: reply(from, {:ok, turn_reply})
          reply_folded(folded, {:ok, turn_reply})

          {next_agent, messages, pii_map} = resolve_post_turn_agent(decision, state, agent_name, all_messages, entries)
          commit_checkpoints(state, messages)

          state =
            %{
              state
              | agent_name: next_agent,
                messages: messages,
                running: nil,
                after_turn: AfterTurn.clear(state.after_turn),
                pii_map: pii_map,
                pending_resume: nil
            }
            |> persist()
            |> maybe_schedule_idle()

          # Only now is the turn actually in `state.messages`. The runtime's `:done`
          # fired much earlier, from inside the run task and before outbound redaction
          # (which can itself call a model), so a listener that re-reads history on
          # `:done` reads it one turn stale. `:committed` is the event to reconcile on.
          emit(running[:on_event], :committed)
          maybe_title(state)
          CommitmentExtract.maybe_extract(state)
          state

        {:error, reason} ->
          reply(from, {:error, reason})
          reply_folded(folded, {:error, reason})
          discard_checkpoints(state)
          clear_pending(%{state | running: nil})
      end

    {:noreply, state |> forward_message(forward_of(decision), from) |> run_next()}
  end

  def handle_info({:run_done, _result, _agent_name}, state), do: {:noreply, state}

  # A steer arrived too late for the turn it was meant for (see the `receive` at the
  # end of `spawn_run/7`) - queue it as its own turn, same as any other message. No
  # caller is waiting on it specifically (`/inline` already replied :ok when it was
  # sent; a folded caller already got the turn's - stale, pre-correction - reply), so
  # it queues with `from: nil`; every reply site already tolerates that (see `reply/2`).
  # A folded steer's sender tag rides along so the re-queued turn's own ephemeral
  # "Current sender" note still names the right person (nil for `/inline`, as always).
  def handle_info({:queue_leftover, text, sender_tag}, state) do
    opts = if sender_tag, do: [sender_tag: sender_tag], else: []
    {:noreply, run_next(%{state | queue: state.queue ++ [{nil, text, opts}]})}
  end

  # The midrun classification finished. :fold sends the message into the running turn
  # the same way `/inline` does and remembers this caller so `run_done` replies to it
  # too; anything else (:queue, or the run already finished/died while we were
  # classifying) queues it exactly like the no-classification path always has.
  def handle_info({ref, verdict}, %{classifying: %{ref: ref} = c} = state) when verdict in [:fold, :queue] do
    Process.demonitor(ref, [:flush])
    state = %{state | classifying: nil}

    case {verdict, state.running} do
      {:fold, %{task: pid} = running} ->
        # The folded message can come from a DIFFERENT person than the one who started
        # the turn (two people in a midrun_fold group chat) - and the turn's one
        # ephemeral "Current sender" note only names the original sender. The second
        # message's own sender tag (set by the gateway exactly like a normal turn's)
        # rides with the steer so Runtime.drain_steer/2 can label it; nil (a DM, or a
        # source with no sender concept) keeps the message unlabeled, same as /inline.
        send(pid, {:steer, c.text, c.opts[:sender_tag]})
        folded = [c.from | Map.get(running, :folded_froms, [])]
        {:noreply, %{state | running: %{running | folded_froms: folded}}}

      _ ->
        {:noreply, run_next(%{state | queue: state.queue ++ [{c.from, c.text, c.opts}]})}
    end
  end

  # The run task died without reporting (external kill, unexpected exit). Recover the
  # session so it isn't pinned on `:busy`, and unblock the waiting caller.
  def handle_info(
        {:DOWN, ref, :process, _pid, _reason},
        %{running: %{ref: ref, from: from} = running} = state
      ) do
    reply(from, {:error, :stopped})
    reply_folded(Map.get(running, :folded_froms, []), {:error, :stopped})
    {:noreply, run_next(clear_pending(%{state | running: nil}))}
  end

  # The classify task itself died without a result (killed, uncaught crash despite its
  # own rescue/catch) - fall back to queueing rather than losing the message.
  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{classifying: %{ref: ref} = c} = state) do
    {:noreply, run_next(%{state | classifying: nil, queue: state.queue ++ [{c.from, c.text, c.opts}]})}
  end

  def handle_info({:DOWN, _ref, :process, _pid, _reason}, state), do: {:noreply, state}

  # The session went idle after a run - run the memory/skill review if this
  # conversation is allowed to learn, then clear the timer.
  def handle_info(:idle_review, state) do
    with true <- state.learn_allowed,
         agent when not is_nil(agent) <- Config.get_agent(state.agent_name) do
      # Idleness means "something just happened": look at the last few exchanges, not the
      # whole history (see Pepe.Agent.Reflect's moduledoc for why).
      Pepe.Agent.Reflect.review_async(agent, state.messages,
        digest: 8,
        on_done: fn _ -> Pepe.Agent.Reflect.consolidate_if_needed(agent) end
      )
    end

    {:noreply, %{state | idle_ref: nil}}
  end

  # The session sat idle past its TTL - stop the process to free memory. An
  # ephemeral session also drops its persisted history.
  def handle_info(:ttl_expire, state), do: {:stop, :normal, maybe_clear(state)}

  # Defense in depth, not a documented protocol: this process's mailbox must never crash
  # a live conversation over a message it doesn't recognize - a stray send from anywhere
  # (a misbehaving plugin process, a leftover monitor ref from a prior run) drops here
  # instead of taking the Session, and everything it's holding, down with it.
  def handle_info(_unrecognized, state), do: {:noreply, state}

  # An agent ended its own conversation - mark it so `:run_done` clears the context
  # once the current reply is delivered.
  @impl true
  # A normal turn is in flight: let its completion (`:run_done`) clear the context after the reply.
  def handle_cast(:end_session, %{running: running} = state) when is_map(running) do
    {:noreply, %{state | after_turn: AfterTurn.reset(state.after_turn)}}
  end

  # No normal turn to consume the flag - the agent called `end_session` from an inline heartbeat or
  # aside (both run the turn synchronously, so this cast is only processed once they have returned,
  # with `running` nil). Clear the context now rather than leaving `reset_pending` set to wipe the
  # NEXT, unrelated normal turn: an aside is meant to change nothing downstream, and a flag surviving
  # into a later user turn would silently discard that turn's own history.
  def handle_cast(:end_session, state) do
    Checkpoints.forget_session(state.key)

    {:noreply,
     persist(%{state | messages: init_messages(state.agent_name, state.key), pii_map: [], after_turn: AfterTurn.clear(state.after_turn)})}
  end

  # An agent handed its own conversation to another agent (the `switch_agent` tool) -
  # same deferred-vs-immediate split as `end_session` above, and for the same reason:
  # rebinding `agent_name`/wiping `messages` while the run task is mid-flight (reading
  # its own snapshot of the history) would corrupt whatever that task reports back.
  @impl true
  def handle_cast({:switch_agent, agent_name, forward?}, %{running: running} = state) when is_map(running) do
    {:noreply, %{state | after_turn: AfterTurn.switch(state.after_turn, agent_name, forward?)}}
  end

  def handle_cast({:switch_agent, agent_name, _forward?}, state) do
    Checkpoints.forget_session(state.key)

    {:noreply,
     persist(%{
       state
       | agent_name: agent_name,
         messages: init_messages(agent_name, state.key),
         after_turn: AfterTurn.clear(state.after_turn)
     })}
  end

  # `hand_back`: the channel's own agent is the target. `:remembered` re-sends what an earlier
  # plain-text question stored (`remember_handback`), not the "yes" that is being answered now.
  def handle_cast({:hand_back, :remembered}, %{running: running} = state) when is_map(running) do
    {:noreply, %{state | after_turn: AfterTurn.switch_asked(state.after_turn, state.default_agent_name)}}
  end

  def handle_cast({:hand_back, forward?}, state), do: handle_cast({:switch_agent, state.default_agent_name, forward?}, state)

  def handle_cast(:remember_handback, %{running: %{text: text}} = state),
    do: {:noreply, %{state | after_turn: AfterTurn.ask(state.after_turn, text)}}

  def handle_cast(:remember_handback, state), do: {:noreply, state}

  # TTL eviction: re-armed on every message; nil ttl_ms = never expire.
  defp arm_ttl(%{ttl_ms: ms} = state) when is_integer(ms) and ms > 0 do
    state = cancel_ttl(state)
    %{state | ttl_ref: Process.send_after(self(), :ttl_expire, ms)}
  end

  defp arm_ttl(state), do: state

  defp cancel_ttl(%{ttl_ref: ref} = state) when is_reference(ref) do
    Process.cancel_timer(ref)
    %{state | ttl_ref: nil}
  end

  defp cancel_ttl(state), do: state

  defp maybe_clear(%{ephemeral: true, key: key} = state) do
    Checkpoints.forget_session(key)
    if persist?(Map.get(state, :persist, false)), do: SessionPersistence.delete(key)
    state
  end

  defp maybe_clear(state), do: state

  # Idle-review timer (fires the reflect pass a while after the last turn).
  @idle_ms 90_000

  defp maybe_schedule_idle(%{learn_allowed: true} = state) do
    state = cancel_idle(state)
    %{state | idle_ref: Process.send_after(self(), :idle_review, @idle_ms)}
  end

  defp maybe_schedule_idle(state), do: state

  defp cancel_idle(%{idle_ref: ref} = state) when is_reference(ref) do
    Process.cancel_timer(ref)
    %{state | idle_ref: nil}
  end

  defp cancel_idle(state), do: state

  # `from` is `nil` for a turn queued with no real caller waiting on it (a steer that
  # arrived too late for its own turn to pick up - see `handle_info({:queue_leftover,
  # ...})`), so every reply site goes through here instead of a raw `GenServer.reply/2`,
  # which raises on `nil`.
  defp reply(nil, _msg), do: :ok
  defp reply(from, msg), do: GenServer.reply(from, msg)

  # Cancel the in-flight run (if any): drop the monitor, kill the task, and unblock
  # the waiting caller (and anyone folded into this turn) with `reply`. Used by
  # `/stop` and `/new`.
  defp cancel_running(%{running: %{task: pid, ref: ref, from: from} = running} = state, msg) do
    Process.demonitor(ref, [:flush])
    Process.exit(pid, :kill)
    reply(from, msg)
    reply_folded(Map.get(running, :folded_froms, []), msg)
    discard_checkpoints(state)
    clear_pending(%{state | running: nil})
  end

  defp cancel_running(state, _reply), do: state

  # Reply `msg` to every caller waiting in the queue and clear it, so a stop/reset
  # doesn't leave them blocked until their GenServer.call times out.
  defp cancel_queue(%{queue: queue} = state, msg) do
    Enum.each(queue, fn {from, _text, _opts} -> reply(from, msg) end)
    %{state | queue: []}
  end

  # What the turn that just finished leaves to do (see `AfterTurn.decide/4`). A failed turn
  # applies nothing: its pending actions are dropped with it.
  defp decide_after_turn(state, running, agent_name, {:ok, _, _, _}),
    do: AfterTurn.decide(state.after_turn, agent_name, running, &same_agent?/2)

  defp decide_after_turn(_state, _running, _agent_name, _error), do: :carry

  defp forward_of({:switch, _target, forward}), do: forward
  defp forward_of(_decision), do: nil

  defp forward_message(state, nil, _from), do: state

  defp forward_message(state, {text, opts}, from) do
    {:noreply, started} = start_turn(state, text, opts, from)
    started
  end

  # Resolve the agent fresh each turn (fall back to the default if it was renamed, and
  # apply this session's model override), so tools/model changes apply live. Replies an
  # error to `from` directly on a failure so it works both as a direct call and when
  # draining the queue. Returns `{:noreply, state}` (running set on success).
  # A shutdown has begun (Pepe.Drain): no new turn starts, and the caller is told so it can retry.
  defp start_turn(state, text, opts, from) do
    if Pepe.Drain.draining?() do
      reply(from, {:error, :shutting_down})
      {:noreply, state}
    else
      admit_turn(state, text, opts, from)
    end
  end

  defp admit_turn(state, text, opts, from) do
    case resolve_agent(state) do
      nil ->
        reply(from, {:error, :no_agent})
        {:noreply, state}

      agent ->
        project = Pepe.Project.of(agent.name)
        counts? = customer_message?(state.key, agent)

        if counts? and Pepe.Usage.over_message_limit?(project) do
          reply(from, {:error, :message_limit_exceeded})
          {:noreply, state}
        else
          start_chat_run(state, agent, project, counts?, text, opts, from)
        end
    end
  end

  # A run's `:on_event` is optional, and a listener that crashes on an event it doesn't
  # know must not take the session down with it.

  # Retried on each of the first few turns, not just the very first: a bare "oi" followed by
  # the agent's own "how can I help you today?" is still nothing to name a conversation
  # from, and SessionTitles.generate/5's PENDING verdict (on the model path) or thin-trim
  # defer (on the no-model path) says so rather than forcing a name out of small talk. Capped
  # so a conversation that stays small talk forever still ends up named eventually
  # (`force?`, true on the last allowed try) instead of sitting unnamed in the sidebar
  # indefinitely.
  @max_naming_tries 3

  # Name the conversation from the current turn's own message and reply, on the agent's
  # utility model.
  #
  # Waits for an answer before ever calling in: a session named from a bare message alone
  # would be named from "hi". After an answer the conversation usually has a subject - and
  # now actually carries one into SessionTitles.generate/5, not just the timing of the call;
  # `PENDING`/a too-thin trim means it still doesn't, so this defers to a later turn - and,
  # crucially, that later turn passes whatever was *actually just said*, not the same first
  # message replayed forever, so a conversation that opens with small talk and only turns
  # substantive on turn 2 or 3 gets named from the part that's actually about something.
  #
  # In a task, because this process has queued turns waiting on it and a title is worth
  # nothing next to the next reply. Fire and forget: nothing reads a title but a human, so a
  # title that never arrives costs nothing. With a `utility_model` a cheap model writes the
  # name from both turns; with none, one of them is trimmed into one, for free
  # (Pepe.Agent.Utility).
  # The naming Task below is fire-and-forget and can take up to ~20s (SessionTitles'
  # LLM.chat receive_timeout) - long enough that, with retries now spanning several turns,
  # a second turn can finish and call maybe_title/1 again before the first turn's naming
  # Task has stored anything, and SessionTitles.get(key) is still nil for both. Without this
  # flag that raced two overlapping naming calls for the same session (double LLM spend,
  # and a last-write-wins clobber where whichever call happens to finish last wins
  # regardless of which one actually had the better title). TTL is a safety net for a Task
  # that crashes before its own `after` clears the flag, not the primary mechanism.
  @naming_lock_ns :naming_in_flight
  @naming_lock_ttl_s 30

  defp maybe_title(%{key: key, agent_name: agent_name, messages: messages}) do
    tries = Enum.count(messages, &(&1["role"] == "user"))

    with true <- tries in 1..@max_naming_tries,
         nil <- SessionTitles.get(key),
         nil <- Pepe.Store.get(@naming_lock_ns, key),
         %{} = agent <- Config.get_agent(agent_name),
         # The CURRENT turn's own message, not always the very first one - a retry on turn 2
         # or 3 passes what was just said, which is the whole point of retrying at all.
         %{"content" => message} when is_binary(message) <-
           messages |> Enum.filter(&(&1["role"] == "user")) |> List.last() do
      # The turn always ends on the assistant's own final answer (tool-call round trips in
      # between, if any, are earlier entries) - same assumption ChatLive's ensure_reply/2
      # already makes reading this same shape.
      reply =
        case List.last(messages) do
          %{"role" => "assistant", "content" => content} when is_binary(content) -> content
          _ -> ""
        end

      Pepe.Store.put(@naming_lock_ns, key, true, ttl: @naming_lock_ttl_s)
      Task.start(fn -> title_now(key, agent, message, reply, tries >= @max_naming_tries) end)
    end

    :ok
  end

  defp title_now(key, agent, message, reply, force?) do
    case SessionTitles.generate(key, agent, message, reply, force?) do
      {:ok, title} -> Phoenix.PubSub.broadcast(Pepe.PubSub, "session:" <> key, {:titled, key, title})
      :skip -> :ok
    end
  after
    Pepe.Store.delete(@naming_lock_ns, key)
  end

  defp emit(fun, event) when is_function(fun, 1) do
    fun.(event)
    :ok
  rescue
    _ -> :ok
  end

  defp emit(_fun, _event), do: :ok

  # After a turn ends, start the next queued one (if any). A queued turn that fails to
  # start (agent gone / limit) has already replied its error, so we just try the next.
  defp run_next(%{queue: [], running: nil} = state), do: state
  defp run_next(%{running: %{}} = state), do: state

  defp run_next(%{queue: [{from, text, opts} | rest]} = state) do
    case start_turn(%{state | queue: rest}, text, opts, from) do
      {:noreply, %{running: %{}} = started} -> started
      {:noreply, idle} -> run_next(idle)
    end
  end

  defp run_next(state), do: state

  # Complexity triage is best-effort only: it must never make a turn wait longer
  # than this, and a slow/unreachable triage model is treated the same as a
  # "not simple" verdict (i.e. do nothing), never surfaced as an error.
  @triage_timeout_ms 6_000

  # Fixed, Pepe-authored classification prompt - no per-agent policy to configure,
  # unlike a real agent's own system prompt. Plain-text sentinel verdict (only
  # "SIMPLE" is ever looked for in the reply), the same convention
  # Pepe.Heartbeat.silent?/1 already uses instead of structured output.
  @triage_prompt """
  Classify the complexity of the user's message that follows. Reply with exactly \
  one word and nothing else: SIMPLE if it is a quick, everyday question a basic \
  model can answer well; COMPLEX if it needs deep reasoning, multi-step planning, \
  or expert-level knowledge to answer well.
  """

  # One complexity decision, through `Pepe.Decide`: the triage connection first (a chat model, or
  # a decision connection with its own fallbacks), the safe answer when nobody answers. Returns
  # :simple, :complex, or :failed (no connection answered, or the wait ran past
  # @triage_timeout_ms - treated by the caller the same as :complex, proceed on the agent's own
  # model unchanged, but kept distinct so it shows up honestly on the trace).
  defp triage_verdict(triage_model_name, text, agent_name) do
    question = %{
      state: text,
      instructions: "Is this message a quick everyday question, or does it need deep reasoning?",
      criteria: %{
        "simple" => "A quick, everyday question a basic model can answer well.",
        "complex" => "Needs deep reasoning, multi-step planning, or expert-level knowledge."
      },
      default: "complex",
      min_confidence: 0.7,
      chat_system: @triage_prompt,
      chat_user: text
    }

    task = Task.async(fn -> Decide.choose(Decide.chain([triage_model_name]), question, agent_name) end)

    case Task.yield(task, @triage_timeout_ms) || Task.shutdown(task, :brutal_kill) do
      {:ok, %{via: nil}} -> :failed
      {:ok, %{choice: "simple"}} -> :simple
      {:ok, %{choice: "complex"}} -> :complex
      _ -> :failed
    end
  rescue
    _ -> :failed
  catch
    _, _ -> :failed
  end

  # Same bounded-wait shape as `triage_verdict/2`, but never blocks its caller: this
  # runs from inside `handle_call`, where blocking on an LLM call would freeze the
  # whole session (including /stop). The outer task always resolves within roughly
  # @midrun_timeout_ms and its result arrives back here as an ordinary `{ref, verdict}`
  # message (see the matching handle_info clause) - the caller just stashes the ref
  # and returns `{:noreply, state}`.
  @midrun_timeout_ms 15_000

  # Biased hard toward QUEUE: folding in an unrelated message derails the turn already
  # running, which is the worse of the two ways to get this wrong. Queueing a genuine
  # correction just means it waits its turn instead - today's behavior, not a new one.
  @midrun_prompt """
  An agent is in the middle of working on the request below (CURRENTLY WORKING ON) when \
  a NEW MESSAGE arrived. Reply with exactly one word and nothing else: FOLD if the new \
  message is a correction, clarification, or change of instructions for that SAME task \
  ("wait, make it 3pm instead", "actually use the other file", "stop, that's wrong") - \
  QUEUE if it is an unrelated new question or task that should wait its turn. If genuinely \
  unsure, reply QUEUE.
  """

  # `models` is the agent's triage connection (when it has one) and its own model; the chain
  # ends with the install default, which is what this check always fell back to when no triage
  # connection was set.
  defp classify_midrun(models, running_text, new_text, agent_name) do
    question = %{
      state: "CURRENTLY WORKING ON: #{running_text}\n\nNEW MESSAGE: #{new_text}",
      instructions: "Is the new message a correction of the task already in progress, or a new, unrelated request?",
      criteria: %{
        "fold" => "A correction, clarification, or change of instructions for that same task.",
        "queue" => "An unrelated new question or task that should wait its turn."
      },
      default: "queue",
      min_confidence: 0.8,
      chat_system: @midrun_prompt,
      chat_user: "CURRENTLY WORKING ON: #{running_text}\n\nNEW MESSAGE: #{new_text}"
    }

    Task.async(fn ->
      try do
        inner = Task.async(fn -> Decide.choose(Decide.chain(models ++ [Config.default_model_name()]), question, agent_name) end)

        case Task.yield(inner, @midrun_timeout_ms) || Task.shutdown(inner, :brutal_kill) do
          {:ok, %{choice: "fold"}} -> :fold
          _ -> :queue
        end
      rescue
        _ -> :queue
      catch
        _, _ -> :queue
      end
    end)
  end

  # Run the loop in an unlinked, monitored process so a crash or a `/stop` kill can't
  # take the session down. It always reports back, turning a raise/exit into `{:error, _}`.
  defp spawn_run(key, agent, base_messages, text, pii_map, opts, should_triage?) do
    parent = self()

    {:ok, pid} =
      Task.start(fn ->
        result =
          try do
            # Own the trace here (rather than leaving Runtime.run to start its own)
            # so hook activity and a triage verdict - both of which happen before
            # Runtime.run is even called - fold into the same trace instead of
            # being invisible. Started BEFORE redaction (with the raw text as a
            # placeholder prompt) so the inbound hook's own event below actually
            # gets recorded; set_prompt/1 corrects the recorded prompt to the
            # redacted text right after, so what ends up on disk never differs
            # from today's behavior. Runtime.run's own Trace.start then always
            # sees :nested and never finishes it, so this spawned task is now the
            # sole owner: finish is called unconditionally below, matching what
            # Runtime.run used to do for this exact call.
            Pepe.Trace.start(agent.name, opts[:session_key], text, opts[:source], opts[:sender])

            # Inbound hooks redact the user text (and grow the reversible map) before
            # the model - off the GenServer, so an LLM-backed redactor never blocks it.
            # Triage below sees this same redacted text, never the raw one.
            {redacted, entries} = Pepe.Hooks.transform(:inbound, text, agent, %{"map" => pii_map})
            Pepe.Trace.set_prompt(redacted)

            # A SIMPLE verdict downgrades THIS turn's model right away (the same
            # struct-field swap apply_model_override/2 uses) and, via the public
            # set_model_if_unset/2 API, makes it stick for every later turn too - the
            # session GenServer's mailbox is free to service that call because
            # handle_call({:chat, ...}) already replied :noreply before this task
            # started (the same reason /stop works mid-turn). The "if unset" variant
            # is deliberate: an explicit /model issued while this triage call was
            # still in flight must win over the downgrade, not get silently
            # overwritten by it. Anything else (COMPLEX, or triage failing open)
            # leaves the agent on its own already-configured model, unchanged.
            agent =
              if should_triage? do
                case triage_verdict(agent.triage_model, redacted, agent.name) do
                  :simple ->
                    Pepe.Trace.event({:triage, :simple, agent.triage_model, agent.simple_model})
                    set_model_if_unset(key, agent.simple_model)
                    %{agent | model: agent.simple_model}

                  verdict ->
                    Pepe.Trace.event({:triage, verdict, agent.triage_model, nil})
                    agent
                end
              else
                agent
              end

            # Ephemeral per-turn context - the current time, who sent this message
            # (a multi-person group chat), and the goal/plan reminder - goes into
            # *this call only*, right before the user's turn. Never persisted, so
            # each value is always live instead of a snapshot frozen into history,
            # and the replayed history stays byte-identical for provider prompt
            # caching (see Focus.context_line/1 and Workspace.time_reminder/0).
            reminder = Workspace.time_reminder() ++ sender_note(opts[:sender_tag]) ++ goal_reminder(key)
            call_messages = base_messages ++ reminder ++ [Message.user(redacted)]

            # Seed the tool_result redaction accumulator with what's already known
            # (session history + this turn's inbound entries) so a tool call that
            # surfaces a name already tokenized earlier in the conversation reuses
            # the same token. Tools.execute grows it as calls happen during the run.
            Pepe.Hooks.start_map(pii_map ++ entries)

            case Runtime.run(agent, call_messages, opts) do
              {:ok, reply, all_messages} ->
                new_turn = Enum.drop(all_messages, length(base_messages) + length(reminder))
                map = Pepe.Hooks.take_map()
                new_entries = Enum.drop(map, length(pii_map))
                {shown, _} = Pepe.Hooks.transform(:outbound, reply, agent, %{"map" => map})
                {:ok, Pepe.Hooks.restore(shown, map), base_messages ++ new_turn, new_entries}

              other ->
                Pepe.Hooks.take_map()
                other
            end
          rescue
            # A closed stdin mid-run (the TUI's `authorize`/`ask_user` callback reading a
            # permission prompt or an `ask_user` tool call from inside THIS task, not the
            # CLI's own process) must not be swallowed into a generic error message here -
            # the caller (Pepe.Gateways.TUI.say/2) re-raises it in its own process instead,
            # where the CLI entry points' `rescue Pepe.TUI.EOFError` clause is actually
            # watching, so the documented "stdin closed" message and exit code still apply.
            _e in Pepe.TUI.EOFError -> {:error, :eof}
            e -> {:error, Exception.message(e)}
          catch
            kind, reason -> {:error, "run #{kind}: #{inspect(reason)}"}
          end

        Pepe.Trace.finish(result)
        send(parent, {:run_done, result, agent.name})

        # A steer (`/inline`, or a midrun_fold classification) sent after the loop's
        # last drain_steer call (top of its final iteration) sits in THIS task's own
        # mailbox forever - there is no next iteration left to pick it up, and this
        # task is about to exit. Queue it as an ordinary follow-up turn (fire-and-
        # forget: whoever sent it already got acked - `/inline` replies :ok immediately,
        # and a folded caller already got this turn's reply above) rather than silently
        # losing it.
        receive do
          {:steer, leftover, sender_tag} -> send(parent, {:queue_leftover, leftover, sender_tag})
        after
          0 -> :ok
        end
      end)

    {pid, Process.monitor(pid)}
  end

  # Whether this turn is a real customer message against the project's monthly
  # message cap - not the owner's own TUI console, dashboard test chat, or direct
  # API use, and not an agent explicitly exempted from the cap.
  defp customer_message?(key, agent) do
    not agent.exempt_message_limit and Pepe.Trace.source_from_session(key) not in @internal_sources
  end

  # Wrapped as a <system-reminder> user-turn (not a second "system" message) so it
  # reaches every provider the same way - the Anthropic adapter only ever looks at
  # the *first* system-role message and silently drops any later one.
  defp goal_reminder(key) do
    case Pepe.Session.Focus.context_line(key) do
      nil -> []
      line -> [Message.user("<system-reminder>\n#{line}\n</system-reminder>")]
    end
  end

  # A session started before any agent existed has no system message yet - seed one.
  # A session's system prompt is built when the session starts, before the first message says whether
  # this conversation may feed what the agent keeps (an anonymous widget visitor, a client on a
  # customer-facing bot: no). It is built assuming yes, so the first turn that turns out to be no
  # rebuilds it without the notes about a person. The other direction is left alone on purpose: a
  # prompt that was built without them stays without, which is the cautious side to be wrong on.
  defp drop_personal_notes_if_not_learning(%{learn_allowed: false, messages: [%{"role" => "system"} | rest]} = state, agent) do
    if Map.get(state, :prompt_learn, true) do
      system = Message.system(Workspace.system_prompt(agent, key: state.key, learn: false))
      state |> Map.put(:prompt_learn, false) |> Map.put(:messages, [system | rest])
    else
      state
    end
  end

  defp drop_personal_notes_if_not_learning(state, _agent), do: state

  defp ensure_system([%{"role" => "system"} | _] = messages, _agent, _key, _learn?), do: messages

  defp ensure_system(messages, agent, key, learn?),
    do: [Message.system(Workspace.system_prompt(agent, key: key, learn: learn?)) | messages]

  # Who sent the message being answered right now (a multi-person Telegram group chat;
  # nil for DMs and every non-group source). Ephemeral like goal_reminder/1, and for
  # the same two reasons: only the current turn ever carries a sender label, so the
  # model can't anchor on a name repeated across stored turns (a real, observed misfire
  # back when the label lived inside the message text); and the stored history stays
  # byte-identical across turns - the old design stripped an embedded label out of
  # every past message on every turn, mutating history and breaking provider
  # prefix-cache matching in every group chat.
  defp sender_note(nil), do: []
  defp sender_note(name), do: [Message.user("<system-reminder>\nCurrent sender: #{name}\n</system-reminder>")]

  # A `lang` opt (the widget's `data-lang`, threaded from the join payload) nudges the
  # agent to reply in the site's declared language from its very first turn, before
  # there's enough of the visitor's own text to infer it. Injected only on the session's
  # first-ever turn (`prior_messages` holding just the base system prompt) - later turns
  # already have enough of the visitor's own language to go on, and re-injecting every turn
  # would fight a conversation that has since switched languages.
  #
  # Framed as a `<system-reminder>` user turn, not a second `system` message: the Anthropic and
  # Responses adapters keep only the first system message and drop the rest, so a mid-list system
  # hint was silently dead on exactly those two production adapters (see Compaction.summary_message).
  defp maybe_add_lang_hint(base, opts, prior_messages) do
    with lang when is_binary(lang) and lang != "" <- Keyword.get(opts, :lang),
         true <- first_turn?(prior_messages) do
      base ++
        [
          Message.user(
            "<system-reminder>\nThe site embedding this chat declares its language as \"#{lang}\" - reply in that language unless the visitor writes in a different one.\n</system-reminder>"
          )
        ]
    else
      _ -> base
    end
  end

  # Put back the files the newest `count` turns changed, before the conversation drops them
  # (the log is aligned against the history that is still whole). `nil` when files were not
  # asked for.
  defp restore_files(state, count, mode, opts) when mode in [:both, :files] do
    roots = Checkpoints.allowed_roots(state.agent_name, List.wrap(opts[:roots]))
    {Checkpoints.restore(state.key, state.messages, count, roots: roots), state}
  end

  defp restore_files(state, _count, _mode, _opts), do: {nil, state}

  # How many files a conversation-only rewind leaves behind that a full one would have put
  # back, so the answer can say so instead of implying the files went too.
  defp kept_files(state, count, opts) do
    roots = Checkpoints.allowed_roots(state.agent_name, List.wrap(opts[:roots]))
    report = Checkpoints.restore(state.key, state.messages, count, roots: roots, dry_run: true)
    length(report.restored) + length(report.removed)
  rescue
    _ -> nil
  end

  # `:files` leaves the conversation as it is, so the agent has to be told that files it
  # wrote were put back, or it will keep reasoning about a state that no longer exists.
  defp note_restore(state, %{restored: restored, removed: removed} = files, count, :files)
       when restored != [] or removed != [] do
    note = Pepe.Checkpoints.Report.agent_note(files, count)
    persist(%{state | messages: state.messages ++ [Message.user(note)]})
  end

  defp note_restore(state, _files, _count, _mode), do: state

  # Tie what the finished run changed to the person turn(s) it added, so a rewind knows which
  # files belong to which turn (see Pepe.Checkpoints.commit_turn/2). Never allowed to fail a
  # turn that already succeeded.
  defp commit_checkpoints(state, messages) do
    before = Enum.count(state.messages, &Message.person_turn?/1)
    people = Enum.filter(messages, &Message.person_turn?/1)
    added = max(length(people) - before, 1)
    Checkpoints.commit_turn(state.key, people |> Enum.take(-added) |> Enum.map(&Checkpoints.fingerprint/1))
  rescue
    _ -> :ok
  end

  # A run that errors or is stopped adds no turn for `commit_checkpoints/2` to attach its
  # file changes to - without this, they would sit in `pending` and silently roll onto
  # whatever turn commits next (see `Checkpoints.discard_pending/1`'s own doc).
  defp discard_checkpoints(state) do
    Checkpoints.discard_pending(state.key)
  rescue
    _ -> :ok
  end

  defp last_person_message(messages), do: messages |> Enum.reverse() |> Enum.find(&Message.person_turn?/1)

  # Truncate back to just before the `count`-th user message from the end, and forget the
  # micro-compaction cache if anything actually went (see `rewind/2`'s doc for why). Returns
  # `{dropped, state}`, persisted. Shared by `:undo` and `:rewind` so there is exactly one
  # notion of where a turn starts.
  defp do_rewind(state, count) do
    {messages, dropped} = drop_last_turns(state.messages, count)

    if dropped > 0 do
      Pepe.Agent.MicroCompaction.clear(state.key)
      Checkpoints.pop_turns(state.key, dropped)
      # A dropped turn's own "allow for this session" answers must go with it - a grant
      # a person gave in response to a call that no longer exists must not silently keep
      # authorizing whatever the retried/rewound-to turn does instead. Same clearing
      # `:reset` already does for a fresh conversation.
      Pepe.Permissions.SessionStore.clear(state.key)
    end

    {dropped, persist(%{state | messages: messages})}
  end

  defp drop_last_turns(messages, count) when is_integer(count) and count > 0 do
    case messages |> turn_starts() |> Enum.take(-count) do
      [] -> {messages, 0}
      [cut | _] = taken -> {Enum.take(messages, cut), length(taken)}
    end
  end

  defp drop_last_turns(messages, _count), do: {messages, 0}

  # Indexes of the messages that start a turn, oldest first.
  defp turn_starts(messages) do
    for {msg, idx} <- Enum.with_index(messages), turn_start?(msg), do: idx
  end

  # A turn starts on something the person actually said, not one of Pepe's own
  # `<system-reminder>` notes riding along in the user role (the compaction summary, the
  # widget's language hint) because several providers drop every system message after the
  # first - counting one as a turn would make `/rewind 1` throw away a real exchange, and
  # cutting at one would silently delete the conversation's own condensed memory. Same
  # predicate every adapter already uses to find the last real user turn for an inbound
  # image, so the two can never drift apart again.
  defp turn_start?(msg), do: Pepe.LLM.Message.person_turn?(msg)

  # Resolve the bound agent (falling back to the default), with this session's model
  # override applied, if any. Used by every handler that runs a live turn (`:chat`,
  # `:heartbeat`, `:aside`) - `:learn`'s background review deliberately calls
  # `Config.get_agent/1` directly instead, so a session's ephemeral model experiment
  # never changes what model teaches the agent long-term.
  defp resolve_agent(state) do
    case Config.get_agent(state.agent_name) || Config.default_agent() do
      nil -> nil
      agent -> apply_model_override(agent, state.model_override)
    end
  end

  defp apply_model_override(agent, nil), do: agent
  defp apply_model_override(agent, model_name), do: %{agent | model: model_name}

  # The model *connection's* name (what `/model NAME` takes), as opposed to the upstream
  # model id `model_id/2` reports. Falls back to the default agent the way a turn does.
  defp model_name(agent_name, override) do
    with %{} = agent <- Config.get_agent(agent_name) || Config.default_agent(),
         agent = apply_model_override(agent, override),
         %{name: name} <- Config.model_for_agent(agent) do
      name
    else
      _ -> nil
    end
  end

  defp model_id(agent_name, override) do
    with name when is_binary(name) <- agent_name,
         %{} = agent <- Config.get_agent(name),
         agent = apply_model_override(agent, override),
         %{model: model} <- Config.model_for_agent(agent) do
      model
    else
      _ -> nil
    end
  end
end
