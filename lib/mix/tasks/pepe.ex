defmodule Mix.Tasks.Pepe do
  @shortdoc "Pepe CLI - manage agents & model connections, run, chat, serve"
  @moduledoc """
  Pepe command-line interface.

  Create model connections, define agents, run one-shot prompts, chat
  interactively, expose the OpenAI-compatible HTTP API + WebSocket, and run the
  Telegram gateway.

  ## Model connections

      mix pepe model                                        # show current + switch/add (easiest)

      # guided: pick a provider -> auth method -> model
      mix pepe model add NAME [--default]
      # or fully manual:
      mix pepe model add NAME --base-url URL --api-key KEY [--model ID] [--default]

      mix pepe model providers                              # list known providers
      mix pepe model models --base-url URL --api-key KEY    # list a provider's models
      mix pepe model list                                   # list saved connections
      mix pepe model test [NAME]                            # ping a connection to verify it works
      mix pepe model remove NAME
      mix pepe model default NAME

  ## Projects (multi-tenant)

  Optional. Without `--project`, everything operates on the **root** scope, exactly
  as a single-tenant install always has. Add a project to isolate a tenant: its
  agents, workspaces, `shared/` space, models and routing are walled off from every
  other project. Add `--project NAME` to any agent/model command to act inside it.

      mix pepe project add NAME [--description "..."]
      mix pepe project list
      mix pepe project remove NAME [--force]   # --force also drops its agents

  ## API access tokens

  Bearer tokens for the `/v1` HTTP API and the WebSocket. With no tokens, only
  same-machine (loopback) callers reach either; creating the first one locks both -
  every call, local or remote, then needs a valid token. Scope a token to a project
  (`--project`) or a single agent (`--agent HANDLE`).

      mix pepe token add [--project CO] [--agent HANDLE] [--label "..."]
      mix pepe token add --project CO --no-chat --usage --prices billable
      mix pepe token add --agent HANDLE --widget --allowed-origin https://example.com
      mix pepe token list
      mix pepe token permissions ID [--no-chat] [--usage] [--prices V] [--content]
      mix pepe token update ID [--title ...] [--greeting ...] ...
      mix pepe token revoke ID

  Scope says *whose* data a token reaches; permissions say *what it may do* with it.
  A token may chat and may not read usage unless told otherwise, so nothing an
  existing token can do changes. `--no-chat --usage` mints a read-only billing token
  (the shape to hand a client); `--prices` picks how much money it sees - `billable`
  (with markup, the default), `list` (no markup) or `all` (adds cost and margin, for
  a token you hold yourself). `--content` additionally lets a run's detail include
  the prompt and tool arguments. See `mix pepe usage` for the reports themselves.

  `--widget` mints a token meant to sit in public page source (an embedded chat
  widget's script tag), so it must be `--agent`-locked. `--allowed-origin` registers
  the browser origin (scheme+host) the WebSocket accepts it from. Optional
  appearance (`--title`/`--logo`/`--color`/`--theme`/`--greeting`/`--position`) on
  `add` or later `update` is fetched by the widget script at load time, so it never
  needs to be baked into the embed snippet.

  ## Watches (one-shot "notify me when X")

  A watch polls a cheap probe and notifies **once** when it passes, then stops -
  durable across restarts. Agent-judged watches are created from chat (the `watch`
  tool); the CLI creates probe watches.

      mix pepe watch add "site up" --probe "curl -sf https://x" [--message "..."] [--every 120] [--deliver telegram:<chat>]
      mix pepe watch list
      mix pepe watch pause ID | resume ID | cancel ID

  ## Agents

      mix pepe agent add NAME --model MODEL --prompt "..." --tools bash,read_file [--can-message b,c] [--can-manage x,y|*|none] [--admin] [--default] [--project CO]
                           [--session-search-project-wide] and the on/off options below (--no-NAME turns one off)
                           #{Pepe.Config.Agent.switches() |> Enum.map_join(" ", &("--" <> String.replace(Atom.to_string(&1), "_", "-")))}
      mix pepe agent list [--project CO | --all]
      mix pepe agent route FROM TO [--remove] [--project CO]   # let FROM message TO (directed)
      mix pepe agent manage ADMIN TARGET [--remove]  # let ADMIN administer TARGET ("*" = all)
      mix pepe agent tools NAME [--set t1,t2|*] [--add t1,t2] [--remove t1,t2] [--project CO]
      mix pepe agent rename OLD NEW          # rename + move its workspace dir
      mix pepe agent remove NAME
      mix pepe agent default NAME

  ## Running

      mix pepe run [AGENT] "your prompt"      # one-shot, streams to stdout
      mix pepe goal "OBJECTIVE" --criteria "how we know it's done" [--max-attempts N] [--judge MODEL] [--agent NAME]
                                               # work until an independent reviewer says the criterion is met
      mix pepe tui [AGENT | --agent NAME] [--session KEY]   # interactive console, keeps the session (alias: chat)
      mix pepe serve [--port 4000]             # OpenAI API + WebSocket server
      mix pepe acp [AGENT | --agent NAME]      # speak Agent Client Protocol on stdin/stdout (code editors)
      mix pepe gateway telegram setup          # configure the default Telegram bot
      mix pepe gateway telegram add NAME --token T [--agent A] [--trainers id1,id2|none]
      mix pepe gateway trainers SLUG [--set none|*|id1,id2] [--channel C [--set ...|--default]]
      mix pepe gateway mention SLUG [--set optional|required] [--channel C [--set optional|required|--default]]
                                          [--heartbeat-minutes N] [--heartbeat-hours 8-22]
                                          [--progress reaction|ambient|off|verbose]
                                          [--agent-switch-locked] [--no-commands]
      mix pepe gateway telegram list           # list configured bots
      mix pepe gateway telegram remove NAME    # delete a named bot
      mix pepe gateway telegram                # run the gateway (one poller per bot)

  ## Media (voice replies & transcription)

  Off by default. `tts` makes a reply to a voice note come back as a voice note too
  (needs a model connection serving an OpenAI-compatible `/audio/speech`); `audio`
  controls how an inbound voice note is transcribed to text before the agent sees it
  (unset, a connection already known to transcribe is used automatically).

      mix pepe media                                        # show current settings
      mix pepe media tts --model NAME [--voice alloy]        # turn on spoken replies
      mix pepe media tts off
      mix pepe media audio --model NAME [--language en] [--max-mb 5] [--timeout 30] [--echo true|false]
      mix pepe media audio --command "whisper {file}"        # or: a local transcriber instead
      mix pepe media audio off                               # back to auto-detect

  ## Misc

      mix pepe tools                           # list built-in tools
      mix pepe timelearn [AGENT]               # what the agent has learned, on a timeline
      mix pepe learn consolidate|auto [AGENT]    # tidy memory now, or schedule nightly consolidation
      mix pepe cron list|add|run|logs ...        # scheduled tasks (recurring agent jobs, or scripts with no AI: add --command)
      mix pepe board list|add|card ...           # durable task cards, with dependencies
      mix pepe usage [--project CO] ...          # token usage & cost by cycle (billing)
      mix pepe usage export --project CO ...     # generate a client invoice (md/csv)
      mix pepe usage prices [--refresh]        # show/refresh the live model price cache
      mix pepe traces [--project CO] [ID]        # inspect/replay recent agent runs
      mix pepe checkpoints [status|prune|clear]  # the saved file states /rewind puts back: size, cleanup
      mix pepe flow list|promote|show|remove|run ... # promote a proven trace sequence into a script
      mix pepe graph list|import|run|resume|inspect ... # nodes/edges, shared state, a verifier that can loop back
      mix pepe browser install                  # host-level help for the `browser` agent tool
      mix pepe plugin list|install|remove ...     # user plugins (tools/channels) loaded at runtime
      mix pepe skill list|search|install|update ... # skill marketplace: taps + the bundled registry
      mix pepe skill curator status|run|pause|...  # the curator that tidies agent-written skills (see: skill help)
      mix pepe skill log|undo ID|archived|adopt|pin  # what changed in skills, put it back, keep some out of reach
      mix pepe migrate SOURCE [--dry-run]         # import models/agents from another runtime
      mix pepe eval [SUITE]                     # run an agent eval suite
      mix pepe mcp add|list|tools|login|remove ... # external tool servers (MCP: local or remote)
      mix pepe http add|update|list|remove ...         # fixed HTTP tools: an agent calls one address without seeing it or its token
      mix pepe db add|list|remove ...           # external Postgres connections for db_query (see Database)
      mix pepe slot list|set|clear ...          # which plugin (if any) owns an exclusive extension point
      mix pepe policy list|scope ...            # which agents/projects a Pepe.Permissions.Policy applies to
      mix pepe doctor [--offline]              # health-check the whole setup
      mix pepe approvals list|approve|deny ...   # unattended risky tool calls parked for a human's OK
      mix pepe grants list|revoke ...           # standing "always allow" permission grants, and undoing one
      mix pepe review [approve|reject ID]      # approve/reject autonomous writes staged for review
      mix pepe version                         # what's running, and which build
      mix pepe update                          # self-update the binary to the latest release
      mix pepe setup                           # guided setup: model, agent, channels, plugins, migrate, dashboard
      mix pepe config                          # show config path + summary
      mix pepe backup [--output FILE.tgz]      # archive the whole ~/.pepe + list the secret env vars to save
      mix pepe extract PROJECT [--output FILE.tgz]  # lift ONE project out as a standalone (root) install
      mix pepe restore FILE.tgz [--force]      # restore a backup or an extract into ~/.pepe
  """
  use Mix.Task
  use Gettext, backend: Pepe.Gettext

  alias Pepe.Project
  alias Pepe.Config
  alias Pepe.Config.Agent
  alias Pepe.Config.Model

  @impl true
  def run(argv) do
    # `acp` owns stdout for a JSON-RPC protocol where anything else on the pipe is a
    # violation (see Pepe.ACP.Stdio). Quieting the shell here covers every later line
    # this task itself prints, but NOT Mix's own "Compiling 3 files (.ex)": from a
    # source checkout, that lands on stdout before this task's code has even loaded,
    # which is upstream of anywhere this run/1 body could reach - MIX_QUIET=1 is what
    # actually stops that one (see docs/cli-reference.md). (Pepe.CLI, the compiled
    # binary, never reaches either path - it has no Mix compile step to print from.)
    #
    # Pepe.ACP.Stdio.take_stdout!/0 is called here too, not only inside its own
    # run/1: dispatch(["acp" | _]) starts the whole :pepe application first (a real
    # supervision tree - Repo, PubSub, whatever else boots - can log on its own
    # before acp_cmd/1 ever reaches Stdio.run/1), so the redirect has to be in place
    # before that boot, not after it, for the guarantee to actually hold.
    if match?(["acp" | _], argv) do
      Mix.shell(Mix.Shell.Quiet)
      Pepe.ACP.Stdio.take_stdout!()
    end

    # Ensure the project is compiled (mix tasks don't recompile by default).
    Mix.Task.run("compile", ["--no-deps-check"])
    apply_locale()
    Pepe.Config.Journal.put_source("cli")
    dispatch(argv)
  rescue
    Pepe.TUI.EOFError ->
      IO.puts(:stderr, gettext("No more input (stdin closed). Aborting."))
      exit({:shutdown, 1})
  end

  # Apply the language chosen at setup so every CLI string Pepe emits (prompts,
  # menu hints, confirmations) comes out in it. Best-effort: a missing/unreadable
  # config just leaves the default (en). Called by both entry points (this task
  # and Pepe.CLI for the escript/release).
  @doc false
  def apply_locale do
    Config.put_locale()
  catch
    _, _ -> :ok
  end

  @doc """
  Dispatch a parsed `argv` to the matching command. Shared by the `mix pepe`
  task and the standalone `pepe` escript (`Pepe.CLI`), so both entry points
  behave identically. The escript calls this directly (no Mix at runtime).
  """
  def dispatch([]), do: help()
  def dispatch(["help"]), do: help()

  # `pepe help <group>` mirrors `pepe <group> help`.
  def dispatch(["help", "agent" | _]), do: agent_cmd(["help"])
  def dispatch(["help", "model" | _]), do: model_cmd(["help"])
  def dispatch(["help", "gateway" | _]), do: gateway_cmd(["help"])
  def dispatch(["help", "project" | _]), do: project_cmd(["help"])
  def dispatch(["help", "media" | _]), do: media_cmd(["help"])
  def dispatch(["help", "serve" | _]), do: serve_help()
  def dispatch(["help", "acp" | _]), do: acp_help()
  def dispatch(["help", "run" | _]), do: run_help()
  def dispatch(["help", "backup" | _]), do: backup_help()
  def dispatch(["help", "extract" | _]), do: extract_help()
  def dispatch(["help", "restore" | _]), do: restore_help()
  def dispatch(["help", "flow" | _]), do: flow_cmd(["help"])
  def dispatch(["help", "graph" | _]), do: graph_cmd(["help"])
  def dispatch(["help", "browser" | _]), do: browser_cmd(["help"])

  def dispatch(["setup" | _]), do: with_config(&setup/0)
  def dispatch(["config" | rest]), do: with_config(fn -> config_cmd(rest) end)
  def dispatch(["dashboard" | rest]), do: with_config(fn -> dashboard_cmd(rest) end)
  def dispatch(["backup", "help" | _]), do: backup_help()
  def dispatch(["backup" | rest]), do: with_config(fn -> backup_cmd(rest) end)
  def dispatch(["extract", "help" | _]), do: extract_help()
  def dispatch(["extract" | rest]), do: with_config(fn -> extract_cmd(rest) end)
  def dispatch(["restore", "help" | _]), do: restore_help()
  def dispatch(["restore" | rest]), do: with_config(fn -> restore_cmd(rest) end)
  def dispatch(["tools" | _]), do: with_config(&tools/0)
  def dispatch(["timelearn" | rest]), do: with_config(fn -> timelearn_cmd(rest) end)

  # `learn consolidate` calls the model (needs the app); `auto`/`status` only read
  # and write config.
  def dispatch(["learn", "consolidate" | rest]),
    do: with_app([], fn -> learn_cmd(["consolidate" | rest]) end)

  def dispatch(["learn" | rest]), do: with_config(fn -> learn_cmd(rest) end)

  # `cron list/history` only read files; `cron run` needs the full app to call
  # the model, so route everything through with_app.
  def dispatch(["cron", sub | rest]) when sub in ["list", "history", "logs"],
    do: with_config(fn -> cron_cmd([sub | rest]) end)

  def dispatch(["cron" | rest]), do: with_app([], fn -> cron_cmd(rest) end)

  # Every board subcommand only reads/writes config (see Pepe.Board's moduledoc: the CAS
  # primitive it uses degrades to a plain inline read-modify-write when Config.Writer isn't
  # running, exactly like Config.update/1 already does for a one-shot command); none of them
  # call a model, so with_config's fast boot is enough.
  def dispatch(["board" | rest]), do: with_config(fn -> board_cmd(rest) end)

  # `flow run` actually executes the promoted steps (may include bash, needing the full app
  # and its sandbox supervision); promote/list/show/remove only touch Pepe.Repo, which
  # with_config already starts.
  def dispatch(["flow", "run" | rest]), do: with_app([], fn -> flow_cmd(["run" | rest]) end)
  def dispatch(["flow" | rest]), do: with_config(fn -> flow_cmd(rest) end)

  # `graph run`/`graph resume` call the model and may hand a result back into a live
  # session; every other subcommand only touches Pepe.Repo (with_config's fast boot).
  def dispatch(["graph", sub | rest]) when sub in ["run", "resume"],
    do: with_app([persist: true], fn -> graph_cmd([sub | rest]) end)

  def dispatch(["graph" | rest]), do: with_config(fn -> graph_cmd(rest) end)
  # Pure host detection (package manager on PATH, current uid) - no config/app needed at all.
  def dispatch(["browser" | rest]), do: browser_cmd(rest)
  def dispatch(["doctor" | rest]), do: with_app([], fn -> doctor_cmd(rest) end)
  def dispatch(["review" | rest]), do: with_app([], fn -> review_cmd(rest) end)
  def dispatch(["update" | _]), do: with_app([], fn -> update_cmd() end)

  # Answering "what am I running?" needs no config, no app, and no network: it is the one
  # question a broken install still has to be able to answer, and the first one support
  # will ask.
  def dispatch([v | _]) when v in ["version", "--version", "-v"], do: version_cmd()

  # `mcp tools` launches the server (needs the app); the rest just edit config.
  def dispatch(["mcp", "tools" | rest]), do: with_app([], fn -> mcp_cmd(["tools" | rest]) end)
  # login/logout reach the network and the SQLite grant store, so they need the app too.
  def dispatch(["mcp", "login" | rest]), do: with_app([], fn -> mcp_cmd(["login" | rest]) end)
  def dispatch(["mcp", "logout" | rest]), do: with_app([], fn -> mcp_cmd(["logout" | rest]) end)
  def dispatch(["mcp" | rest]), do: with_config(fn -> mcp_cmd(rest) end)
  # add/list/remove only ever touch config - no live connection needed to configure one.
  def dispatch(["http" | rest]), do: with_config(fn -> http_cmd(rest) end)
  def dispatch(["db" | rest]), do: with_config(fn -> db_cmd(rest) end)
  # list/set/clear only ever touch config - a slot's occupant is resolved lazily, per call.
  def dispatch(["slot" | rest]), do: with_config(fn -> slot_cmd(rest) end)
  # `policy list` needs the app up (it scans installed plugins via Pepe.Plugins); scope
  # get/set/clear only ever touch config.
  def dispatch(["policy", "list" | rest]), do: with_app([], fn -> policy_cmd(["list" | rest]) end)
  def dispatch(["policy" | rest]), do: with_config(fn -> policy_cmd(rest) end)

  # `usage prices --refresh` fetches over the network (needs Req/the app);
  # reporting just reads the ledger files.
  def dispatch(["usage", "prices" | rest]),
    do: with_app([], fn -> usage_cmd(["prices" | rest]) end)

  def dispatch(["usage" | rest]), do: with_config(fn -> usage_cmd(rest) end)
  def dispatch(["traces" | rest]), do: with_config(fn -> traces_cmd(rest) end)
  def dispatch(["checkpoints" | rest]), do: with_config(fn -> checkpoints_cmd(rest) end)

  # `plugin install`/`scan` may fetch a URL (needs Req); list/remove only touch files.
  def dispatch(["plugin", sub | rest]) when sub in ["install", "scan"],
    do: with_app([], fn -> plugin_cmd([sub | rest]) end)

  def dispatch(["plugin" | rest]), do: with_config(fn -> plugin_cmd(rest) end)

  # Marketplace network operations and lifecycle metadata both need the application
  # (Req for the former, Repo for the latter).
  def dispatch(["skill", sub | rest])
      when sub in [
             "install",
             "update",
             "search",
             "status",
             "adopt",
             "release",
             "pin",
             "unpin",
             "archive",
             "restore",
             "purge",
             "log",
             "undo",
             "archived",
             "unmanaged",
             "curator",
             "preview",
             "check",
             "browse",
             "reset",
             "snapshot"
           ],
      do: with_app([], fn -> skill_cmd([sub | rest]) end)

  def dispatch(["skill" | rest]), do: with_config(fn -> skill_cmd(rest) end)
  def dispatch(["migrate" | rest]), do: with_config(fn -> migrate_cmd(rest) end)
  def dispatch(["project" | rest]), do: with_config(fn -> project_cmd(rest) end)

  # `hooks generate` calls a model (needs the app); `list` just reads.
  def dispatch(["hooks", "generate" | rest]),
    do: with_app([], fn -> hooks_cmd(["generate" | rest]) end)

  def dispatch(["hooks" | rest]), do: with_config(fn -> hooks_cmd(rest) end)
  def dispatch(["media" | rest]), do: with_config(fn -> media_cmd(rest) end)

  def dispatch(["eval" | rest]) do
    if "--models" in rest,
      do: with_app([], fn -> eval_models_cmd(rest) end),
      else: with_app([], fn -> eval_cmd(rest) end)
  end

  def dispatch(["token" | rest]), do: with_config(fn -> token_cmd(rest) end)
  def dispatch(["watch" | rest]), do: with_config(fn -> watch_cmd(rest) end)

  # `approvals list` (and the bare help) only read the SQLite records; approve/deny run
  # the stored tool call and/or resume the owning session, so they need the full app.
  def dispatch(["approvals"]), do: with_config(fn -> approvals_cmd([]) end)
  def dispatch(["approvals", "list" | rest]), do: with_config(fn -> approvals_cmd(["list" | rest]) end)
  def dispatch(["approvals" | rest]), do: with_app([persist: true], fn -> approvals_cmd(rest) end)
  def dispatch(["grants" | rest]), do: with_config(fn -> grants_cmd(rest) end)
  def dispatch(["model" | rest]), do: with_config(fn -> model_cmd(rest) end)
  def dispatch(["agent" | rest]), do: with_config(fn -> agent_cmd(rest) end)

  def dispatch(["run", "help" | _]), do: run_help()
  def dispatch(["run" | rest]), do: with_app([], fn -> run_cmd(rest) end)
  def dispatch(["goal" | rest]), do: with_app([persist: true], fn -> goal_cmd(rest) end)
  def dispatch(["chat" | rest]), do: with_app([persist: true], fn -> tui_cmd(rest) end)
  def dispatch(["tui" | rest]), do: with_app([persist: true], fn -> tui_cmd(rest) end)

  def dispatch(["acp", "help" | _]), do: acp_help()

  # No `serve`, no gateways, no session persistence: an ACP session belongs to the
  # editor that opened it and dies with the pipe (this agent reports `loadSession:
  # false`, so there is nothing to come back to), and an editor integration has no
  # business opening an HTTP port on the side.
  def dispatch(["acp" | rest]), do: with_app([], fn -> acp_cmd(rest) end)

  def dispatch(["serve", "help" | _]), do: serve_help()

  def dispatch(["serve", sub | rest]) when sub in ["install", "uninstall", "status"],
    do: with_config(fn -> serve_service_cmd(sub, rest) end)

  def dispatch(["serve" | rest]),
    do:
      with_app(
        [serve: true, gateways: true, port: serve_port(rest), bind: serve_bind(rest)],
        fn -> serve_cmd(rest) end
      )

  # Configuring a gateway only touches the config file - no app needed.
  def dispatch(["gateway", "telegram", "setup" | _]), do: with_config(&telegram_setup/0)

  def dispatch(["gateway", "telegram", sub | rest]) when sub in ["add", "remove", "list"],
    do: with_config(fn -> gateway_cmd(["telegram", sub | rest]) end)

  # Discord connections too: the CLI edits config. `Pepe.Gateways.DiscordSupervisor.reload/0`
  # does reconcile live sockets against config on every write, but it runs in whichever OS
  # process calls `Config.put_webhook/2` - the CLI's own, here, where there is no gateway
  # supervisor to reconcile. A dashboard edit reaches `reload/0` inside the running `serve`
  # VM instead, and does take effect live; a CLI edit needs `mix pepe serve` restarted, same
  # as most other config changes made this way while it's running.
  def dispatch(["gateway", "discord" | rest]),
    do: with_config(fn -> gateway_cmd(["discord" | rest]) end)

  # Every other webhook channel, built in or from a plugin, is set up the same way, from the
  # fields its provider declares. They are served by `mix pepe serve`, so this only edits config.
  def dispatch(["gateway", name | rest]) when name not in ~w(telegram trainers approvers mention help),
    do: with_config(fn -> channel_cmd(name, rest) end)

  def dispatch(["gateway" | rest]), do: with_app([gateways: true], fn -> gateway_cmd(rest) end)

  def dispatch(other) do
    error("unknown command: #{Enum.join(other, " ")}\n")
    help()
  end

  @doc """
  Same commands as `dispatch/1`, but safe to run against a node that is *already*
  serving (attached via `bin/pepe rpc`/`remote` from inside a running container,
  rather than a fresh CLI process). Every command that reaches `with_app/2`, not
  just `run`/`chat`/`tui` but `eval`, `doctor`, `update`, `mcp`, `plugin install`,
  `skill install`, `cron`, `policy list`, `usage prices`, `hooks generate`,
  `learn consolidate` and more, does a global `Application.put_env` for
  `serve_endpoint`/`start_gateways`/`persist_sessions` on every call. On a fresh
  one-shot process that's harmless (the process exits right after), but on a live
  node those flags stay flipped indefinitely: session persistence
  (`Pepe.Agent.Session`) and the gateway supervisor's restart check
  (`Pepe.Gateways.Supervisor.enabled?/0`) both read them at runtime, not just at
  boot, so one attached command could silently disable Telegram gateway restarts or
  session persistence for the rest of the server's life. Marking the *process*
  (rather than enumerating commands, which an earlier version of this did, and
  which missed every command above except the three named in this paragraph) means
  every `with_app/2` call this dispatch reaches is covered, present and future,
  with no per-command list to keep in sync.
  """
  def dispatch_attached(argv) do
    Process.put(:pepe_attached, true)
    # There's no `mix` here either (this runs inside `bin/pepe rpc`, not `mix pepe`),
    # so any help/usage text built with the same `mix pepe` -> `pepe` substitution
    # `Pepe.CLI.main/1` uses for the escript/Burrito binary should apply here too.
    Process.put(:pepe_cli_standalone, true)
    dispatch(argv)
  end

  ###
  ### bootstrapping
  ###

  # Config-only commands: just need Jason + File IO. Pepe.Repo (SQLite - commitments and
  # more to come) is unconditional under a real app boot (with_app below), but these
  # commands never boot the app at all - several of them (agent/project remove/rename,
  # extract) still reach Pepe.Config functions that touch commitments, so this is the one
  # place that needs to guarantee Pepe.Repo is available too, once, for every command that
  # dispatches through here - not scattered as a defensive check inside each of those
  # functions individually.
  defp with_config(fun) do
    {:ok, _} = Application.ensure_all_started(:jason)
    Pepe.Repo.ensure_started()
    fun.()
  end

  # Commands that talk to a model / serve: start the full OTP app. `opts` decides
  # what to bring up - `serve: true` opens the HTTP endpoint, `gateways: true`
  # starts the messaging gateways (Telegram). Local `run`/`tui` pass neither.
  #
  # Skipped entirely when `dispatch_attached/1` marked this process: the node is
  # already up and its serve/gateway/persistence shape was already decided at its
  # own real boot, so re-running this dance would just overwrite those live flags
  # out from under it, see `dispatch_attached/1`'s doc. Checked here (every
  # `with_app/2` caller), not per-command, so nothing new added above needs to
  # remember to opt in.
  defp with_app(opts, fun) do
    if Process.get(:pepe_attached, false) do
      fun.()
    else
      with_app_boot(opts, fun)
    end
  end

  defp with_app_boot(opts, fun) do
    serve? = Keyword.get(opts, :serve, false)
    gateways? = Keyword.get(opts, :gateways, false)
    Application.put_env(:pepe, :serve_endpoint, serve?)
    Application.put_env(:pepe, :start_gateways, gateways?)
    # Persist sessions for any keyed surface so they survive a restart and show in
    # the dashboard (serve/gateway, and the console which holds a session too).
    Application.put_env(
      :pepe,
      :persist_sessions,
      serve? or gateways? or Keyword.get(opts, :persist, false)
    )

    if serve? do
      # Phoenix only opens the HTTP listener when the endpoint is told to serve; set
      # the port and bind address here (before boot) so `--port`/$PORT and `--bind`
      # actually take effect. `:ip` defaults to loopback already via
      # config/runtime.exs; this just lets `--bind lan` override it per-invocation.
      conf = Application.get_env(:pepe, PepeWeb.Endpoint, [])

      http =
        conf
        |> Keyword.get(:http, [])
        |> Keyword.put(:port, Keyword.get(opts, :port, 4000))
        |> Keyword.put(:ip, Keyword.get(opts, :bind, {127, 0, 0, 1}))

      Application.put_env(
        :pepe,
        PepeWeb.Endpoint,
        conf |> Keyword.put(:server, true) |> Keyword.put(:http, http)
      )
    end

    {:ok, _} = Application.ensure_all_started(:pepe)
    fun.()
  end

  # Resolve the serve port: `--port N`, else $PORT, else 4000.
  defp serve_port(rest) do
    {opts, _, _} = OptionParser.parse(rest, strict: [port: :integer])

    cond do
      opts[:port] -> opts[:port]
      System.get_env("PORT") -> String.to_integer(System.get_env("PORT"))
      true -> 4000
    end
  end

  # Resolve the serve bind address: `--bind lan`/`--bind all` opts into every
  # interface, anything else (including no flag) stays loopback-only - the safe
  # default `config/runtime.exs` already sets, kept here in sync in case this
  # ever runs before that config applies. `mix pepe dashboard password` (or a
  # tunnel) is the way to widen access safely instead.
  defp serve_bind(rest) do
    {opts, _, _} = OptionParser.parse(rest, strict: [bind: :string])

    case opts[:bind] do
      v when v in ["lan", "all", "0.0.0.0"] -> {0, 0, 0, 0}
      _ -> {127, 0, 0, 1}
    end
  end

  ###
  ### model
  ###

  # `mix pepe model` (no subcommand): the friendly entry point - show the current
  # default and either switch among saved connections or start the add wizard.
  defp model_cmd([]) do
    case Config.models() do
      [] ->
        info("No model connections yet. Let's add one.")
        add_model_interactively()

      models ->
        default = Config.default_model_name()

        chosen =
          Pepe.TUI.select([:__add__ | models],
            label: bold("Switch default model") <> dim(" (current: #{default || "none"})"),
            render_as: fn
              :__add__ ->
                dim("+ add a new connection")

              m ->
                mark = if m.name == default, do: dim(" <- current"), else: ""
                [m.name, dim("  (#{m.model})"), mark]
            end
          )

        case chosen do
          :__add__ ->
            add_model_interactively()

          m ->
            Config.set_default_model(m.name)
            ok("default model -> #{m.name}")
        end
    end
  end

  # NAME is optional on the command line: if it's missing (or the first token
  # is actually a flag, e.g. `model add --base-url ...`), prompt for it the
  # same way an omitted --model id falls through to an interactive picker.
  defp model_cmd(["add" | rest]) do
    case rest do
      [maybe_name | flags] ->
        if String.starts_with?(maybe_name, "-") do
          # prompt_name/0 already resolved uniqueness (replace-or-rename), so
          # model_add's own auto-rename-on-collision would be redundant here.
          model_add(prompt_name(), rest, false)
        else
          model_add(maybe_name, flags)
        end

      [] ->
        model_add(prompt_name(), [], false)
    end
  end

  defp model_cmd(["providers" | _]) do
    info("known providers (pick one with `mix pepe model add NAME`):")

    Pepe.Providers.all()
    |> Enum.each(fn p ->
      key = p.env || "no key"
      puts("  #{bold(p.label)}\n    base-url: #{p.base_url || "(custom)"}, key: #{key}")
    end)
  end

  defp model_cmd(["models" | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [base_url: :string, api_key: :string])
    base_url = opts[:base_url] || "https://api.openai.com/v1"

    case fetch_models(base_url, opts[:api_key]) do
      {:ok, ids} ->
        info("#{length(ids)} models at #{base_url}:")
        Enum.each(ids, &puts("  #{&1}"))

      {:error, reason} ->
        error("could not fetch models: #{describe(reason)}")
    end
  end

  defp model_cmd(["list" | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [project: :string, all: :boolean])
    default = Config.default_model_name()

    models =
      if opts[:all],
        do: Config.models(),
        else:
          Enum.filter(
            Config.models(),
            &(Config.resolve_scope(Project.of(&1.name)) == Config.resolve_scope(opts[:project]))
          )

    case models do
      [] ->
        info("no model connections. add one:\n  mix pepe model add openrouter --api-key '${OPENROUTER_API_KEY}' --model openai/gpt-5-chat")

      models ->
        Enum.each(models, &print_model_line(&1, default))
    end
  end

  defp model_cmd(["remove", name | _]) do
    if Config.get_model(name) do
      Config.delete_model(name)
      ok("removed model connection #{name}")
    else
      error("unknown model connection: #{name}")
    end
  end

  defp model_cmd(["rename", old, new | _]) do
    case Config.rename_model(old, new) do
      :ok ->
        ok("model connection #{green(old)} -> #{green(new)} (every agent, cron and default pointing at it still resolves correctly)")

      {:error, :not_found} ->
        error("unknown model connection: #{old}")

      {:error, :already_exists} ->
        error("a model connection named #{new} already exists")

      {:error, :scope_mismatch} ->
        error("can't rename across a project boundary")
    end
  end

  defp model_cmd(["default", name | _]) do
    # Validate first. Pointing the default at a name that does not exist leaves an install
    # that looks configured and answers nothing, and only `doctor` ever says why.
    cond do
      Config.chat_model?(name) ->
        Config.set_default_model(name)
        ok("default model -> #{name}")

      Config.get_model(name) ->
        error("#{name} only makes decisions, it cannot chat. Use it as an agent's --triage-model instead.")

      true ->
        error("unknown model connection: #{name}")
    end
  end

  # Redo the OAuth sign-in in place - same name, same base_url/model/pricing/
  # fallbacks/etc., only the access+refresh token is replaced. For when the
  # refresh token itself died (not just expired) and ensure_fresh/1's silent
  # refresh-grant can't recover it.
  defp model_cmd(["reconnect", name | _]) do
    info("reconnecting #{bold(name)} - your browser will open to sign in again...")

    case Pepe.OAuth.reconnect(name) do
      {:ok, _model} ->
        ok("#{green(name)} reconnected - new token saved, nothing else on the connection changed")

      {:error, :not_found} ->
        error("unknown model connection: #{name}")

      {:error, :not_oauth} ->
        error("#{name} is a plain API-key connection, not a subscription sign-in - nothing to reconnect")

      {:error, :unsupported_provider} ->
        error("#{name}'s provider has no subscription sign-in flow registered")

      {:error, reason} ->
        error("reconnect failed: #{describe(reason)}")
    end
  end

  # Preflight: send a tiny real request to confirm the connection works.
  defp model_cmd(["test" | rest]) do
    name = List.first(rest) || Config.default_model_name()

    case name && Config.get_model(name) do
      nil ->
        error("unknown model connection: #{inspect(name)}")

      model ->
        {:ok, _} = Application.ensure_all_started(:req)
        info("pinging #{bold(name)} (#{model.model})...")
        if Model.decision?(model), do: test_decision(model, name), else: test_chat(model, name)
    end
  end

  defp model_cmd(["help"]) do
    info("""
    mix pepe model - manage model connections

      (no args)                              show default + switch/add interactively
      add NAME [--base-url URL --api-key KEY --model ID] [--default]
      providers                              list known providers
      models --base-url URL --api-key KEY    list a provider's models
      list                                   list saved connections
      test [NAME]                            ping a connection (a decision-only one makes a real decision)
      reconnect NAME                         redo a subscription sign-in (same connection, new token)
      remove NAME
      rename OLD NEW                         rename it, updating every reference
      default NAME                           set the default model
    """)
  end

  defp model_cmd(_),
    do: error("usage: mix pepe model [add|list|models|providers|test|reconnect|remove|rename|default] (or: help)")

  defp test_chat(model, name) do
    case Pepe.LLM.chat(model, [%{"role" => "user", "content" => "Reply with exactly: pong"}], max_tokens: 64) do
      {:ok, res} ->
        ok("#{green(name)} works - reply: #{String.slice(res.content || "", 0, 60)}")

      {:error, reason} ->
        error("#{name} failed: #{describe(reason)}")
    end
  end

  # A decision connection cannot chat, so the test is a real, tiny decision.
  defp test_decision(model, name) do
    question = %{
      state: "What is the capital of France?",
      instructions: "Is this a quick, everyday question?",
      criteria: %{"simple" => "A quick, everyday question.", "complex" => "Needs deep reasoning."}
    }

    case Pepe.Decide.Jev.decide(model, question) do
      {:ok, choice, confidence, _usage} ->
        ok("#{green(name)} works - it decided: #{choice} (confidence #{confidence || "n/a"})")

      {:error, reason} ->
        error("#{name} failed: #{describe(reason)}")
    end
  end

  defp print_model_line(m, default) do
    mark = if m.name == default, do: " #{green("(default)")}", else: ""
    puts("#{bold(m.name)}#{mark}\n  url:   #{m.base_url}\n  model: #{m.model}\n  api:   #{m.api}")
  end

  defp add_model_interactively, do: model_add(prompt_name(), ["--default"], false)

  defp prompt_name do
    Pepe.TUI.input(label: "Name for this connection:")
    |> ensure_unique(model_names(), "model connection")
  end

  # Auto-renames on collision instead of silently overwriting: "openrouter"
  # once taken becomes "openrouter-2", "openrouter-3", ... The bare `name` is
  # kept around for provider auto-detection (matching e.g. the "openrouter"
  # catalog entry); only the stored handle gets suffixed.
  defp unique_handle(name, project) do
    taken = model_names()
    handle = Project.handle(project, name)

    if taken?(handle, taken) do
      2
      |> Stream.iterate(&(&1 + 1))
      |> Enum.find_value(&candidate_handle(&1, name, project, taken))
    else
      {name, handle}
    end
  end

  defp candidate_handle(n, name, project, taken) do
    candidate = "#{name}-#{n}"
    h = Project.handle(project, candidate)
    unless taken?(h, taken), do: {candidate, h}
  end

  # Case-insensitive: "openai" must not slip past a taken "OpenAI" and land on
  # Config.put_model's own case-collision guard with a "saved" message already printed.
  defp taken?(handle, taken), do: Enum.any?(taken, &(String.downcase(&1) == String.downcase(handle)))

  # dedupe?: false when `name` already went through prompt_name/0's own
  # replace-or-rename confirmation - re-checking here would be redundant.
  defp model_add(name, rest, dedupe? \\ true) do
    {opts, _} =
      OptionParser.parse!(rest,
        strict: [
          project: :string,
          base_url: :string,
          api_key: :string,
          model: :string,
          api: :string,
          max_tokens: :integer,
          temperature: :float,
          default: :boolean
        ]
      )

    with :ok <- validate_scope(name, opts[:project]) do
      {store_name, handle} = resolve_handle(name, opts[:project], dedupe?)
      warn_if_renamed(name, store_name, handle, opts[:project])

      # Guided flow: no --base-url ⇒ use a matching known provider name, or let
      # the user pick one from the catalog. --base-url ⇒ use it directly.
      {base_url, api_key, oauth} = resolve_connection(name, opts)
      save_model(base_url, api_key, oauth, handle, store_name, opts)
    end
  end

  defp resolve_handle(name, project, true), do: unique_handle(name, project)
  defp resolve_handle(name, project, false), do: {name, Project.handle(project, name)}

  defp warn_if_renamed(name, store_name, _handle, _project) when store_name == name, do: :ok

  defp warn_if_renamed(name, _store_name, handle, project) do
    info(dim("a connection named \"#{Project.handle(project, name)}\" already exists - saving this one as \"#{handle}\" instead."))
  end

  defp resolve_connection(name, opts) do
    cond do
      opts[:base_url] ->
        {opts[:base_url], opts[:api_key], nil}

      provider = Pepe.Providers.get(name) ->
        choose_auth(provider, opts)

      true ->
        choose_provider()
    end
  end

  defp save_model(nil, _api_key, _oauth, _handle, _store_name, _opts) do
    error("no provider selected; aborting.")
  end

  defp save_model(base_url, api_key, oauth, handle, store_name, opts) do
    case opts[:model] || pick_model(base_url, api_key) do
      nil -> error("no model selected; aborting.")
      id -> save_model_connection(base_url, api_key, oauth, id, handle, store_name, opts)
    end
  end

  defp save_model_connection(base_url, api_key, oauth, id, handle, store_name, opts) do
    model = %Model{
      name: handle,
      base_url: base_url,
      api_key: api_key,
      oauth: oauth,
      model: id,
      api: opts[:api] || api_for(base_url),
      max_tokens: opts[:max_tokens],
      temperature: opts[:temperature]
    }

    case Config.put_model(model) do
      :ok ->
        if opts[:default], do: Config.set_default_model_for(opts[:project], store_name)
        ok("model connection #{green(handle)} saved -> #{model.base_url} (#{green(id)})")

      {:error, :name_collision} ->
        error("a connection named #{handle} already exists (different capitalization)")
    end
  end

  # Step 1: "Select a provider" - interactive catalog of known providers.
  defp choose_provider do
    provider =
      Pepe.Providers.all()
      |> Pepe.TUI.select(
        label: bold("Select a provider:"),
        render_as: fn p ->
          case Pepe.Providers.auth_methods(p) do
            [_single] -> p.label
            methods -> [p.label, dim("  (#{length(methods)} auth methods)")]
          end
        end
      )

    choose_auth(provider)
  end

  # Step 2: "Auth method for {provider}" - submenu (auto-picks when only one).
  defp choose_auth(provider) do
    case Pepe.Providers.auth_methods(provider) do
      [single] ->
        apply_auth(provider, single)

      methods ->
        method =
          Pepe.TUI.select(methods,
            label: bold("Auth method for #{provider.label}:"),
            render_as: & &1.label
          )

        apply_auth(provider, method)
    end
  end

  defp choose_auth(provider, opts) do
    cond do
      opts[:api_key] ->
        {provider.base_url, opts[:api_key], nil}

      provider[:base_url] == nil ->
        choose_auth(provider)

      true ->
        case Pepe.Providers.auth_methods(provider) do
          [%{type: :none}] ->
            {provider.base_url, nil, nil}

          [%{type: :api_key} = method] ->
            {method[:base_url] || provider.base_url, prompt_secret(method[:env] || provider.env), nil}

          _ ->
            choose_auth(provider)
        end
    end
  end

  # Step 3: resolve `{base_url, api_key, oauth}` for the chosen method. `oauth` is
  # nil except for a completed subscription sign-in (refresh/expiry metadata).
  defp apply_auth(_provider, %{type: :custom}) do
    base_url = Pepe.TUI.input(label: "Base URL (OpenAI-compatible, e.g. https://host/v1):")
    api_key = Pepe.TUI.input(label: "API key (or ${ENV_VAR}, blank for none):", optional: true)
    {presence(base_url), presence(api_key), nil}
  end

  defp apply_auth(provider, %{type: :none}) do
    info(dim("local provider - no API key needed"))
    {provider.base_url, nil, nil}
  end

  # Subscription sign-in: run the browser PKCE flow when the method declares one.
  defp apply_auth(provider, %{type: :oauth, oauth_flow: flow} = method) when is_map(flow) do
    base_url = method[:base_url] || provider.base_url

    case Pepe.OAuth.login(flow) do
      {:ok, %{access: access} = creds} when is_binary(access) ->
        ok("signed in - subscription token captured")

        oauth = %{
          "provider" => provider.key,
          "refresh" => creds.refresh,
          "expires_at" => creds.expires_at,
          "token_url" => flow.token_url,
          "client_id" => flow.client_id,
          "token_content_type" => to_string(flow[:token_content_type] || :form)
        }

        {base_url, access, oauth}

      {:error, reason} ->
        error("sign-in failed (#{inspect(reason)}); paste a token instead.")
        {base_url, prompt_secret(method[:env]), nil}
    end
  end

  # OAuth method without a flow spec: paste the token by hand.
  defp apply_auth(provider, %{type: :oauth} = method) do
    base_url = method[:base_url] || provider.base_url
    info(dim("paste the OAuth/subscription access token (stored as a bearer token)"))
    {base_url, prompt_secret(method[:env]), nil}
  end

  defp apply_auth(provider, %{type: :api_key} = method) do
    base_url = method[:base_url] || provider.base_url
    {base_url, prompt_secret(method[:env] || provider.env), nil}
  end

  # Read a secret: prefer the env var (stored as a ${VAR} placeholder so it never
  # lands in the config file); otherwise let the user paste it now.
  defp prompt_secret(nil) do
    case Pepe.TUI.input(
           label: "Token/API key (or ${ENV_VAR}, blank for none):",
           optional: true,
           secret: true
         ) do
      blank when blank in [nil, ""] -> nil
      v -> v
    end
  end

  defp prompt_secret(env) do
    if System.get_env(env) do
      info(dim("using #{env} from your environment"))
      "${#{env}}"
    else
      info("#{env} is not set in your environment.")

      case Pepe.TUI.input(
             label: "Paste it now (saved to config), or Enter to use ${#{env}} later:",
             optional: true,
             secret: true
           ) do
        blank when blank in [nil, ""] -> "${#{env}}"
        v -> v
      end
    end
  end

  defp presence(""), do: nil
  defp presence(v), do: v

  # Fetch the provider's model catalog (needs Req running). Carries the resolved
  # `api` so subscription endpoints (Codex/Responses) use the right discovery.
  defp fetch_models(base_url, api_key) do
    {:ok, _} = Application.ensure_all_started(:req)

    probe = %Model{
      name: "_probe",
      base_url: base_url,
      api_key: api_key,
      api: api_for(base_url),
      model: nil
    }

    if api_key && Pepe.Config.interpolate(api_key) in [nil, ""] do
      info(dim("note: api key #{api_key} resolves to empty - export the env var, or this may 401"))
    end

    Pepe.LLM.list_models(probe)
  end

  # Step 3: "Loading available models" -> "Default model" picker. Tries the live
  # catalog first (including the Codex subscription's own /models endpoint); if
  # that returns nothing, falls back to a curated list, then to manual entry.
  defp pick_model(base_url, api_key) do
    info(dim("Loading available models..."))

    case fetch_models(base_url, api_key) do
      {:ok, [_ | _] = ids} ->
        choose_model(ids)

      _ ->
        case curated_models(base_url) do
          [_ | _] = ids ->
            choose_model(ids)

          [] ->
            info(dim("This provider doesn't list models - enter the model id."))
            prompt_model_id()
        end
    end
  end

  # Curated fallback model ids declared on the auth method whose endpoint matches.
  defp curated_models(base_url) do
    auth_methods()
    |> Enum.find_value([], fn method ->
      if method[:base_url] == base_url, do: method[:models]
    end)
  end

  # The API protocol for an endpoint (e.g. "openai-responses" for Codex), defaults
  # to OpenAI Chat Completions.
  defp api_for(base_url) do
    auth_methods()
    |> Enum.find_value("openai-completions", fn method ->
      if method[:base_url] == base_url, do: method[:api]
    end)
  end

  defp auth_methods, do: Enum.flat_map(Pepe.Providers.all(), &(&1[:auth] || []))

  defp choose_model(ids) do
    # Long catalogs (OpenRouter has 300+) get an optional substring filter before
    # the picker so the numbered list stays navigable.
    ids = if Enum.count_until(ids, 21) > 20, do: filter_ids(ids), else: ids
    Pepe.TUI.select(ids, label: bold("Select the default model:"))
  end

  defp filter_ids(ids) do
    case Pepe.TUI.input(label: "Filter models (substring, blank for all):", optional: true) do
      blank when blank in [nil, ""] -> ids
      filter -> apply_filter(ids, filter)
    end
  end

  defp apply_filter(ids, filter) do
    down = String.downcase(filter)

    case Enum.filter(ids, &String.contains?(String.downcase(&1), down)) do
      [] -> ids
      filtered -> filtered
    end
  end

  defp prompt_model_id do
    case Pepe.TUI.input(label: "Type the model id:", optional: true) do
      blank when blank in [nil, ""] -> nil
      id -> id
    end
  end

  defp describe({:http_error, status, _body}), do: "HTTP #{status}"
  defp describe(reason), do: inspect(reason)

  ###
  ### agent
  ###

  ###
  ### usage / billing
  ###

  @granularity_atoms %{
    "hour" => :hour,
    "day" => :day,
    "week" => :week,
    "month" => :month,
    "year" => :year
  }

  defp usage_cmd(["prices" | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [refresh: :boolean])

    if opts[:refresh] do
      info("fetching current prices from OpenRouter + LiteLLM...")

      case Pepe.Pricing.refresh() do
        {:ok, n} -> ok("cached #{n} model prices")
        {:error, reason} -> error("couldn't refresh prices: #{inspect(reason)}")
      end
    end

    case Pepe.Pricing.cache_info() do
      nil ->
        info(
          "no live price cache yet - using built-in seed prices.\n" <>
            "  refresh: mix pepe usage prices --refresh"
        )

      %{fetched_at: at, count: c} ->
        info("#{c} live prices cached, refreshed #{local_datetime(at)}")
    end
  end

  defp usage_cmd(["export" | rest]) do
    {opts, _} =
      OptionParser.parse!(rest,
        strict: [project: :string, month: :string, format: :string, output: :string]
      )

    cond do
      is_nil(opts[:project]) ->
        error("--project is required, e.g. mix pepe usage export --project acme")

      not Config.project_exists?(opts[:project]) ->
        error("unknown project: #{opts[:project]}")

      true ->
        inv = Pepe.Usage.invoice(opts[:project], month: opts[:month])

        {body, ext} =
          if opts[:format] == "csv",
            do: {Pepe.Usage.Invoice.to_csv(inv), "csv"},
            else: {Pepe.Usage.Invoice.to_markdown(inv), "md"}

        case opts[:output] do
          nil ->
            puts(body)

          path ->
            File.write!(path, body)
            ok("wrote #{ext} invoice for #{opts[:project]} #{inv.period.label} -> #{path}")
        end
    end
  end

  # `usage runs` - the same money, grouped by the message that spent it rather than by the
  # clock. One inbound message is often several model calls (answer, tool, answer again), and
  # the per-cycle report cannot show that: it only ever sees the calls.
  defp usage_cmd(["runs" | rest]) do
    {opts, args} =
      OptionParser.parse!(rest, strict: [project: :string, agent: :string, source: :string, session: :string, limit: :integer])

    case args do
      [id | _] -> print_run(opts[:project] || :all, id)
      [] -> print_runs(opts)
    end
  end

  defp usage_cmd(["help"]), do: usage_help()

  defp usage_cmd(rest) do
    {opts, _} =
      OptionParser.parse!(rest,
        strict: [project: :string, granularity: :string, limit: :integer]
      )

    case @granularity_atoms[opts[:granularity] || "month"] do
      nil ->
        error("unknown cycle: #{opts[:granularity]} (use hour|day|week|month|year)")

      gran ->
        scope = opts[:project] || :all
        s = Pepe.Usage.summary(scope, gran, limit: opts[:limit] || 24)
        print_usage(s, scope)
    end
  end

  defp print_runs(opts) do
    scope = opts[:project] || :all

    filters =
      [agent: opts[:agent], source: opts[:source], session: opts[:session], limit: opts[:limit] || 20]
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)

    runs = Pepe.Usage.Runs.list(scope, filters)
    money = run_money(scope, runs)
    currency = Config.currency()

    puts("#{bold("runs")}, #{if scope == :all, do: "all scopes", else: scope}, #{currency}\n")

    if runs == [] do
      info("no runs recorded yet for this scope.")
    else
      Enum.each(runs, &print_run_line(&1, Map.get(money, &1["id"]), currency))
      puts("\n#{dim("one run's breakdown: mix pepe usage runs <id>")}")
    end
  end

  defp print_run_line(run, totals, currency) do
    tools = if run["tools"] == [], do: dim("no tools"), else: Enum.join(Enum.uniq(run["tools"]), ",")
    calls = if totals, do: totals.count, else: 0

    puts(
      "  #{bold(run["id"])}  #{local_datetime(run["at"])}  #{String.pad_trailing(to_string(run["agent"]), 18)} " <>
        "#{String.pad_leading("#{calls} calls", 9)}  " <>
        "#{String.pad_leading(fmt_money(if(totals, do: totals.billable, else: 0.0), currency), 12)}  " <>
        "#{run["source"] || "-"}, #{tools}"
    )
  end

  defp print_run(scope, id) do
    case Pepe.Usage.Runs.get(scope, id) do
      nil ->
        error("no run with id #{id}#{if scope == :all, do: "", else: " in #{scope}"}")

      run ->
        currency = Config.currency()
        entries = scope |> Pepe.Usage.Log.entries_for_run(run["id"]) |> Pepe.Usage.price_entries()

        puts("#{bold("run #{run["id"]}")}, #{run["project"]}, #{local_datetime(run["at"])}\n")
        puts("  agent    #{run["agent"]}")
        puts("  source   #{run["source"] || "-"}#{if run["session"], do: ", #{run["session"]}", else: ""}")
        puts("  outcome  #{run["outcome"] || "-"} in #{run["ms"] || 0}ms")
        puts("  tools    #{if run["tools"] == [], do: "none", else: Enum.join(run["tools"], " → ")}")

        puts("\n#{bold("model calls")} #{dim("(each one re-sends the context the last tool result grew)")}")
        Enum.each(entries, &print_run_call(&1, currency))

        totals = sum_priced(entries)

        puts(
          "\n  #{bold(String.pad_trailing("TOTAL", 24))} #{String.pad_leading(fmt_tok(totals.total), 10)} tok  " <>
            "cost #{String.pad_leading(fmt_money(totals.cost, currency), 12)}  " <>
            "bill #{String.pad_leading(fmt_money(totals.billable, currency), 12)}"
        )
    end
  end

  defp print_run_call(entry, currency) do
    cached = if (entry["cached"] || 0) > 0, do: dim(" #{fmt_tok(entry["cached"])} cached"), else: ""

    puts(
      "  #{String.pad_trailing(to_string(entry["model"]), 24)} " <>
        "#{String.pad_leading(fmt_tok(entry["in"] + entry["out"]), 10)} tok  " <>
        "cost #{String.pad_leading(fmt_money(entry["cost"], currency), 12)}  " <>
        "bill #{String.pad_leading(fmt_money(entry["billable"], currency), 12)}#{cached}"
    )
  end

  # {run id => summed money}, for a whole page of runs in one ledger read.
  defp run_money(scope, runs) do
    scope
    |> Pepe.Usage.Log.entries_for_runs(Enum.map(runs, & &1["id"]))
    |> Pepe.Usage.price_entries()
    |> Enum.group_by(& &1["run_id"])
    |> Map.new(fn {run_id, entries} -> {run_id, sum_priced(entries)} end)
  end

  defp sum_priced(entries) do
    Enum.reduce(entries, %{count: 0, total: 0, cost: 0.0, billable: 0.0}, fn e, acc ->
      %{
        count: acc.count + 1,
        total: acc.total + e["in"] + e["out"],
        cost: acc.cost + e["cost"],
        billable: acc.billable + e["billable"]
      }
    end)
  end

  defp print_usage(s, scope) do
    label = if scope == :all, do: "all scopes", else: scope
    puts("#{bold("usage")}, #{label}, by #{s.granularity}, #{s.currency}\n")

    if s.buckets == [] do
      info("no usage recorded yet for this scope.")
    else
      Enum.each(s.buckets, fn b ->
        puts(
          "  #{String.pad_trailing(b.key, 18)} " <>
            "#{String.pad_leading(fmt_tok(b.total), 10)} tok  " <>
            "cost #{String.pad_leading(fmt_money(b.cost, s.currency), 12)}  " <>
            "bill #{String.pad_leading(fmt_money(b.billable, s.currency), 12)}" <>
            cache_note(b)
        )
      end)

      t = s.totals

      puts(
        "\n  #{bold(String.pad_trailing("TOTAL", 18))} " <>
          "#{String.pad_leading(fmt_tok(t.total), 10)} tok  " <>
          "cost #{String.pad_leading(fmt_money(t.cost, s.currency), 12)}  " <>
          "bill #{String.pad_leading(fmt_money(t.billable, s.currency), 12)}" <>
          cache_note(t)
      )
    end

    if scope == :all and s.by_project != [] do
      puts("\n#{bold("by project")}")
      Enum.each(s.by_project, &print_project_line(&1, s.currency))
    end
  end

  # How much of the input came from the provider's prompt cache, so a large token count reads
  # as what it is: mostly re-reads billed at the cache rate, not fresh input.
  defp cache_note(%{cached: cached, in: input}) when cached > 0 and input > 0,
    do: dim("  (#{round(cached * 100 / input)}% of input cached)")

  defp cache_note(_), do: ""

  defp print_project_line(c, currency) do
    markup = if c.markup != 1.0, do: " (×#{c.markup})", else: ""

    puts(
      "  #{String.pad_trailing(c.key, 16)} " <>
        "cost #{String.pad_leading(fmt_money(c.cost, currency), 12)}  " <>
        "bill #{String.pad_leading(fmt_money(c.billable, currency), 12)}#{markup}"
    )
  end

  defp fmt_tok(n) when n >= 1_000_000, do: "#{Float.round(n / 1_000_000, 1)}M"
  defp fmt_tok(n) when n >= 1_000, do: "#{Float.round(n / 1_000, 1)}K"
  defp fmt_tok(n), do: Integer.to_string(n)

  defp fmt_money(amount, currency),
    do: "#{currency} #{:erlang.float_to_binary(amount / 1, decimals: 2)}"

  # `traces` - list recent agent runs, or replay one by id.
  defp traces_cmd(["help"]), do: traces_help()

  defp traces_cmd(rest) do
    {opts, args} = OptionParser.parse!(rest, strict: [project: :string, limit: :integer])
    scope = opts[:project] || :all

    case args do
      [id] -> print_trace(find_trace(scope, id))
      [] -> print_trace_list(scope, opts[:limit] || 30)
      _ -> error("usage: mix pepe traces [--project NAME] [--limit N] [ID]")
    end
  end

  defp print_trace_list(scope, limit) do
    scopes = if scope == :all, do: Pepe.Trace.scopes(), else: [to_string(scope)]

    traces =
      scopes
      |> Enum.flat_map(fn s -> Enum.map(Pepe.Trace.recent(s, limit), &Map.put(&1, "scope", s)) end)
      |> Enum.sort_by(& &1["at"], :desc)
      |> Enum.take(limit)

    label = if scope == :all, do: "all scopes", else: scope
    puts("#{bold("traces")}, #{label}\n")

    if traces == [] do
      info("no runs recorded yet.")
    else
      Enum.each(traces, &print_trace_line/1)

      puts("\n#{dim("replay one: mix pepe traces ID")}")
    end
  end

  defp print_trace_line(t) do
    kind = get_in(t, ["outcome", "kind"]) || "?"

    mark =
      case kind do
        "error" -> red("✗")
        "interrupted" -> red("!")
        "running" -> yellow("…")
        _ -> green("✓")
      end

    puts(
      "  #{mark} #{dim(t["id"])}  #{String.pad_trailing(t["agent"], 20)} " <>
        "#{String.pad_leading("#{t["ms"]}ms", 8)}  #{dim(Enum.join(t["tools"] || [], ","))}"
    )
  end

  defp find_trace(:all, id) do
    Enum.find_value(Pepe.Trace.scopes(), fn s -> Pepe.Trace.get(s, id) end)
  end

  defp find_trace(scope, id), do: Pepe.Trace.get(to_string(scope), id)

  defp print_trace(nil), do: error("no trace with that id.")

  defp print_trace(t) do
    puts("#{bold(t["agent"])}  #{dim("#{t["ms"]}ms")}  #{trace_outcome(t["outcome"])}")
    if t["session"], do: puts(dim("session: #{t["session"]}"))
    if t["prompt"], do: puts("\n#{bold("prompt")}\n  #{t["prompt"]}")
    puts("")

    Enum.each(t["events"] || [], &print_trace_event/1)
  end

  defp print_trace_event(%{"t" => "tool_call"} = ev),
    do: puts("  #{yellow("→")} #{bold(ev["name"])} #{dim(ev["args"] || "")}")

  defp print_trace_event(%{"t" => "tool_result"} = ev), do: puts("    #{dim(clip_line(ev["out"]))}")

  defp print_trace_event(%{"t" => "tool_denied"} = ev),
    do: puts("  #{red("⨯")} #{ev["name"]} #{dim("blocked")}")

  defp print_trace_event(%{"t" => "assistant"} = ev), do: puts("  #{green("•")} #{ev["text"]}")

  defp print_trace_event(%{"t" => "failover"} = ev),
    do: puts("  #{dim("failover #{ev["from"]} → #{ev["to"]}")}")

  defp print_trace_event(%{"t" => "usage"} = ev),
    do: puts("  #{dim("#{ev["model"]}: in #{ev["in"]} / out #{ev["out"]} tok")}")

  defp print_trace_event(%{"t" => "error"} = ev), do: puts("  #{red("!")} #{ev["reason"]}")
  defp print_trace_event(_ev), do: :ok

  defp trace_outcome(%{"kind" => "error", "reason" => r}), do: red("error: #{r}")
  defp trace_outcome(%{"kind" => "ok"}), do: green("ok")
  defp trace_outcome(_), do: dim("?")

  ###
  ### flow (promote a proven trace sequence into a replayable script)
  ###

  defp flow_cmd(["help"]), do: flow_help()

  defp flow_cmd(["list" | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [agent: :string])

    case opts[:agent] do
      nil ->
        error("usage: mix pepe flow list --agent NAME")

      agent ->
        case Pepe.Flow.for_agent(agent) do
          [] -> info("no flows for #{agent} yet. promote one: mix pepe flow promote NAME --agent #{agent} --from ID1,ID2")
          flows -> Enum.each(flows, &print_flow_line/1)
        end
    end
  end

  defp flow_cmd(["promote", name | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [agent: :string, from: :string, overwrite: :boolean])
    trace_ids = (opts[:from] || "") |> String.split(",", trim: true) |> Enum.map(&String.trim/1)

    case {opts[:agent], trace_ids} do
      {nil, _} ->
        error("usage: mix pepe flow promote NAME --agent AGENT --from ID1,ID2[,...] [--overwrite]")

      {agent, [_, _ | _] = ids} ->
        case Pepe.Flow.promote_from_traces(name, agent, ids, overwrite: opts[:overwrite] == true) do
          {:ok, flow} ->
            ok("promoted #{green(name)} for #{agent}: #{length(flow["steps"])} step(s)")
            Enum.each(flow["steps"], &puts("  → #{&1["tool"]} #{dim(&1["args"] || "")}"))

          {:error, reason} ->
            error("could not promote: #{describe_flow_error(reason)}")
        end

      _ ->
        error("--from needs at least 2 trace ids, comma-separated (a single run proves nothing about reliability)")
    end
  end

  defp flow_cmd(["show", agent, name | _]) do
    case Pepe.Flow.get(agent, name) do
      nil ->
        error("no flow #{name} for #{agent}")

      flow ->
        puts("#{bold(flow["name"])}  #{dim(flow["agent"])}")
        puts(dim("promoted from: #{Enum.join(flow["source_trace_ids"], ", ")}"))
        if flow["last_run"], do: puts(dim("last run: #{local_datetime(flow["last_run"])} - #{flow["last_result"]}"))
        puts("")
        Enum.each(flow["steps"], &puts("  → #{&1["tool"]} #{dim(&1["args"] || "")}"))
    end
  end

  defp flow_cmd(["remove", agent, name | _]) do
    case Pepe.Flow.get(agent, name) do
      nil ->
        error("no flow #{name} for #{agent}")

      _ ->
        Pepe.Flow.delete(agent, name)
        ok("removed #{name} for #{agent}")
    end
  end

  defp flow_cmd(["schedule", agent, name | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [schedule: :string, timezone: :string, deliver: :string])

    with {:ok, flow} <- flow_or_error(agent, name),
         {:ok, schedule} <- require_opt(opts, :schedule),
         {:ok, _} <- Pepe.Cron.parse(schedule) do
      cron = %Pepe.Config.Cron{
        id: cron_id(name),
        name: name,
        agent: agent,
        kind: "flow",
        flow: flow["name"],
        schedule: schedule,
        timezone: opts[:timezone] || Config.default_timezone(),
        deliver: opts[:deliver] || "none",
        enabled: true
      }

      Config.put_cron(cron)
      ok("scheduled flow #{green(name)} for #{agent}: #{green(cron.id)} (#{schedule})")
    else
      {:error, :missing, key} -> error("flow schedule needs --#{key}")
      {:error, :no_such_flow} -> error("no flow #{name} for #{agent} - promote it first")
      {:error, msg} -> error("invalid --schedule: #{msg}")
    end
  end

  defp flow_cmd(["run", agent, name | _]) do
    case Pepe.Flow.get(agent, name) do
      nil ->
        error("no flow #{name} for #{agent}")

      flow ->
        case Pepe.Flow.run(flow) do
          {:ok, results} ->
            ok("ran #{name}: #{length(results)} step(s) completed")

          {:error, reason} ->
            error("flow stopped: #{describe_flow_error(reason)}")
        end
    end
  end

  defp flow_cmd(_), do: flow_help()

  defp flow_or_error(agent, name) do
    case Pepe.Flow.get(agent, name) do
      nil -> {:error, :no_such_flow}
      flow -> {:ok, flow}
    end
  end

  defp flow_help do
    info("""
    mix pepe flow - promote a proven, repeated tool-call sequence into a script that
    replays without calling the model. See lib/pepe/flow.ex's moduledoc for the design.

      list --agent AGENT                              list an agent's flows
      promote NAME --agent AGENT --from ID1,ID2[,...] [--overwrite]
                                                         promote 2+ identical traces (see `mix pepe traces`)
      show AGENT NAME                                   the steps a flow replays
      remove AGENT NAME
      run AGENT NAME                                    replay it now
      schedule AGENT NAME --schedule "..." [--timezone TZ] [--deliver ...]
                                                         run it on a schedule (a cron of kind "flow")

    A flow only replays a step whose tool is already in the agent's own auto_approve -
    there is nobody watching a flow run to ask, same as any other unattended surface.
    """)
  end

  ### graph (Pepe.Graph - see its moduledoc for the node/edge shape)

  defp graph_cmd(["help"]), do: graph_help()

  defp graph_cmd(["list" | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [agent: :string])

    case opts[:agent] do
      nil ->
        error("usage: mix pepe graph list --agent NAME")

      agent ->
        case Pepe.Graph.for_agent(agent) do
          [] -> info("no graphs for #{agent} yet. mix pepe graph import FILE.json")
          graphs -> Enum.each(graphs, &print_graph_line/1)
        end
    end
  end

  defp graph_cmd(["import", file | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [overwrite: :boolean])

    with {:ok, raw} <- File.read(file),
         {:ok, definition} <- Jason.decode(raw) do
      case Pepe.Graph.import(definition, overwrite: opts[:overwrite] == true) do
        {:ok, saved} ->
          ok("saved #{green(saved["name"])} for #{saved["agent"]}: #{length(saved["nodes"])} node(s), entry #{saved["entry"]}")

        {:error, :already_exists} ->
          error("#{definition["name"]} already exists for #{definition["agent"]} - pass --overwrite to replace it")

        {:error, {:invalid, problems}} ->
          error("invalid graph:")
          Enum.each(problems, &error("  - #{&1}"))
      end
    else
      {:error, :enoent} -> error("no such file: #{file}")
      {:error, %Jason.DecodeError{} = e} -> error("#{file} isn't valid JSON: #{Exception.message(e)}")
      {:error, reason} -> error("could not read #{file}: #{:file.format_error(reason)}")
    end
  end

  defp graph_cmd(["show", agent, name | _]) do
    case Pepe.Graph.get(agent, name) do
      nil ->
        error("no graph #{name} for #{agent}")

      graph ->
        puts("#{bold(graph["name"])}  #{dim(graph["agent"])}  entry: #{graph["entry"]}  max_steps: #{graph["max_steps"]}")
        puts("")
        Enum.each(graph["nodes"], &print_graph_node/1)
    end
  end

  defp graph_cmd(["remove", agent, name | _]) do
    case Pepe.Graph.delete(agent, name) do
      :ok -> ok("removed #{name} for #{agent}")
      {:error, :not_found} -> error("no graph #{name} for #{agent}")
    end
  end

  defp graph_cmd(["run", agent, name | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [input: :string])

    case Pepe.Graph.run(agent, name, opts[:input], source: "cli") do
      {:ok, run} -> print_graph_run_outcome(run)
      {:error, :not_found} -> error("no graph #{name} for #{agent}")
    end
  end

  defp graph_cmd(["resume", run_id, reply | _]) do
    case Pepe.Graph.resume(run_id, reply) do
      {:ok, run} -> print_graph_run_outcome(run)
      {:error, :not_found} -> error("no run #{run_id}")
      {:error, {:already, status}} -> error("run #{run_id} is already #{status}, not waiting_human")
    end
  end

  defp graph_cmd(["runs" | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [agent: :string, limit: :integer])

    case Pepe.Graph.runs(agent: opts[:agent], limit: opts[:limit] || 20) do
      [] -> info("no graph runs yet.")
      runs -> Enum.each(runs, &print_graph_run_line/1)
    end
  end

  defp graph_cmd(["inspect", run_id | _]) do
    case Pepe.Graph.get_run(run_id) do
      nil ->
        error("no run #{run_id}")

      run ->
        puts("#{bold(run["id"])}  #{run["graph_name"]}  #{status_label(run)}")
        puts(dim("current node: #{run["current_node"]}  steps: #{run["steps_taken"]}/#{run["max_steps"]}"))
        if run["error"], do: error(run["error"])
        puts("")
        Enum.each(run["history"], &print_graph_history_line/1)
        puts("")
        puts(dim("state: #{Jason.encode!(run["state"])}"))
    end
  end

  defp graph_cmd(["schedule", agent, name | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [schedule: :string, timezone: :string, deliver: :string])

    with {:ok, graph} <- graph_or_error(agent, name),
         {:ok, schedule} <- require_opt(opts, :schedule),
         {:ok, _} <- Pepe.Cron.parse(schedule) do
      cron = %Pepe.Config.Cron{
        id: cron_id(name),
        name: name,
        agent: agent,
        kind: "graph",
        graph: graph["name"],
        schedule: schedule,
        timezone: opts[:timezone] || Config.default_timezone(),
        deliver: opts[:deliver] || "none",
        enabled: true
      }

      Config.put_cron(cron)
      ok("scheduled graph #{green(name)} for #{agent}: #{green(cron.id)} (#{schedule})")
    else
      {:error, :missing, key} -> error("graph schedule needs --#{key}")
      {:error, :no_such_graph} -> error("no graph #{name} for #{agent} - import it first")
      {:error, msg} -> error("invalid --schedule: #{msg}")
    end
  end

  defp graph_cmd(_), do: graph_help()

  defp graph_or_error(agent, name) do
    case Pepe.Graph.get(agent, name) do
      nil -> {:error, :no_such_graph}
      graph -> {:ok, graph}
    end
  end

  defp print_graph_line(g), do: puts("#{bold(g["name"])}  #{dim(g["agent"])}  entry: #{g["entry"]}  #{length(g["nodes"])} node(s)")

  defp print_graph_node(node) do
    target =
      cond do
        node["verdicts"] -> inspect(node["verdicts"])
        node["next"] -> node["next"]
        true -> "(terminal)"
      end

    puts("  #{node["id"]} (#{node["type"]}) → #{target}")
  end

  defp status_label(%{"status" => "waiting_human"}), do: yellow("waiting_human")
  defp status_label(%{"status" => "done"}), do: green("done")
  defp status_label(%{"status" => "failed"}), do: red("failed")
  defp status_label(%{"status" => status}), do: status

  defp print_graph_run_line(r) do
    stale = if Pepe.Graph.stale?(r), do: dim(" (stale)"), else: ""
    puts("#{r["id"]}  #{r["graph_name"]}  #{status_label(r)}#{stale}  #{r["steps_taken"]}/#{r["max_steps"]} steps")
  end

  defp print_graph_history_line(h) do
    verdict = if h["verdict"], do: " [#{h["verdict"]}]", else: ""
    puts("  #{h["node"]} (visit #{h["visit"]}) → #{h["next"] || "(pending)"}#{verdict}")
  end

  defp print_graph_run_outcome(%{"status" => "waiting_human"} = run) do
    asked = run["history"] |> List.last() |> Map.get("asked", "")
    ok("run #{green(run["id"])} is waiting_human at #{run["current_node"]}")
    puts(asked)
    puts(dim("resolve with: mix pepe graph resume #{run["id"]} \"...\""))
  end

  defp print_graph_run_outcome(%{"status" => "done"} = run) do
    ok("run #{green(run["id"])} done")
    puts(String.slice(to_string(Map.get(run["state"], run["current_node"], "")), 0, 600))
  end

  defp print_graph_run_outcome(%{"status" => "failed"} = run) do
    error("run #{run["id"]} failed: #{run["error"]}")
  end

  defp graph_help do
    info("""
    mix pepe graph - nodes and edges with shared state across separate model calls, a
    verifier that can send the flow back to an earlier node, and a node that pauses for
    a human. See lib/pepe/graph.ex's moduledoc for the node/edge JSON shape.

      list --agent AGENT                        list an agent's graphs
      import FILE.json [--overwrite]            validate and save a graph definition
      show AGENT NAME                           its nodes and edges
      remove AGENT NAME                         (past runs of it are kept)
      run AGENT NAME [--input TEXT]             start a run
      resume RUN_ID "reply"                     answer a run paused at a human node
      runs [--agent AGENT] [--limit N]          recent runs and their status
      inspect RUN_ID                            one run's per-node history and state
      schedule AGENT NAME --schedule "..." [--timezone TZ] [--deliver ...]
                                                   run it on a schedule (a cron of kind "graph")

    A graph node runs through the same real permission gate a normal turn does. On an
    unattended surface, a risky "tool" node step is still parked as a pending approval
    for the record (mix pepe approvals list) - but the run itself does not wait for it:
    it fails right there as soon as the gate refuses, since nothing keeps a run paused
    for a later answer the way a "human" node does. Approving that parked request later
    replays the one tool call in isolation; it does not resume the graph run, which has
    already finished.
    """)
  end

  ### browser (host-level help for the `browser` agent tool - see Pepe.Browser.Fetcher)

  defp browser_cmd(["install"]) do
    case Pepe.Browser.SystemDeps.detect() do
      {manager, candidates} ->
        needs_sudo? = not Pepe.Browser.SystemDeps.root?()
        shown = Enum.map_join(candidates, "\n    ", &command_line(&1, needs_sudo?))
        info("Detected #{manager}. Installing a browser the `browser` tool can drive:\n")
        info("    #{shown}\n")
        if match?([_, _ | _], candidates), do: info("(tries each in order until one works - the package name differs by distro)\n")
        if needs_sudo?, do: info("(enter your password if prompted)\n")

        case Pepe.Browser.SystemDeps.install(candidates) do
          :ok ->
            info("\nDone - the browser tool finds it automatically now, no further configuration needed.")

          {:error, status} ->
            error("\n#{manager} exited with status #{status} - see its output above for why.")
        end

      :not_found ->
        browser_install_not_found_message(:os.type())
    end
  end

  defp browser_cmd(_), do: browser_help()

  defp command_line(cmd, needs_sudo?), do: if(needs_sudo?, do: "sudo " <> Enum.join(cmd, " "), else: Enum.join(cmd, " "))

  # A downloaded browser links against Chrome for Testing's own bundled pieces plus
  # whatever the OS itself always provides (macOS frameworks, Windows DLLs) - never
  # anything installed separately through a package manager the way Linux's shared
  # libraries are - so there is nothing this command could install on either OS, and
  # nothing it needs to: `browser` already downloads and launches on its own there.
  defp browser_install_not_found_message({:unix, :darwin}) do
    info("""
    Nothing to install here - macOS already has everything a downloaded browser
    needs to run. The `browser` tool downloads one automatically the first time
    it's used, and just works.

    If it still doesn't (an unusual setup, or you'd rather point it at a specific
    browser), set PEPE_CHROME_BINARY to that browser's executable path.
    """)
  end

  defp browser_install_not_found_message({:win32, _}) do
    info("""
    Nothing to install here - Windows already has everything a downloaded browser
    needs to run. The `browser` tool downloads one automatically the first time
    it's used, and just works.

    If it still doesn't (an unusual setup, or you'd rather point it at a specific
    browser), set PEPE_CHROME_BINARY to that browser's executable path.
    """)
  end

  defp browser_install_not_found_message(_linux_or_other) do
    info("""
    Couldn't detect a known Linux package manager (apt-get/dnf/yum/pacman/apk/zypper).

    Install Chrome, Chromium, Edge, or Brave yourself and make sure it's on PATH,
    or set PEPE_CHROME_BINARY to its executable path.
    """)
  end

  defp browser_help do
    info("""
    mix pepe browser install - detect this Linux host's package manager and install a
    browser the `browser` agent tool can drive.

    Not needed on macOS or Windows (a downloaded browser links against what the OS
    already provides there), and not needed in the official Docker image either (it
    already ships what a downloaded browser needs to launch) - this is for a Linux
    host running Pepe directly, outside a container, where that isn't guaranteed.
    Runs the install for real (with `sudo` if not already root) - you already asked
    for exactly this by running the command, the same as if you'd typed the package
    manager invocation yourself.
    """)
  end

  defp print_flow_line(f) do
    last = if f["last_run"], do: "#{dim(f["last_result"])} #{dim(local_datetime(f["last_run"]))}", else: dim("never run")
    puts("  #{bold(f["name"])}  #{dim("#{length(f["steps"])} step(s)")}  #{last}")
  end

  defp describe_flow_error(:trace_not_found), do: "one of those trace ids doesn't exist"
  defp describe_flow_error(:unknown_agent), do: "unknown agent"
  defp describe_flow_error(:already_exists), do: "a flow with that name already exists - pass --overwrite to replace it"
  defp describe_flow_error(:need_at_least_two_traces), do: "need at least 2 trace ids"
  defp describe_flow_error(:no_tool_calls), do: "those traces made no tool calls - nothing to promote"

  defp describe_flow_error(:traces_dont_match),
    do:
      "those traces didn't make the exact same tool calls, in the same order, with the same arguments - flows only replay identical sequences (see mix pepe flow help)"

  defp describe_flow_error(:trace_wrong_agent),
    do: "those traces weren't all made by this agent - a flow only replays what its own agent proved"

  defp describe_flow_error(:trace_not_clean),
    do:
      "one of those traces didn't fully succeed (a denied or failed tool call, or a step whose arguments were too long to record in full) - only clean traces can be promoted"

  defp describe_flow_error({:denied, tool}), do: "#{tool} isn't in this agent's auto_approve - nobody is here to ask while a flow runs"
  defp describe_flow_error({:denied, tool, reason}), do: "#{tool} refused: #{reason}"
  defp describe_flow_error({:step_failed, tool, out}), do: "#{tool} failed, so the flow stopped here: #{out}"
  defp describe_flow_error(other), do: inspect(other)

  defp clip_line(nil), do: ""

  defp clip_line(s) do
    s = s |> to_string() |> String.replace("\n", " ")
    if String.length(s) > 120, do: String.slice(s, 0, 120) <> " ...", else: s
  end

  # `checkpoints` - the file states the agent's tools saved before changing a file, which
  # `/rewind` puts back. They prune themselves (see Pepe.Checkpoints.Retention); this is the
  # operator's view of what is held, and a way to cut it short.
  defp checkpoints_cmd([]), do: checkpoints_cmd(["status"])
  defp checkpoints_cmd(["help"]), do: checkpoints_help()

  defp checkpoints_cmd(["status"]) do
    status = Pepe.Checkpoints.Retention.status()
    puts("#{bold("checkpoints")}\n")
    puts("  held:      #{format_bytes(status.bytes)} (limit #{format_bytes(Pepe.Checkpoints.Retention.max_bytes())})")
    puts("  records:   #{status.records} file changes across #{status.scopes} folders")
    puts("  sessions:  #{status.sessions} with a turn history")
    puts("  kept for:  #{Pepe.Checkpoints.Retention.max_age_days()} days")
    if status.oldest, do: puts("  oldest:    #{status.oldest |> DateTime.from_unix!(:microsecond) |> Calendar.strftime("%Y-%m-%d %H:%M")}")
    puts("\n#{dim("clean up now: mix pepe checkpoints prune | delete all: mix pepe checkpoints clear")}")
  end

  defp checkpoints_cmd(["prune"]) do
    result = Pepe.Checkpoints.Retention.prune()
    ok("pruned #{result.records} old records and #{result.blobs} unused copies, freed #{format_bytes(result.bytes)}")
  end

  defp checkpoints_cmd(["clear"]) do
    freed = Pepe.Checkpoints.Retention.clear()
    ok("deleted every checkpoint (#{format_bytes(freed)}). /rewind can no longer put files back for earlier turns.")
  end

  defp checkpoints_cmd(_), do: error("usage: mix pepe checkpoints [status|prune|clear]")

  defp checkpoints_help do
    puts("""
    #{bold("mix pepe checkpoints")} - the saved file states behind /rewind

      checkpoints [status]   what is held, how big, how old
      checkpoints prune      drop what is past its age or the size limit now
      checkpoints clear      delete all of it

    Before an agent's write_file, edit_file or move_file changes a file, the file's earlier
    content is saved here so /rewind can put it back. They are pruned on their own: kept
    #{Pepe.Checkpoints.Retention.max_age_days()} days, at most #{format_bytes(Pepe.Checkpoints.Retention.max_bytes())}. Turn it off for an
    agent with `--no-checkpoints` (mix pepe agent add) or on its page in the dashboard.
    """)
  end

  defp format_bytes(bytes) when bytes < 1024, do: "#{bytes} B"
  defp format_bytes(bytes) when bytes < 1024 * 1024, do: "#{Float.round(bytes / 1024, 1)} KiB"
  defp format_bytes(bytes), do: "#{Float.round(bytes / (1024 * 1024), 1)} MiB"

  defp traces_help do
    puts("""
    #{bold("mix pepe traces")} - inspect and replay recent agent runs

      traces [--project NAME] [--limit N]   list recent runs (any surface)
      traces ID                             replay one run step by step

    Every run is recorded under <PEPE_HOME>/data/traces; the dashboard has the same
    view under Traces.
    """)
  end

  # `plugin` - install/list/remove user plugins (`.exs` under <PEPE_HOME>/plugins).
  defp plugin_cmd(["help"]), do: plugin_help()
  defp plugin_cmd([]), do: plugin_list()
  defp plugin_cmd(["list"]), do: plugin_list()

  defp plugin_cmd(["install" | rest]) do
    {opts, args, _} = OptionParser.parse(rest, strict: [force: :boolean])

    case args do
      [src] -> plugin_install(src, force: opts[:force] == true)
      _ -> error("usage: mix pepe plugin install SRC [--force]")
    end
  end

  defp plugin_cmd(["scan", src]) do
    case Pepe.Plugins.scan(src) do
      %{} = scan -> info(Pepe.Skills.Sentinel.report(scan))
      {:error, reason} -> error("scan failed: #{inspect(reason)}")
    end
  end

  defp plugin_cmd(["remove", name]) do
    case Pepe.Plugins.remove(name) do
      {:ok, _} -> ok("removed #{name}")
      {:error, :not_found} -> error("no plugin named #{name}")
    end
  end

  defp plugin_cmd(["route" | rest]), do: plugin_route_cmd(rest)
  defp plugin_cmd(["config", name | rest]), do: plugin_config_cmd(name, rest)
  defp plugin_cmd(["account", name | rest]), do: plugin_account_cmd(name, rest)

  defp plugin_cmd(_),
    do:
      error(
        "usage: mix pepe plugin list|install SRC [--force]|scan SRC|remove NAME|config NAME|account NAME|route list|enable NAME|disable NAME"
      )

  # The settings a plugin declares in its manifest, the same ones the dashboard's Configure
  # dialog edits. A channel is set up per connection instead (`gateway CHANNEL add`).
  defp plugin_config_cmd(name, args) do
    case Pepe.Plugins.config_schema(name) do
      [] ->
        error("#{name} has no settings of its own (or is not installed)")
        info(dim("a channel is set up per connection: mix pepe gateway CHANNEL add NAME"))

      fields ->
        # The names come from the installed plugin's own manifest, never from what was typed.
        switches = Enum.map(fields, &{String.to_atom(&1["key"]), :string})
        plugin_config_change(name, fields, OptionParser.parse(args, strict: switches))
    end
  end

  defp plugin_config_change(name, fields, {[], [], []}), do: show_plugin_config(name, fields)

  defp plugin_config_change(name, fields, {opts, [], []}),
    do: save_plugin_config(name, fields, Map.new(opts, fn {key, value} -> {Atom.to_string(key), value} end))

  defp plugin_config_change(_name, fields, {_opts, extra, invalid}) do
    error("not understood: #{Enum.join(Enum.map(invalid, &elem(&1, 0)) ++ extra, " ")}")
    info("settings: #{Enum.map_join(fields, " ", &("--" <> Pepe.Webhooks.Setup.flag(&1)))}")
  end

  defp show_plugin_config(name, fields) do
    saved = Config.plugin_config(name)
    Enum.each(fields, &show_setting(&1, saved[&1["key"]]))
  end

  defp show_setting(field, value) do
    current = if value in [nil, ""], do: dim("(not set)"), else: shown(field, value)
    info("  --#{Pepe.Webhooks.Setup.flag(field)}  #{current}")
    info(dim("      #{field["label"]}"))
  end

  # An empty value removes the setting.
  defp save_plugin_config(name, fields, changes) do
    warn_about_plaintext(fields, Map.reject(changes, fn {_key, value} -> value == "" end))
    config = name |> Config.plugin_config() |> Map.merge(changes) |> Map.reject(fn {_key, value} -> value == "" end)
    Config.put_plugin_config(name, config)
    ok("#{name} settings saved")
  end

  # Named accounts of a plugin (a second mailbox) and which agents may use them.
  defp plugin_account_cmd(name, args) do
    if Pepe.Plugins.Accounts.supported?(name),
      do: plugin_account(name, args),
      else: error("#{name} does not take several accounts (or is not installed)")
  end

  defp plugin_account(name, args) when args in [[], ["list"]] do
    case Pepe.Plugins.Accounts.list(name) do
      [] -> info("no other #{name} accounts. Add one:\n  mix pepe plugin account #{name} set ACCOUNT --KEY VALUE")
      accounts -> Enum.each(accounts, &show_account(name, &1))
    end
  end

  defp plugin_account(name, ["set", account | rest]) do
    fields = Pepe.Plugins.config_schema(name)
    # The names come from the installed plugin's own manifest, never from what was typed.
    switches = Enum.map(fields, &{String.to_atom(&1["key"]), :string})

    case OptionParser.parse(rest, strict: switches) do
      {opts, [], []} ->
        save_account(name, account, fields, Map.new(opts, fn {key, value} -> {Atom.to_string(key), value} end))

      {_opts, extra, invalid} ->
        error("not understood: #{Enum.join(Enum.map(invalid, &elem(&1, 0)) ++ extra, " ")}")
        info("settings: #{Enum.map_join(fields, " ", &("--" <> Pepe.Webhooks.Setup.flag(&1)))}")
    end
  end

  defp plugin_account(name, ["remove", account]) do
    case Pepe.Plugins.Accounts.delete(name, account) do
      :ok -> ok("removed the #{account} account of #{name}, and every agent's use of it")
      {:error, :unknown_account} -> error("#{name} has no account named #{account}")
    end
  end

  defp plugin_account(name, [verb, account, agent]) when verb in ["allow", "deny"] do
    cond do
      is_nil(Config.get_agent(agent)) ->
        error("no agent named #{agent}")

      verb == "allow" and not Pepe.Plugins.Accounts.grantable?(name, account) ->
        error("#{name} has no account named #{account}")

      true ->
        if verb == "allow",
          do: Config.allow_account(agent, name, account),
          else: Config.deny_account(agent, name, account)

        ok("#{agent} may use: #{granted_line(Config.get_agent(agent), name)}")
    end
  end

  defp plugin_account(name, _args) do
    info("""
    mix pepe plugin account #{name} - the accounts of #{name}, and who may use them

      list                        the accounts besides the default one
      set ACCOUNT --KEY VALUE     add or change one (an empty value removes a setting)
      remove ACCOUNT              delete one
      allow ACCOUNT AGENT         let an agent use it ("default" and "*" for all work too)
      deny ACCOUNT AGENT          take it away

    An agent nobody allowed anything uses the default account only.
    """)
  end

  defp save_account(name, account, fields, changes) do
    case Pepe.Plugins.Accounts.put(name, account, changes) do
      :ok ->
        warn_about_plaintext(fields, Map.reject(changes, fn {_key, value} -> value == "" end))
        ok("#{name} account #{green(account)} saved")
        warn_missing(name, account)
        info(dim("   let an agent use it: mix pepe plugin account #{name} allow #{account} AGENT"))

      {:error, :invalid_name} ->
        error("an account name is lowercase letters, digits, - or _, and not \"default\"")
    end
  end

  # What the account does not borrow from the default one, so it cannot work without it.
  defp warn_missing(name, account) do
    saved = Pepe.Plugins.Accounts.saved(name, account)

    for field <- Pepe.Plugins.Accounts.own_fields(name), saved[field["key"]] in [nil, ""] do
      info(yellow("   still needs --#{Pepe.Webhooks.Setup.flag(field)} (#{field["label"]})"))
    end
  end

  defp show_account(name, account) do
    saved = Pepe.Plugins.Accounts.saved(name, account)
    users = for a <- Config.agents(), account in Pepe.Plugins.Accounts.allowed(name, %{agent: a}), do: a.name
    puts(bold(account))
    Enum.each(Pepe.Plugins.config_schema(name), &show_setting(&1, saved[&1["key"]]))
    puts(dim("  agents: #{if users == [], do: "(none)", else: Enum.join(users, ", ")}"))
  end

  defp granted_line(agent, name) do
    case Pepe.Plugins.Accounts.allowed(name, %{agent: agent}) do
      [] -> "(no #{name} account)"
      accounts -> Enum.join(accounts, ", ")
    end
  end

  defp plugin_route_cmd([]), do: plugin_route_list()
  defp plugin_route_cmd(["list"]), do: plugin_route_list()

  defp plugin_route_cmd(["enable", name]) do
    Pepe.Config.enable_http_route_plugin(name)
    ok("enabled the HTTP route for #{name} - reachable at /plugin-routes/#{name}/...")

    info(
      yellow("note: ") <>
        "this route answers requests from anywhere on the network, not just localhost - " <>
        "it does NOT go through the dashboard's password/loopback gate. Only enable a " <>
        "plugin you trust to handle its own auth (e.g. an OAuth callback's state check)."
    )

    warn_if_unclaimed(name)
  end

  defp plugin_route_cmd(["disable", name]) do
    Pepe.Config.disable_http_route_plugin(name)
    ok("disabled the HTTP route for #{name}")
  end

  defp plugin_route_cmd(_), do: error("usage: mix pepe plugin route list|enable NAME|disable NAME")

  # `NAME` here is a route_prefix/0 value, not necessarily a plugin's own file/package
  # name - the two are usually the same but nothing enforces it, so enabling a name
  # nothing currently claims (a typo, or a plugin whose route_prefix/0 differs from its
  # own name) would otherwise silently do nothing useful. Not a refusal: the plugin might
  # simply not be installed yet, or it might start claiming this prefix later - `enable`
  # is a standing declaration, not a one-time check against what happens to be loaded now.
  defp warn_if_unclaimed(name) do
    unless Enum.any?(Pepe.PluginRoute.status(), &(&1.prefix == name)) do
      info(dim("note: no installed plugin currently claims the route prefix #{inspect(name)} - check `mix pepe plugin route list`"))
    end
  end

  defp plugin_route_list do
    case Pepe.PluginRoute.status() do
      [] ->
        info("No installed plugin claims an HTTP route.")

      routes ->
        info(bold("plugin HTTP routes"))
        Enum.each(routes, &print_plugin_route_line/1)
    end
  end

  defp print_plugin_route_line(%{prefix: prefix, collision?: true}),
    do: info("  #{red(prefix)}  BLOCKED - more than one installed plugin claims this prefix; rename one's route_prefix/0")

  defp print_plugin_route_line(%{prefix: prefix, enabled?: true}), do: info("  #{green(prefix)}  /plugin-routes/#{prefix}/...  enabled")

  defp print_plugin_route_line(%{prefix: prefix}),
    do: info("  #{dim(prefix)}  disabled - enable with: mix pepe plugin route enable #{prefix}")

  defp plugin_install(src, force: force?) do
    case Pepe.Plugins.install(src, force: force?) do
      {:ok, name, scan} ->
        ok("installed #{green(name)} into #{Pepe.Plugins.dir()}")
        if scan.verdict != :safe, do: info(Pepe.Skills.Sentinel.report(scan))
        info(dim("A plugin runs with full access to the app; review what it does before trusting it."))

      {:error, {:unsafe, scan}} ->
        error("refused: the Sentinel flagged this plugin as dangerous.")
        info(Pepe.Skills.Sentinel.report(scan))
        info(dim("If you have reviewed it and trust the source, re-run with --force."))

      {:error, {:wrong_kind, "skill"}} ->
        error("#{src} is a skill on PepeHub, not a plugin - install it with: mix pepe skill install #{src}")

      {:error, :ambiguous} ->
        error("#{src} holds more than one plugin with nothing to tell them apart - point at the one you want directly.")

      {:error, reason} ->
        error("install failed: #{inspect(reason)}")
    end
  end

  defp plugin_list do
    case Pepe.Plugins.packages() do
      [] ->
        info("No plugins installed. Add one: mix pepe plugin install <path|url|tar.gz>")

      pkgs ->
        info(bold("installed plugins") <> dim("  (#{Pepe.Plugins.dir()})"))

        Enum.each(pkgs, &print_plugin_line/1)

        providers = Pepe.Webhooks.providers()
        if providers != [], do: info(dim("\nchannel providers: #{Enum.join(providers, ", ")}"))
    end
  end

  defp print_plugin_line(p) do
    desc = get_in(p.manifest || %{}, ["description"])
    info("  #{green(p.name)} #{dim("(#{p.kind})")}#{if desc, do: dim(" - " <> desc), else: ""}")
  end

  # `migrate` - import an existing setup from another agent runtime.
  defp migrate_cmd(["help"]), do: migrate_help()

  defp migrate_cmd(rest) do
    {opts, args, _} = OptionParser.parse(rest, strict: [from: :string, dry_run: :boolean])

    case args do
      [source] -> run_migrate(source, opts)
      _ -> error("usage: mix pepe migrate #{Enum.join(Pepe.Migrate.sources(), "|")} [--from PATH] [--dry-run]")
    end
  end

  defp run_migrate(source, opts) do
    case Pepe.Migrate.run(source, from: opts[:from], dry_run: opts[:dry_run] == true) do
      {:ok, report} ->
        print_migrate_report(report)

      {:error, {:unknown_source, s}} ->
        error("unknown source #{inspect(s)}; try: #{Enum.join(Pepe.Migrate.sources(), ", ")}")

      {:error, {:home_not_found, home}} ->
        error("nothing to import: #{home} not found (point at it with --from)")
    end
  end

  defp print_migrate_report(report) do
    tag = if report.dry_run, do: dim(" [dry-run, nothing written]"), else: ""
    info("#{bold("migrate " <> report.source)} #{dim(report.home)}#{tag}\n")

    Enum.each(report.applied, fn a -> info("  #{green("✓")} #{a.kind} #{bold(a.name)}") end)
    Enum.each(report.skipped, fn s -> info("  #{dim("-")} #{dim("skipped #{s.what}: #{s.reason}")}") end)

    info("\n#{bold("#{length(report.applied)} imported")}, #{length(report.skipped)} skipped.")
    if report.dry_run, do: info(dim("Re-run without --dry-run to apply."))
    unless report.dry_run, do: info(dim("Review secrets (${ENV_VAR} refs) and each agent's tools before running."))
  end

  defp migrate_help do
    puts("""
    #{bold("mix pepe migrate")} - import an existing setup from another agent runtime

      migrate #{Enum.join(Pepe.Migrate.sources(), "|")} [--from PATH] [--dry-run]

    Reads the source's on-disk config and maps its models and agents into Pepe (personas,
    memory and a Telegram token come along; tools default and other channels are reported
    for you to set up). `--from` points at the source home; `--dry-run` shows the plan
    without writing anything.
    """)
  end

  defp plugin_help do
    puts("""
    #{bold("mix pepe plugin")} - install and manage user plugins

      plugin list                 list installed plugins and what they add
      plugin install SRC [--force]  install from a .exs, a directory, a .tar.gz, an
                                  http(s) URL (incl. a GitHub repo), or a PepeHub
                                  reference (@handle/name, or its page URL - hub.
                                  pepe-agent.com). The code is scanned first; a
                                  dangerous verdict is refused unless --force.
      plugin scan SRC             security-scan a plugin without installing it
      plugin remove NAME          delete an installed plugin
      plugin config NAME          show a plugin's settings
      plugin config NAME --key V  change them (an empty value removes one). A channel plugin
                                  is set up per connection: gateway CHANNEL add NAME
      plugin account NAME ...     several accounts for a plugin (a second mailbox) and which
                                  agents may use each: list|set|remove|allow|deny
      plugin route list           list plugins claiming their own HTTP route, and whether
                                  each is enabled
      plugin route enable NAME    expose a plugin's own route at
                                  /plugin-routes/NAME/... (an OAuth callback, a custom
                                  REST/RPC endpoint - see Pepe.PluginRoute)
      plugin route disable NAME   stop answering at that route (back to a plain 404)

    Plugins are Elixir loaded at runtime (no rebuild). One can add tools, channels (a
    webhook provider), or an HTTP route of its own. A plugin runs with full access to the
    app, so only install from a source you trust. Example: the Chatwoot channel in
    examples/plugins. A plugin's own HTTP route is a second, separate opt-in beyond
    installing it - claiming a route prefix in code answers nothing until you `route
    enable` it, since a route (unlike a tool) answers any inbound request, not just one
    the agent's own model decided to make.

    An agent holding the manage_plugin tool can scan/install/list/remove the same way
    from a chat - with no --force escape hatch; a dangerous verdict always stays here.
    """)
  end

  ###
  ### skill (marketplace)
  ###

  defp skill_cmd(["help"]), do: skill_help()
  defp skill_cmd([]), do: skill_list([])
  defp skill_cmd(["list" | rest]), do: skill_list(rest)

  defp skill_cmd(["search", query]) do
    case Pepe.Skills.Marketplace.search(query) do
      [] -> info("No skills found matching #{inspect(query)}. Add a tap first: mix pepe skill tap add URL")
      results -> Enum.each(results, &print_skill_search_line/1)
    end
  end

  defp skill_cmd(["search"]), do: error("usage: mix pepe skill search QUERY")

  defp skill_cmd(["install", name | rest]) do
    {opts, _, _} = OptionParser.parse(rest, strict: [force: :boolean, source: :string])
    result = Pepe.Skills.Marketplace.install(name, force: opts[:force] == true, source: opts[:source])
    report_skill_install(name, result)
  end

  defp skill_cmd(["install"]), do: error("usage: mix pepe skill install NAME [--force] [--source URL]")

  defp skill_cmd(["update"]) do
    Enum.each(Pepe.Skills.Marketplace.update(nil), fn {name, result} -> report_skill_update(name, result) end)
  end

  defp skill_cmd(["update", name]), do: report_skill_update(name, Pepe.Skills.Marketplace.update(name))

  defp skill_cmd(["remove", name]) do
    case Pepe.Skills.Marketplace.remove(name) do
      {:ok, _} -> ok("removed #{name}")
      {:error, :not_found} -> error("no installed skill named #{name} (built-in and hand-authored skills aren't managed here)")
    end
  end

  defp skill_cmd(["audit"]), do: Enum.each(Pepe.Skills.Marketplace.audit(nil), &print_skill_audit_line/1)
  defp skill_cmd(["audit", name]), do: Enum.each(Pepe.Skills.Marketplace.audit(name), &print_skill_audit_line/1)

  defp skill_cmd(["status", name]) do
    origin = Pepe.Skills.Ownership.origin(name)
    stat = Pepe.Skills.Stats.get(name)
    pinned = stat && stat.pinned
    state = (stat && stat.state) || if(origin == :missing, do: "missing", else: "active")
    info("#{name}: origin=#{origin} state=#{state} pinned=#{pinned == true}")
  end

  defp skill_cmd(["adopt", name]) do
    case Pepe.Skills.Lifecycle.adopt(name, skill_cli_actor()) do
      :ok -> ok("adopted #{name}; background maintenance may now update it")
      {:error, message} -> error(message)
    end
  end

  defp skill_cmd(["release", name]) do
    case Pepe.Skills.Lifecycle.release(name, skill_cli_actor()) do
      :ok -> ok("released #{name} from background maintenance")
      {:error, message} -> error(message)
    end
  end

  defp skill_cmd([action, name]) when action in ["pin", "unpin"] do
    case Pepe.Skills.Lifecycle.pin(name, action == "pin", skill_cli_actor()) do
      :ok -> ok("#{action}ned #{name}")
      {:error, message} -> error(message)
    end
  end

  defp skill_cmd(["archive", name]) do
    case Pepe.Skills.Lifecycle.archive(name, skill_cli_actor()) do
      {:ok, path} -> ok("archived #{name} at #{path}")
      {:error, :not_found} -> error("no user skill named #{name}")
      {:error, reason} -> error("could not archive #{name}: #{inspect(reason)}")
    end
  end

  defp skill_cmd(["restore", name]) do
    case Pepe.Skills.Lifecycle.restore(name, skill_cli_actor()) do
      {:ok, path} -> ok("restored #{name} to #{path}")
      {:error, :exists} -> error("a user skill named #{name} already exists")
      {:error, :not_archived} -> error("no archived skill named #{name}")
      {:error, reason} -> error("could not restore #{name}: #{inspect(reason)}")
    end
  end

  defp skill_cmd(["purge", name | rest]) do
    {opts, _, _} = OptionParser.parse(rest, strict: [force: :boolean])

    if opts[:force] do
      case Pepe.Skills.Lifecycle.purge(name, skill_cli_actor()) do
        {:ok, count} -> ok("permanently removed #{count} archived copy/copies of #{name}")
        {:error, :not_archived} -> error("no archived skill named #{name}")
      end
    else
      error("purge is irreversible; re-run with --force")
    end
  end

  defp skill_cmd(["lint", name]) do
    case Pepe.Skills.Lint.skill(name) do
      {:ok, []} -> ok("#{name}: no lint findings")
      {:ok, findings} -> info(Pepe.Skills.Lint.format(findings))
      {:error, :not_found} -> error("no user skill named #{name}")
    end
  end

  defp skill_cmd(["log" | rest]) do
    skill = List.first(rest)

    case Pepe.Skills.Ledger.recent(50, skill) do
      [] -> info("No skill lifecycle events recorded.")
      events -> Enum.each(events, &(Pepe.Skills.Ledger.describe_with_id(&1) |> info()))
    end
  end

  defp skill_cmd(["undo", id | rest]) do
    {opts, _, _} = OptionParser.parse(rest, strict: [force: :boolean])

    case Pepe.Skills.Manage.undo(id, skill_cli_actor(), force: opts[:force] == true) do
      {:ok, result} -> ok(result.message)
      {:error, message} -> error(message)
    end
  end

  defp skill_cmd(["undo"]), do: error("usage: mix pepe skill undo ID [--force]  (ids are the first column of `skill log`)")

  defp skill_cmd(["archived"]) do
    case Pepe.Skills.Lifecycle.archived() do
      [] ->
        info("No archived skills.")

      archived ->
        Enum.each(archived, &info("  #{green(&1.name)} #{dim("archived by #{&1.by}, restore: mix pepe skill restore #{&1.name}")}"))
    end
  end

  defp skill_cmd(["unmanaged"]) do
    names = for {name, _summary} <- Pepe.Skills.list(), Pepe.Skills.Ownership.origin(name) == :user, do: name

    case names do
      [] ->
        info("Every skill in your directory is either installed, or already in the curator's care.")

      _ ->
        info(bold("skills the curator leaves alone") <> dim(" (yours; `mix pepe skill adopt NAME` hands one over)"))
        Enum.each(names, &info("  #{&1}"))
    end
  end

  defp skill_cmd(["curator", "backup" | rest]) do
    reason =
      Enum.join(rest, " ")
      |> case do
        "" -> "manual"
        value -> value
      end

    case Pepe.Skills.Backup.create(reason, skill_cli_actor()) do
      {:ok, id} -> ok("skill backup created: #{id}")
      {:error, reason} -> error("could not create skill backup: #{inspect(reason)}")
    end
  end

  defp skill_cmd(["curator", "backups"]) do
    case Pepe.Skills.Backup.list() do
      [] -> info("No skill backups.")
      snapshots -> Enum.each(snapshots, &info("  #{&1.id}  #{&1.bytes} bytes"))
    end
  end

  defp skill_cmd(["curator", "rollback" | rest]) do
    case Pepe.Skills.Backup.rollback(List.first(rest), skill_cli_actor()) do
      {:ok, id} -> ok("restored skill backup #{id}")
      {:error, :no_snapshot} -> error("no matching skill backup")
      {:error, reason} -> error("could not restore skill backup: #{inspect(reason)}")
    end
  end

  defp skill_cmd(["validate", target]) do
    case Pepe.Skills.Validate.run(target, cwd: File.cwd!()) do
      {:ok, report} -> print_validation_report(report)
      {:error, :not_found} -> error("#{target} is not a skill directory, a skill file, or the name of a known skill")
    end
  end

  defp skill_cmd(["validate"]), do: error("usage: mix pepe skill validate PATH|NAME")

  defp skill_cmd(["preview", name | rest]) do
    {opts, _, _} = OptionParser.parse(rest, strict: [source: :string])

    case Pepe.Skills.Marketplace.preview(name, source: opts[:source]) do
      {:ok, preview} ->
        print_skill_preview(preview)

      {:error, :not_found} ->
        error("no skill named #{name} in any tap, the bundled registry, or PepeHub - pass --source URL to look at one directly")

      {:error, reason} ->
        error("couldn't fetch #{name}: #{inspect(reason)}")
    end
  end

  defp skill_cmd(["preview"]), do: error("usage: mix pepe skill preview NAME [--source URL]")

  defp skill_cmd(["check"]) do
    case Pepe.Skills.Marketplace.check(nil) do
      [] -> info("No skills installed from a marketplace.")
      results -> Enum.each(results, fn {name, result} -> print_skill_check(name, result) end)
    end
  end

  defp skill_cmd(["check", name]), do: print_skill_check(name, Pepe.Skills.Marketplace.check(name))

  defp skill_cmd(["browse" | rest]) do
    {opts, _, _} = OptionParser.parse(rest, strict: [page: :integer, per_page: :integer, trust: :string])
    page = Pepe.Skills.Marketplace.browse(page: opts[:page], per_page: opts[:per_page], trust: opts[:trust])

    if page.total == 0 do
      info("Nothing to browse. The bundled registry is empty; add a tap: mix pepe skill tap add URL")
    else
      Enum.each(page.entries, &print_skill_listing/1)
      info(dim("page #{page.page} of #{page.pages} (#{page.total} skills) - mix pepe skill browse --page N"))
    end
  end

  defp skill_cmd(["overrides"]) do
    case Pepe.Skills.Overrides.list() do
      [] ->
        info("No built-in skill is overridden by a copy of yours.")

      overrides ->
        Enum.each(overrides, &info(override_line(&1)))
    end
  end

  defp skill_cmd(["diff", name]) do
    case Pepe.Skills.Overrides.diff(name) do
      {:ok, []} -> info("#{name}: your copy is identical to the built-in one.")
      {:ok, diff} -> info(Pepe.Skills.Overrides.format(diff))
      {:error, :not_overridden} -> error("#{name} is not a built-in skill that a copy of yours overrides")
    end
  end

  defp skill_cmd(["reset", name]) do
    case Pepe.Skills.Overrides.reset(name, skill_cli_actor()) do
      {:ok, dir} -> ok("#{name}: the built-in version serves again; your copy is archived in #{dir} (mix pepe skill restore #{name})")
      {:error, :not_overridden} -> error("#{name} is not a built-in skill that a copy of yours overrides")
      {:error, reason} -> error("couldn't reset #{name}: #{inspect(reason)}")
    end
  end

  defp skill_cmd(["pack", target | rest]) do
    {opts, _, _} = OptionParser.parse(rest, strict: [out: :string, force: :boolean])

    case Pepe.Skills.Pack.build(target, out: opts[:out], force: opts[:force] == true) do
      {:ok, built} -> print_skill_pack(built)
      {:error, :not_found} -> error("#{target} is not a skill directory, a skill file, or the name of a known skill")
      {:error, {:invalid, report}} -> print_pack_refusal(report)
      {:error, {:unsafe, scan}} -> print_pack_unsafe(scan)
      {:error, reason} -> error("couldn't pack #{target}: #{inspect(reason)}")
    end
  end

  defp skill_cmd(["pack"]), do: error("usage: mix pepe skill pack PATH|NAME [--out FILE] [--force]")

  defp skill_cmd(["snapshot", "export", file]) do
    case Pepe.Skills.Snapshot.export(file) do
      {:ok, count} -> ok("wrote #{count} skill(s) and their settings to #{file}")
      {:error, reason} -> error("couldn't write #{file}: #{inspect(reason)}")
    end
  end

  defp skill_cmd(["snapshot", action, file | rest]) when action in ["restore", "import"] do
    {opts, _, _} = OptionParser.parse(rest, strict: [force: :boolean, settings: :boolean])

    case Pepe.Skills.Snapshot.restore(file, force: opts[:force] == true, settings: opts[:settings] != false) do
      {:ok, result} -> print_snapshot_result(result)
      {:error, :unreadable} -> error("couldn't read #{file}")
      {:error, :not_a_snapshot} -> error("#{file} is not a skills snapshot")
      {:error, {:unsupported_version, version}} -> error("#{file} is snapshot version #{inspect(version)}, which this Pepe does not know")
    end
  end

  defp skill_cmd(["snapshot" | _]),
    do: error("usage: mix pepe skill snapshot export FILE | snapshot restore FILE [--force] [--no-settings]")

  defp skill_cmd([action, name | rest]) when action in ["enable", "disable"] do
    {opts, _, _} = OptionParser.parse(rest, strict: [channel: :string])

    if Pepe.Skills.Catalog.tiers_of(name) == [] do
      error("no skill named #{name}")
    else
      if action == "disable",
        do: Pepe.Skills.Settings.disable(name, opts[:channel]),
        else: Pepe.Skills.Settings.enable(name, opts[:channel])

      ok("#{name}: #{action}d#{if opts[:channel], do: " on #{opts[:channel]}", else: " everywhere"}")
    end
  end

  defp skill_cmd(["trust" | rest]) do
    root = rest |> List.first() |> Kernel.||(File.cwd!()) |> Pepe.Skills.Project.trust()
    ok("trusted #{root}: its .pepe/skills and .agents/skills load now, each one still scanned")
  end

  defp skill_cmd(["untrust" | rest]) do
    root = rest |> List.first() |> Kernel.||(File.cwd!()) |> Pepe.Skills.Project.untrust()
    ok("no longer trusting #{root}")
  end

  defp skill_cmd(["trusted"]) do
    case Pepe.Skills.Settings.trusted_project_dirs() do
      [] -> info("No repository is trusted. Trust one: mix pepe skill trust [PATH]")
      dirs -> Enum.each(dirs, &info("  #{&1}"))
    end
  end

  defp skill_cmd(["external", "add", dir]),
    do: skill_setting(fn -> Pepe.Skills.Settings.add_external_dir(dir) end, "reading skills in place from #{dir}")

  defp skill_cmd(["external", "remove", dir]),
    do: skill_setting(fn -> Pepe.Skills.Settings.remove_external_dir(dir) end, "no longer reading #{dir}")

  defp skill_cmd(["external", "list"]) do
    case Pepe.Skills.Settings.external_dirs_configured() do
      [] -> info("No external skill directories. Add one: mix pepe skill external add DIR")
      dirs -> Enum.each(dirs, &info("  #{&1}"))
    end
  end

  defp skill_cmd(["autoload", "add", name]),
    do:
      skill_setting(
        fn -> Pepe.Skills.Settings.add_auto_load(name) end,
        "#{name} is kept in context in full for every agent that can open skills"
      )

  defp skill_cmd(["autoload", "remove", name]),
    do: skill_setting(fn -> Pepe.Skills.Settings.remove_auto_load(name) end, "#{name} is no longer auto-loaded")

  defp skill_cmd(["autoload", "list"]) do
    case Pepe.Skills.Settings.auto_load() do
      [] -> info("No skill is auto-loaded. Add one: mix pepe skill autoload add NAME")
      names -> Enum.each(names, &info("  #{&1}"))
    end
  end

  defp skill_cmd(["set", key, value]) when key in ["template-vars", "inline-shell"] and value in ["on", "off"] do
    setting = String.replace(key, "-", "_")
    skill_setting(fn -> Pepe.Skills.Settings.set_flag(setting, value == "on") end, "#{key} is #{value}")

    if setting == "inline_shell" and value == "on",
      do:
        info(
          dim(
            "A skill's !`command` snippets now run when it loads, each through the permission gate. Skills from a community source never run them."
          )
        )
  end

  defp skill_cmd(["set" | _]), do: error("usage: mix pepe skill set template-vars|inline-shell on|off")

  defp skill_cmd(["config"]), do: print_skill_config(nil)
  defp skill_cmd(["config", key]), do: print_skill_config(key)

  defp skill_cmd(["config", key, value]) do
    unless Enum.any?(declared_skill_config(), &(&1.var.key == key)),
      do: info(dim("(no skill declares #{key} yet; it is stored anyway)"))

    skill_setting(fn -> Pepe.Skills.Settings.put_config(key, value) end, "#{key} = #{value}")
  end

  defp skill_cmd(["tap", "add", url]) do
    Config.add_skill_tap(url)
    ok("added tap #{url}")
  end

  defp skill_cmd(["tap", "remove", url]) do
    Config.remove_skill_tap(url)
    ok("removed tap #{url}")
  end

  defp skill_cmd(["tap", "list"]) do
    case Config.skill_taps() do
      [] -> info("No taps added. Add one: mix pepe skill tap add URL")
      taps -> Enum.each(taps, &info("  #{&1}"))
    end
  end

  defp skill_cmd(["curator" | rest]), do: skill_curator_cmd(rest)

  defp skill_cmd(_), do: error(skill_usage())

  defp skill_curator_cmd(["status"]), do: Pepe.Skills.Curator.Status.get() |> Pepe.Skills.Curator.Status.lines() |> Enum.each(&info/1)
  defp skill_curator_cmd([]), do: skill_curator_cmd(["status"])

  defp skill_curator_cmd(["run" | rest]) do
    {opts, _, _} = OptionParser.parse(rest, strict: [dry_run: :boolean, consolidate: :boolean, force: :boolean])

    run_opts =
      [dry_run: opts[:dry_run] == true] ++
        if(opts[:consolidate], do: [consolidate: true], else: []) ++ if(opts[:force], do: [force: true], else: [])

    if opts[:dry_run], do: info(dim("dry run: nothing will be changed"))
    {:ok, report} = Pepe.Skills.Curator.run(run_opts)
    ok(report["summary"])
    info(dim("report: #{report["report"]}"))
    if report["backup"], do: info(dim("snapshot before changes: #{report["backup"]} (mix pepe skill curator rollback #{report["backup"]})"))
    if opts[:dry_run] && get_in(report, ["consolidation", "model_summary"]), do: info("\n" <> report["consolidation"]["model_summary"])
  end

  defp skill_curator_cmd(["pause"]) do
    Pepe.Skills.Curator.State.set_paused(true)
    ok("curator paused; it will not start another run on its own until `mix pepe skill curator resume`")
    info(dim("a run already in progress finishes; this does not stop it"))
  end

  defp skill_curator_cmd(["resume"]) do
    Pepe.Skills.Curator.State.set_paused(false)
    ok("curator resumed")
  end

  defp skill_curator_cmd(["usage"]) do
    case Pepe.Skills.Curator.Status.usage() do
      [] ->
        info("No skill is in the curator's care yet (it looks after skills an agent wrote on its own).")

      rows ->
        info(bold("skills in the curator's care") <> dim("  state, idle days, used / opened / edited / failed"))

        Enum.each(
          rows,
          &info(
            "  #{green(&1.name)}  #{&1.state}  #{&1.idle_days}d  #{&1.use_count} / #{&1.view_count} / #{&1.patch_count} / #{&1.fail_count}"
          )
        )
    end
  end

  defp skill_curator_cmd(["reports"]) do
    case Pepe.Skills.Curator.reports() do
      [] -> info("No curator reports yet.")
      ids -> Enum.each(ids, &info("  #{&1}"))
    end
  end

  defp skill_curator_cmd(["report" | rest]) do
    case Pepe.Skills.Curator.read_report(List.first(rest)) do
      {:ok, text} -> info(text)
      {:error, :not_found} -> error("no such report; `mix pepe skill curator reports` lists them")
    end
  end

  defp skill_curator_cmd(["settings"]) do
    Enum.each(Pepe.Skills.Curator.Settings.all(), fn {key, value} -> info("  #{key} = #{value}") end)
  end

  defp skill_curator_cmd(["set", key, value]) do
    case Pepe.Skills.Curator.Settings.put(key, value) do
      :ok -> ok("#{key} = #{Pepe.Skills.Curator.Settings.get(key)}")
      {:error, message} -> error(message)
    end
  end

  defp skill_curator_cmd(_),
    do:
      error(
        "usage: mix pepe skill curator status|run [--dry-run] [--consolidate] [--force]|pause|resume|usage|reports|report [ID]|settings|set KEY VALUE|backup|backups|rollback [ID]"
      )

  defp override_line(%{name: name, changed?: changed?}) do
    status = if changed?, do: "differs from the built-in", else: "identical to the built-in"
    "  #{green(name)} #{dim(status)}"
  end

  defp skill_usage,
    do:
      "usage: mix pepe skill list [--all]|search QUERY|browse|preview NAME|install NAME [--force] [--source URL]|check [NAME]|update [NAME]|remove NAME|audit [NAME]|validate PATH|NAME|pack PATH|NAME|snapshot export|restore FILE|overrides|diff NAME|reset NAME|enable|disable NAME [--channel C]|trust|untrust [PATH]|external|autoload add|remove|list|set KEY on|off|config [KEY [VALUE]]|status NAME|adopt NAME|release NAME|pin NAME|unpin NAME|archive NAME|restore NAME|purge NAME --force|lint NAME|log [NAME]|undo ID [--force]|archived|unmanaged|curator status|run [--dry-run] [--consolidate] [--force]|pause|resume|usage|reports|report [ID]|settings|set KEY VALUE|backup|backups|rollback [ID]|tap add|list|remove URL"

  defp skill_cli_actor, do: "user:cli"

  defp skill_setting(fun, message) do
    fun.()
    ok(message)
  end

  defp print_validation_report(report) do
    label = report.name || Path.basename(report.entry)
    summary = "#{report.errors} error(s), #{report.warnings} warning(s)"

    cond do
      report.findings == [] ->
        ok("#{label}: valid, nothing to report")

      report.valid? ->
        info(Pepe.Skills.Validate.format(report.findings))
        ok("#{label}: valid (#{summary})")

      true ->
        info(Pepe.Skills.Validate.format(report.findings))
        error("#{label}: not valid (#{summary})")
        arm_failure_exit()
    end
  end

  defp print_skill_preview(preview) do
    info("#{bold(preview.name)} #{dim("(#{preview.trust_level})")}")
    info(dim("  from #{preview.source}"))
    info(dim("  #{preview.hash}"))
    info("  security scan: #{preview.scan.verdict}")
    if preview.scan.verdict != :safe, do: info(Pepe.Skills.Sentinel.report(preview.scan))
    info("  files: #{Enum.join(preview.files, ", ")}")

    if preview.validation == [],
      do: info("  specification check: no findings"),
      else: info("  specification check:\n" <> Pepe.Skills.Validate.format(preview.validation))

    info("\n" <> dim("--- opening of the instructions ---") <> "\n" <> preview.excerpt)

    info(
      dim(
        "\nInstall it: mix pepe skill install #{preview.name}#{if preview.trust_level == "community", do: " --source " <> preview.source, else: ""}"
      )
    )
  end

  defp print_skill_check(name, {:ok, :current}), do: ok("#{name}: up to date")

  defp print_skill_check(name, {:ok, :update_available}),
    do: info(yellow("↑ ") <> "#{name}: a newer version is available - mix pepe skill update #{name}")

  defp print_skill_check(name, {:ok, {:source_changed, pinned, now}}) do
    error("#{name}: the name now resolves to a different source than it was installed from")
    info("  installed from: #{pinned}\n  now resolves to: #{now}")
  end

  defp print_skill_check(name, {:error, :not_found}), do: error("no installed skill named #{name}")
  defp print_skill_check(name, {:error, reason}), do: error("couldn't check #{name}: #{inspect(reason)}")

  defp print_skill_listing(%{name: name, trust_level: trust, description: description, source: source}) do
    info("  #{green(name)} #{dim("(#{trust})")}#{if description, do: " - " <> description, else: ""}")
    info(dim("    #{source}"))
  end

  defp print_skill_pack(built) do
    ok("packed #{built.name}: #{built.archive} (#{built.files} files, #{built.bytes} bytes)")
    info(dim("  sha256 #{built.sha256}"))
    if built.report.findings != [], do: info(Pepe.Skills.Validate.format(built.report.findings))

    entry =
      Jason.encode!(
        %{built.name => Map.put(Map.delete(built.entry, "name"), "source", "https://YOUR-HOST/#{Path.basename(built.archive)}")},
        pretty: true
      )

    info("\nTo publish it in a tap, host the archive and add this to the tap's skills_registry.json (fix the URL):\n#{entry}")
  end

  defp print_pack_refusal(report) do
    info(Pepe.Skills.Validate.format(report.findings))

    error(
      "not packed: the skill does not pass the specification check (#{report.errors} error(s)). Fix it, or pack it anyway with --force."
    )
  end

  defp print_pack_unsafe(scan) do
    info(Pepe.Skills.Sentinel.report(scan))
    error("not packed: the Sentinel flagged the skill as dangerous. Review it, or pack it anyway with --force.")
  end

  defp print_snapshot_result(result) do
    Enum.each(result.installed, &ok("installed #{&1}"))
    Enum.each(result.skipped, &info(dim("  #{&1}: already installed from the same source, skipped")))

    Enum.each(result.failed, fn
      {name, :unsafe} -> error("#{name}: the Sentinel flagged it as dangerous, not installed (review it, then --force)")
      {name, reason} -> error("#{name}: #{inspect(reason)}")
    end)

    if result.settings != [], do: info("settings applied: #{Enum.join(result.settings, ", ")}")
  end

  # Every setting a visible skill declares under `metadata.pepe.config`, with the skill it is for.
  defp declared_skill_config do
    for %{fields: %{config_vars: vars}} = skill <- Pepe.Skills.Catalog.all(cwd: File.cwd!()),
        var <- vars,
        do: %{skill: skill.name, var: var}
  end

  defp print_skill_config(key) do
    values = Pepe.Skills.Settings.config_values()
    declared = Enum.filter(declared_skill_config(), &(is_nil(key) or &1.var.key == key))

    if declared == [] and key == nil do
      info("No skill declares a setting.")
    else
      Enum.each(declared, &info(config_line(&1, values)))

      if declared == [], do: info("#{key} = #{inspect(Map.get(values, key))} #{dim("(no skill declares it)")}")
    end
  end

  defp config_line(%{skill: skill, var: var}, values) do
    value = Map.get(values, var.key, var.default)
    shown = if value in [nil, ""], do: dim("not set"), else: to_string(value)
    "  #{green(var.key)} = #{shown} #{dim("(#{skill}: #{var.description})")}"
  end

  # `mix pepe skill list` shows what an agent is offered, and with `--all` also what it is not
  # and why (disabled, another OS, needs a tool, ...), so a missing skill is explained.
  defp skill_list(args) do
    {opts, _, _} = OptionParser.parse(args, strict: [all: :boolean, source: :string])
    status = Pepe.Skills.Catalog.status(cwd: File.cwd!())
    shown = Enum.filter(status, &skill_matches_source?(&1, opts[:source]))
    offered = Enum.filter(shown, &is_nil(&1.hidden))
    hidden = Enum.reject(shown, &is_nil(&1.hidden))

    info(bold("skills") <> dim("  (#{length(offered)} available#{if hidden != [], do: ", #{length(hidden)} not offered", else: ""})"))
    Enum.each(offered, &print_skill_status_line/1)

    if opts[:all] && hidden != [] do
      info("\n" <> bold("not offered") <> dim(" (#{length(hidden)})"))
      Enum.each(hidden, &print_skill_status_line/1)
    end

    if hidden != [] and opts[:all] != true, do: info(dim("\n#{length(hidden)} more not offered to an agent: mix pepe skill list --all"))

    case Pepe.Skills.Catalog.untrusted_project(cwd: File.cwd!()) do
      {root, count} ->
        info(dim("\n#{count} skill(s) in #{root} are not loaded because you have not trusted it: mix pepe skill trust #{root}"))

      nil ->
        :ok
    end

    print_marketplace_installs()
  end

  defp skill_matches_source?(_status, nil), do: true
  defp skill_matches_source?(_status, "marketplace"), do: true
  defp skill_matches_source?(%{skill: skill}, source), do: to_string(skill.source) == source

  defp print_skill_status_line(%{skill: skill, hidden: hidden, readiness: readiness}) do
    summary = if skill.summary != "", do: dim(" - " <> skill.summary), else: ""
    tier = dim(" [#{skill.source}]")
    reason = if hidden, do: " " <> yellow("(" <> skill_hidden_reason(hidden) <> ")"), else: ""
    needs = readiness |> Pepe.Skills.Readiness.note() |> skill_needs_suffix()
    info("  #{green(skill.name)}#{tier}#{reason}#{needs}#{summary}")
  end

  # What the specification check says about a skill just installed. Never blocks: a skill that
  # works here but would not travel to another tool is still installed, with the notes.
  defp report_install_validation(name) do
    case Pepe.Skills.Validate.run(name) do
      {:ok, %{findings: []}} ->
        :ok

      {:ok, report} ->
        info(dim("specification check: #{report.errors} error(s), #{report.warnings} warning(s)"))
        info(Pepe.Skills.Validate.format(report.findings))
        info(dim("(run `mix pepe skill validate #{name}` to see this again)"))

      {:error, :not_found} ->
        :ok
    end
  end

  defp skill_needs_suffix(nil), do: ""
  defp skill_needs_suffix(note), do: " " <> yellow("(" <> note <> ")")

  defp skill_hidden_reason(:disabled), do: "disabled"
  defp skill_hidden_reason(:platform), do: "for another operating system"
  defp skill_hidden_reason(:environment), do: "for another environment"
  defp skill_hidden_reason(:channel), do: "for other channels"
  defp skill_hidden_reason({:requires_tools, tools}), do: "needs the #{Enum.join(tools, ", ")} tool"
  defp skill_hidden_reason({:fallback_for_tools, tools}), do: "not needed while #{Enum.join(tools, ", ")} is available"

  defp print_marketplace_installs do
    case Pepe.Skills.Marketplace.list_installed() do
      [] ->
        :ok

      installed ->
        info("\n" <> bold("from the marketplace") <> dim(" (#{length(installed)})"))
        Enum.each(installed, &print_installed_skill_line/1)
    end
  end

  defp print_installed_skill_line(meta) do
    info("  #{green(meta["name"])} #{dim("(#{meta["trust_level"]}, from #{meta["source"]})")}")
  end

  defp print_skill_search_line(%{name: name, trust_level: trust, source: source}) do
    info("  #{green(name)} #{dim("(#{trust}) #{source}")}")
  end

  defp report_skill_install(_name, {:ok, installed_name, scan}) do
    ok("installed #{green(installed_name)} into #{Pepe.Skills.user_dir()}")
    if scan.verdict != :safe, do: info(Pepe.Skills.Sentinel.report(scan))
    report_install_validation(installed_name)
  end

  defp report_skill_install(_name, {:error, {:unsafe, scan}}) do
    error("refused: the Sentinel flagged this skill as dangerous.")
    info(Pepe.Skills.Sentinel.report(scan))
    info(dim("If you have reviewed it and trust the source, re-run with --force."))
  end

  defp report_skill_install(name, {:error, :not_found}) do
    if Pepe.PepeHub.reference?(name) do
      error("#{name} isn't a published skill on PepeHub (or it's a plugin - try: mix pepe plugin install #{name})")
    else
      error("no skill named #{name} in any tap or the bundled registry - pass --source URL to install directly")
    end
  end

  defp report_skill_install(name, {:error, :ambiguous}) do
    error("#{name} doesn't match any skill in this source, and it publishes more than one - refusing to guess which one you meant.")
    info(dim("Check the source's own listing for the exact directory/skill name, then install that instead."))
  end

  defp report_skill_install(_name, {:error, reason}), do: error("install failed: #{inspect(reason)}")

  defp report_skill_update(name, {:ok, installed_name, scan}) do
    ok("updated #{green(installed_name || name)}")
    if scan.verdict != :safe, do: info(Pepe.Skills.Sentinel.report(scan))
  end

  defp report_skill_update(_name, {:error, {:source_changed, pinned, other}}) do
    error("refused: this name now resolves to a different source than it was installed from.")
    info("  installed from: #{pinned}")
    info("  now resolves to: #{other}")
    info(dim("If that's expected, replace it explicitly: mix pepe skill install NAME --source #{other} --force"))
  end

  defp report_skill_update(name, {:error, :not_found}), do: error("no installed skill named #{name}")
  defp report_skill_update(_name, {:error, reason}), do: error("update failed: #{inspect(reason)}")

  defp print_skill_audit_line(%{name: name, verdict: verdict} = result) do
    icon =
      case verdict do
        :safe -> green("✓")
        :caution -> yellow("⚠")
        :danger -> red("✗")
        _ -> dim("?")
      end

    info("  #{icon} #{name} (#{verdict})")
    findings = result[:findings] || []
    if findings != [], do: info(Pepe.Skills.Sentinel.report(%{verdict: verdict, findings: findings}))
  end

  defp skill_help do
    puts("""
    #{bold("mix pepe skill")} - install and manage skills from a marketplace

      skill list [--all] [--source S]     the skills an agent is offered, with what each needs;
                                         --all also lists the ones that are not offered and why
                                         (disabled, another OS, needs a tool, ...)
      skill search QUERY                  search every tap plus the bundled registry
      skill browse [--page N]             page through everything the registries offer
      skill preview NAME [--source URL]   look at a skill (files, scan, specification check,
                                         opening text) without installing it
      skill check [NAME]                  is there a newer version at the source it came from
      skill validate PATH|NAME            check a skill against the open agent-skills specification
      skill pack PATH|NAME [--out FILE]   build a .tar.gz another tool (or a tap) can install
      skill snapshot export FILE          write the installed skills and their settings to a file
      skill snapshot restore FILE         install them again on another machine (trust is never
                                         carried over; inline shell and directories are not either)
      skill overrides | diff NAME | reset NAME
                                         built-ins your own copy shadows: list, see what differs,
                                         put the shipped version back (your copy is archived)
      skill enable|disable NAME [--channel C]
                                         switch a skill off everywhere or on one channel
      skill trust|untrust [PATH]          let a repository's own .pepe/skills load (each scanned)
      skill external add|remove|list DIR  extra skill directories, read in place
      skill autoload add|remove|list NAME keep a skill in context in full instead of on demand
      skill set template-vars|inline-shell on|off
      skill config [KEY [VALUE]]          values for the settings skills declare
      skill install NAME [--force]        install by name, resolved against taps/registry,
                                         or a PepeHub reference (@handle/name, or its
                                         page URL - hub.pepe-agent.com)
      skill install NAME --source URL     install directly from a URL/path/GitHub repo
                                         (always "community" trust - nothing vouches for it)
      skill update [NAME]                 re-fetch from the exact source a skill was
                                         installed from; refuses if the name now resolves
                                         to a DIFFERENT source (use install --force to
                                         follow it deliberately)
      skill remove NAME                   delete a marketplace-installed skill
      skill audit [NAME]                  re-scan installed skill(s) in place
      skill tap add|list|remove URL       manage extra registries beyond the bundled default

    Skills an agent wrote on its own (background review) are looked after by the curator;
    yours, installed ones and pinned ones are never touched:

      skill log [NAME]                    every change, newest first; the first column is its id
      skill undo ID [--force]             put back what that change replaced (refuses when
                                         the file changed since, unless --force)
      skill archived                      what was archived, and how to restore it
      skill unmanaged                     your skills, which the curator leaves alone
      skill adopt|release NAME            hand a skill of yours to the curator, or take it back
      skill pin|unpin NAME                a pinned skill is changed only by you
      skill curator status                on/off, last and next run, what is in its care
      skill curator run [--dry-run] [--consolidate] [--force]
                                         run now; --dry-run only reports, --consolidate adds
                                         the model pass that merges overlapping skills
      skill curator pause|resume          stop or restart the automatic runs
      skill curator usage                 use counts and idle days of each skill in its care
      skill curator reports | report [ID] the saved run reports
      skill curator settings | set KEY VALUE
                                         enabled, interval_hours, min_idle_hours,
                                         stale_after_days, archive_after_days, consolidate
      skill curator backup|backups|rollback [ID]
                                         whole-library snapshots (one is taken before any run
                                         that changes something)

    The curator never deletes: it marks unused skills stale, then archives them, and
    `skill restore NAME` brings one back. Only `skill purge NAME --force` is irreversible.

    Every install goes through the same Sentinel scan a hand-installed skill already gets;
    a dangerous verdict is refused unless --force. Trust is "official" only for the bundled,
    in-repo registry (curated by the maintainers) or a PepeHub package PepeHub itself has
    manually marked official - anything from a tap, an unmarked PepeHub package, or a
    direct --source install, is "community": read via the skill tool, it's marked as
    untrusted content the same way a fetched web page is, until you've reviewed it yourself.
    """)
  end

  defp usage_help do
    puts("""
    #{bold("mix pepe usage")} - token metering & billing

      usage [--project NAME] [--granularity CYCLE] [--limit N]
                                    report token usage & cost by cycle
      usage runs [--project NAME] [--agent H] [--source S] [--session K] [--limit N]
                                    one line per inbound message: its tools, its
                                      model calls, what it cost
                                    CYCLE = hour|day|week|month|year (default month)
                                    no --project = all scopes, broken down per project
      usage runs ID                 that one message, call by call
      usage prices [--refresh]      show (or refresh) the live price cache
      usage export --project NAME [--month YYYY-MM] [--format markdown|csv] [--output FILE]
                                    generate a client invoice (an agent can do this
                                    too, via the export_invoice tool, then email it)

    Cost = tokens × the model's price (set per model, or auto from the price book).
    The amount to bill = cost × the project's markup (set per project; blank = 1.0).
    Every model call is metered automatically and attributed to the agent's project.

    A cycle report counts model calls; `usage runs` counts messages. One message is
    often several calls - the agent answers, runs a tool, is fed the result, answers
    again - and what makes it expensive is the number of calls, not the number of
    tools: each iteration re-sends a context the last tool result just grew.

    The same reports are readable over HTTP by a client's own billing system, with a
    token minted to read and nothing else: mix pepe token add --no-chat --usage
    """)
  end

  ###
  ### hooks commands
  ###

  defp hooks_cmd(["list" | _]) do
    info("available hooks: #{Enum.join(Pepe.Hooks.names(), ", ")}")
    info(dim("enable per agent: mix pepe agent add NAME --hooks pii_redact,llm_redact"))
    info(dim("settings live under \"hooks\" in ~/.pepe/config.json"))
  end

  defp hooks_cmd(["generate", desc | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [model: :string, save: :boolean])
    model = opts[:model] || Config.default_model_name()

    if is_nil(model) do
      error("no model to generate with - pass --model NAME (or set a default model)")
    else
      generate_hook(desc, model, opts)
    end
  end

  defp hooks_cmd(_) do
    info("""
    mix pepe hooks - message-flow redaction hooks

      list                          show available hooks
      generate "what to redact" [--model NAME] [--save]
                                    let a model build a pii_redact config (packs +
                                    custom regex), validated before it's saved
    """)
  end

  defp generate_hook(desc, model, opts) do
    info("asking #{model} to build a pii_redact config...")

    case Pepe.Hooks.Generator.generate(desc, model) do
      {:ok, config, dropped} ->
        puts(Jason.encode!(config, pretty: true))
        if dropped != [], do: info(dim("dropped (invalid): #{Enum.join(dropped, ", ")}"))
        save_or_hint_hook(config, opts[:save])

      {:error, reason} ->
        error("couldn't generate: #{inspect(reason)}")
    end
  end

  defp save_or_hint_hook(config, true) do
    Config.put_hook_settings("pii_redact", config)
    ok("saved to hooks.pii_redact")
  end

  defp save_or_hint_hook(_config, _save?) do
    info(dim("re-run with --save to store it, or paste it under \"hooks\" yourself"))
  end

  ###
  ### eval
  ###

  defp eval_cmd([]) do
    case Pepe.Eval.suites() do
      [] ->
        info("No eval suites yet. Add JSON files under #{Pepe.Eval.dir()}, for example:")

        info(dim(~s(  [{"name":"greets","agent":"assistant","prompt":"say hi","expect":{"contains":["hi"]}}])))

      suites ->
        eval_report(Enum.flat_map(suites, &run_and_print_suite/1))
    end
  end

  defp eval_cmd(["list"]) do
    case Pepe.Eval.suites() do
      [] -> info("No eval suites found.")
      suites -> Enum.each(suites, fn s -> info("  #{s}  #{dim("(#{length(Pepe.Eval.load(s))} cases)")}") end)
    end
  end

  defp eval_cmd(["--seed"]) do
    case Pepe.Eval.seed() do
      [] -> info("Nothing to seed: every bundled suite is already in #{Pepe.Eval.dir()}.")
      names -> ok("Seeded #{length(names)} suite(s) into #{Pepe.Eval.dir()}: #{Enum.join(names, ", ")}")
    end
  end

  # Promote a conversation that already happened into a case that has to keep happening.
  defp eval_cmd(["add" | rest]) do
    {opts, args, _} =
      OptionParser.parse(rest,
        strict: [suite: :string, name: :string, contains: :string, scope: :string]
      )

    case args do
      [id] -> eval_add(id, opts)
      _ -> error("usage: mix pepe eval add TRACE_ID [--suite NAME] [--name NAME] [--contains \"a,b\"] [--scope PROJECT]")
    end
  end

  defp eval_cmd(["help"]), do: eval_help()
  defp eval_cmd([suite]), do: eval_report(run_and_print_suite(suite))
  defp eval_cmd(_), do: error("usage: mix pepe eval [SUITE | list | --seed]")

  # Run the same suite(s) against several models side by side - the same cases, the
  # same assertions, so a "which model should we switch to" question gets an actual
  # answer instead of a guess from vibes. Doesn't touch any agent's own config: the
  # override lives only in the single Pepe.Agent.oneshot/3 call each case makes.
  defp eval_models_cmd(rest) do
    {opts, args, _} = OptionParser.parse(rest, strict: [models: :string])
    models = (opts[:models] || "") |> String.split(",", trim: true) |> Enum.map(&String.trim/1)

    case {models, args} do
      {[], _} ->
        error("usage: mix pepe eval [SUITE] --models a,b,c")

      {_, []} ->
        eval_models_report(models, fn model ->
          Enum.flat_map(Pepe.Eval.suites(), &run_and_print_suite(&1, model: model))
        end)

      {_, [suite]} ->
        eval_models_report(models, fn model -> run_and_print_suite(suite, model: model) end)

      _ ->
        error("usage: mix pepe eval [SUITE] --models a,b,c")
    end
  end

  defp eval_models_report(models, run_for_model) do
    per_model =
      Enum.map(models, fn model ->
        info(bold("\n== #{model} =="))
        {model, run_for_model.(model)}
      end)

    info(bold("\nsummary"))

    Enum.each(per_model, fn {model, results} ->
      passed = Enum.count(results, & &1.passed)
      info("  #{String.pad_trailing(model, 20)} #{passed}/#{length(results)} passed")
    end)

    if Enum.any?(per_model, fn {_, results} -> Enum.any?(results, &(not &1.passed)) end) do
      arm_failure_exit()
    end
  end

  # A failing eval must make `mix pepe eval` exit nonzero (that's what lets it gate a CI
  # job), and `System.at_exit` is the only way a Mix task can set the VM's exit status.
  # But that hook is VM-global and *silent*: registered from inside the test suite (the
  # CLI tests drive `dispatch/1` in-process, and the eval tests deliberately exercise a
  # failing eval), it stays armed after the suite ends and turns a fully green
  # `mix test` into an unexplained `exit 1` at VM shutdown. Test config disables the
  # arming; everything else about the failure path (output, summary) stays identical.
  defp arm_failure_exit do
    if Application.get_env(:pepe, :cli_arm_exit_status, true) do
      System.at_exit(fn _ -> exit({:shutdown, 1}) end)
    end
  end

  defp eval_add(id, opts) do
    suite = opts[:suite] || "recorded"
    contains = opts[:contains] |> to_string() |> String.split(",", trim: true) |> Enum.map(&String.trim/1)

    case Pepe.Eval.FromTrace.promote(opts[:scope], id, suite, name: opts[:name], contains: contains) do
      {:ok, kase} -> print_added_case(kase, suite, contains)
      {:error, :already_recorded} -> error("trace #{id} is already a case in #{suite}")
      {:error, why} -> error(why)
    end
  end

  defp print_added_case(kase, suite, contains) do
    tools = kase["expect"]["tool_called"] || []

    ok("added to #{green(suite)}: #{kase["name"]}")
    info(dim("  agent: #{kase["agent"]}"))
    info(dim("  asserts it still calls: #{(tools == [] && "(no tools ran)") || Enum.join(tools, ", ")}"))
    unless contains == [], do: info(dim("  and that the reply still says: #{Enum.join(contains, ", ")}"))
    info(dim("  run it with: mix pepe eval #{suite}"))
  end

  defp eval_help do
    puts("""
    #{bold("mix pepe eval")} - replay prompts through an agent and assert on the result

      eval                       run every suite (bundled + your own)
      eval SUITE                 run one suite by name
      eval [SUITE] --models a,b  run against several models side by side, same
                                 cases and assertions, no config touched
      eval list                  list available suites and their case counts
      eval --seed                copy the bundled suites into #{Pepe.Eval.dir()} to edit
      eval add TRACE_ID          turn a conversation that already happened into a case

    Suites are JSON under #{Pepe.Eval.dir()} (yours) or shipped with Pepe; a case asserts
    the reply (contains / not_contains / matches) and the tools it used (tool_called /
    tool_not_called). Omit a case's "agent" to run it against your default agent.

    #{bold("eval add")} is the one to reach for. Your traces are the test data you already
    have: when an agent handles something well, promote that run and it becomes a case. It
    keeps the prompt, the agent, and the tools the agent used - the tools being the assertion
    worth having, since they are what changes when a persona edit goes wrong (the agent stops
    looking things up and starts inventing them). It does not demand the same sentence back,
    because two runs never produce one, and a test that insists on it gets muted and then
    protects nothing. Name the words that were the point and they get asserted too:

      mix pepe eval add a1b2c3 --suite support --contains "refund,5 business days"

    Options: --suite (default "recorded"), --name, --contains "a,b", --scope PROJECT.
    """)
  end

  defp run_and_print_suite(suite, opts \\ []) do
    results = Pepe.Eval.run_suite(suite, opts)
    info(bold("▸ #{suite}"))

    Enum.each(results, fn r ->
      if r.passed do
        info("  " <> green("✓") <> " #{r.name}")
      else
        info("  " <> red("✗") <> " #{r.name}")
        Enum.each(r.failures, &info(dim("      #{&1}")))
      end
    end)

    info(dim("  #{Enum.count(results, & &1.passed)}/#{length(results)} passed"))
    results
  end

  defp eval_report(results) do
    passed = Enum.count(results, & &1.passed)
    info("")
    info(bold("total: #{passed}/#{length(results)} passed"))
    if passed != length(results), do: arm_failure_exit()
  end

  ###
  ### project commands
  ###

  defp project_cmd(["add", name | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [description: :string])
    meta = if opts[:description], do: %{"description" => opts[:description]}, else: %{}

    case Config.add_project(name, meta) do
      :ok ->
        ok(
          "project #{green(name)} created - add agents with " <>
            "#{bold("mix pepe agent add NAME --project #{name}")}"
        )

      {:error, :invalid_slug} ->
        error("invalid project name #{inspect(name)} - use letters, digits, - and _ only")

      {:error, :already_exists} ->
        error("project #{name} already exists")

      {:error, :slug_has_orphaned_data} ->
        error(
          "#{name} still has usage/message/trace history from a different, already-deleted " <>
            "project - creating a project here would merge the two. Pick another name."
        )
    end
  end

  defp project_cmd(["set", name | rest]) do
    {opts, _} =
      OptionParser.parse!(rest,
        strict: [budget: :string, message_limit: :string, markup: :string, description: :string]
      )

    if opts == [] do
      error(
        "usage: mix pepe project set NAME [--budget N|none] [--message-limit N|none] " <>
          "[--markup N|none] [--description \"...\"|none]"
      )
    else
      meta =
        %{}
        |> put_project_opt(opts, :budget, "budget", &parse_money_opt/1)
        |> put_project_opt(opts, :message_limit, "message_limit", &parse_count_opt/1)
        |> put_project_opt(opts, :markup, "markup", &parse_money_opt/1)
        |> put_project_opt(opts, :description, "description", &parse_description_opt/1)

      case Config.update_scope(scope_arg(name), meta) do
        :ok -> ok("updated #{green(name)}")
        {:error, :not_found} -> error("unknown project: #{name}")
      end
    end
  end

  defp project_cmd(["set" | _]),
    do:
      error(
        "usage: mix pepe project set NAME|root [--budget N|none] [--message-limit N|none] " <>
          "[--markup N|none] [--description \"...\"|none]"
      )

  defp project_cmd(["reset-messages", name | _]) do
    if name == "root" or Config.project_exists?(name) do
      scope = scope_arg(name)
      before = Pepe.Usage.message_count_month_to_date(scope)
      Pepe.Usage.reset_messages(scope)
      ok("reset #{green(name)}'s message count (was #{before}) for the rest of this month")
    else
      error("unknown project: #{name}")
    end
  end

  defp project_cmd(["reset-messages" | _]),
    do: error("usage: mix pepe project reset-messages NAME|root")

  defp project_cmd(["reset-budget", name | _]) do
    if name == "root" or Config.project_exists?(name) do
      scope = scope_arg(name)
      before = :erlang.float_to_binary(Pepe.Usage.month_to_date(scope) / 1, decimals: 2)
      Pepe.Usage.reset_budget(scope)
      ok("reset #{green(name)}'s spend count (was #{Config.currency()} #{before}) for the rest of this month")
    else
      error("unknown project: #{name}")
    end
  end

  defp project_cmd(["reset-budget" | _]),
    do: error("usage: mix pepe project reset-budget NAME|root")

  # Real money credited toward a project's prepaid balance - separate from the monthly
  # cap reset-budget touches (see Pepe.Usage.Prepaid). The first credit ever given to a
  # project is what turns this gate on for it at all.
  defp project_cmd(["credit", name, amount_str | _]) do
    if name == "root" or Config.project_exists?(name) do
      with {amount, ""} <- Float.parse(amount_str),
           {:ok, new_balance} <- Pepe.Usage.Prepaid.credit(scope_arg(name), amount) do
        ok("credited #{green(Pepe.Usage.format_cost(amount))} to #{green(name)} - new balance: #{Pepe.Usage.format_cost(new_balance)}")
      else
        :error -> error("not a number: #{amount_str}")
        {:error, :invalid_amount} -> error("amount must be a positive number")
      end
    else
      error("unknown project: #{name}")
    end
  end

  defp project_cmd(["credit" | _]),
    do: error("usage: mix pepe project credit NAME|root AMOUNT")

  defp project_cmd(["balance", name | _]) do
    if name == "root" or Config.project_exists?(name) do
      case Pepe.Usage.Prepaid.balance(scope_arg(name)) do
        nil -> info("#{name} has no prepaid balance (never credited) - only the monthly cap, if any, applies")
        b -> ok(balance_line(name, b))
      end
    else
      error("unknown project: #{name}")
    end
  end

  defp project_cmd(["balance" | _]),
    do: error("usage: mix pepe project balance NAME|root")

  # One secret, not per-project: it's meant to be held by your own payment-processor
  # relay/automation (see PepeWeb.BalanceWebhookController), not handed out per client.
  defp project_cmd(["webhook-secret", "--clear"]) do
    Config.save(Map.delete(Config.load(), "balance_webhook_secret"))
    ok("balance webhook secret cleared - POST /webhooks/balance/:project now refuses every request")
  end

  defp project_cmd(["webhook-secret", value | _]) do
    Config.save(Map.put(Config.load(), "balance_webhook_secret", value))
    ok("balance webhook secret set - POST /webhooks/balance/:project now accepts credits with this bearer token")
  end

  defp project_cmd(["webhook-secret"]),
    do: error("usage: mix pepe project webhook-secret VALUE|--clear")

  defp project_cmd(["list" | _]) do
    case Config.project_slugs() do
      [] ->
        info("no projects. everything runs in the root scope. add one:\n  mix pepe project add acme")

      projects ->
        Enum.each(projects, &print_project_summary/1)
    end
  end

  defp project_cmd(["remove", name | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [force: :boolean])

    case Config.delete_project(name, force: opts[:force] || false) do
      :ok ->
        ok("removed project #{name}")

      {:error, :not_found} ->
        error("unknown project: #{name}")

      {:error, {:not_empty, n}} ->
        error(
          "project #{name} still has #{n} agent#{if n == 1, do: "", else: "s"} - " <>
            "move them out first, or pass --force to drop them too"
        )
    end
  end

  defp project_cmd(["rename", old, new | _]) do
    case Config.rename_project(old, new) do
      :ok ->
        ok(
          "renamed project #{green(old)} -> #{green(new)} - agents, models, routes, " <>
            "crons, watches, bots, tokens and files all re-keyed"
        )

      {:error, :not_found} ->
        error("unknown project: #{old}")

      {:error, :already_exists} ->
        error("project #{new} already exists")

      {:error, :invalid_slug} ->
        error("invalid name #{inspect(new)} - use letters, digits, - and _ only")

      {:error, :slug_has_orphaned_data} ->
        error(
          "#{new} still has usage/message/trace history from a different, already-deleted " <>
            "project - renaming into it would merge the two. Pick another name."
        )
    end
  end

  defp project_cmd(["rename" | _]),
    do: error("usage: mix pepe project rename OLD NEW")

  defp project_cmd(cmd) when cmd in [[], ["help"]] do
    puts("""
    #{bold("mix pepe project")} - multi-tenant scopes

      add NAME [--description "..."]   create a project (an isolated tenant)
      set NAME|root [--budget N|none] [--message-limit N|none] [--markup N|none] [--description "..."|none]
                                       update caps/markup/description (only the flags given change)
      reset-messages NAME|root        zero the message count early, before the month rolls over
      reset-budget NAME|root          zero the spend count early, before the month rolls over
      credit NAME|root AMOUNT         add real funds to a prepaid balance
      balance NAME|root               show a prepaid balance (and whether it's exhausted)
      webhook-secret VALUE|--clear    set/clear the payment-webhook bearer token
      list                            list projects + how many agents each has
      rename OLD NEW                  rename a project (re-keys all its agents & bindings)
      remove NAME [--force]           delete a project (--force also drops its agents)

    --budget is a monthly spend cap (in the billing currency); --message-limit is a
    monthly cap on customer-originated messages. Either blocks that scope's agents
    once reached, until next month - independent caps, set either, both, or neither.
    "root" is the single-tenant default (every command without --project) - it isn't
    a real project (it never shows in `list`, can't be renamed/removed) but it can
    have its own budget/message-limit/markup just like a project can, via
    `project set root ...`. An agent can be exempted from --message-limit
    individually: pass --exempt-message-limit when creating it with `agent add`, or
    toggle it later on the dashboard's agent edit page (there's no CLI way to flip
    it on an existing agent without touching its other settings - `agent add` on an
    existing name replaces the whole agent, it doesn't patch one field).

    `credit`/`balance` are a separate, opt-in gate from --budget: real money credited
    (a payment, or added by hand), depleted by actual billable spend, refusing new
    model calls at zero - unlike --budget, which resets on its own every month. A
    scope with no credit ever given is unaffected; only --budget applies to it, same
    as before this existed. `webhook-secret` sets the bearer token a payment
    processor's own webhook relay uses to credit it automatically:

      curl -X POST https://YOUR_HOST/webhooks/balance/acme \\
        -H "Authorization: Bearer YOUR_SECRET" -d '{"amount": 10}'

    Without --project, every command uses the root scope. Add --project NAME to an
    agent/model command to act inside that project; its agents, workspaces,
    shared/ space and models are isolated from other projects.
    """)
  end

  defp project_cmd(other),
    do: error("unknown project command: #{Enum.join(other, " ")} (try: mix pepe project help)")

  defp balance_line(name, balance) do
    exhausted = if balance <= 0, do: " (exhausted - new calls are refused)", else: ""
    "#{name}'s prepaid balance: #{Pepe.Usage.format_cost(balance)}#{exhausted}"
  end

  defp print_project_summary(name) do
    count = length(Config.agents_in(name))
    desc = (Config.get_project(name) || %{})["description"]
    suffix = if desc, do: " - #{desc}", else: ""
    puts("#{bold(name)} (#{count} agent#{if count == 1, do: "", else: "s"})#{suffix}")
  end

  # The CLI's "root" sentinel -> the nil scope every Config/Usage function expects.
  defp scope_arg("root"), do: nil
  defp scope_arg(name), do: name

  defp put_project_opt(meta, opts, key, field, parse) do
    case Keyword.fetch(opts, key) do
      :error -> meta
      {:ok, raw} -> Map.put(meta, field, parse.(raw))
    end
  end

  # "none" (or blank) clears the field; only a positive number is worth storing.
  defp parse_money_opt(raw) do
    case raw |> to_string() |> String.trim() |> String.downcase() do
      v when v in ["", "none"] ->
        nil

      v ->
        case Float.parse(String.replace(v, ",", ".")) do
          {f, _} when f > 0 -> f
          _ -> nil
        end
    end
  end

  defp parse_count_opt(raw) do
    case raw |> to_string() |> String.trim() |> String.downcase() do
      v when v in ["", "none"] ->
        nil

      v ->
        case Integer.parse(v) do
          {n, ""} when n > 0 -> n
          _ -> nil
        end
    end
  end

  defp parse_description_opt(raw) do
    case raw |> to_string() |> String.trim() do
      v when v in ["", "none"] -> nil
      v -> v
    end
  end

  ###
  ### media (voice replies / transcription)
  ###

  defp media_cmd([]) do
    tts = Config.media()["tts"] || %{}
    audio = Config.media()["audio"] || %{}

    puts(bold("tts (spoken replies)") <> "  " <> media_kind_status(tts))
    if tts["model"], do: puts("  model: #{tts["model"]}, voice: #{tts["voice"] || "alloy"}")

    puts(bold("audio (voice-note transcription)") <> "  " <> media_kind_status(audio))

    if audio != %{} do
      Enum.each(["model", "command", "language", "max_mb", "timeout", "echo"], &print_audio_field(audio, &1))
    end
  end

  defp media_cmd(["tts", "off" | _]) do
    Config.put_media("tts", %{})
    ok("voice replies off")
  end

  defp media_cmd(["tts" | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [model: :string, voice: :string])

    case opts[:model] do
      nil ->
        error("usage: mix pepe media tts --model NAME [--voice alloy]  (or: mix pepe media tts off)")

      name ->
        if Config.get_model(name) do
          Config.put_media("tts", %{"model" => name, "voice" => opts[:voice] || "alloy"})
          ok("voice replies on, using #{green(name)} (voice: #{opts[:voice] || "alloy"})")
        else
          error("unknown model connection: #{name}")
        end
    end
  end

  defp media_cmd(["audio", "off" | _]) do
    Config.put_media("audio", %{})
    ok("audio transcription -> auto-detect (a connection already known to transcribe is used, if any)")
  end

  defp media_cmd(["audio" | rest]) do
    {opts, _} =
      OptionParser.parse!(rest,
        strict: [model: :string, command: :string, language: :string, max_mb: :integer, timeout: :integer, echo: :string]
      )

    cond do
      opts[:model] && Config.get_model(opts[:model]) == nil ->
        error("unknown model connection: #{opts[:model]}")

      opts[:echo] && opts[:echo] not in ["true", "false"] ->
        error("--echo must be true or false")

      opts == [] ->
        error(
          "usage: mix pepe media audio --model NAME | --command \"whisper {file}\" " <>
            "[--language en] [--max-mb 5] [--timeout 30] [--echo true|false]  (or: mix pepe media audio off)"
        )

      true ->
        # Merge onto the current settings (not replace): `media audio --echo true` alone
        # must not silently wipe a --model set by an earlier call.
        settings =
          (Config.media()["audio"] || %{})
          |> put_media_opt(opts, :model, "model")
          |> put_media_opt(opts, :command, "command")
          |> put_media_opt(opts, :language, "language")
          |> put_media_opt(opts, :max_mb, "max_mb")
          |> put_media_opt(opts, :timeout, "timeout")
          |> put_media_echo_opt(opts)

        Config.put_media("audio", settings)
        ok("audio transcription settings saved")
    end
  end

  defp media_cmd(["help"]) do
    info("""
    mix pepe media - voice replies (text-to-speech) and voice-note transcription

      (no args)                                     show current settings
      tts --model NAME [--voice alloy]               turn on spoken replies
      tts off                                        turn off spoken replies
      audio --model NAME | --command "cmd {file}"    how a voice note is transcribed
            [--language en] [--max-mb 5] [--timeout 30] [--echo true|false]
      audio off                                      back to auto-detect
    """)
  end

  defp media_cmd(other),
    do: error("unknown media command: #{Enum.join(other, " ")} (try: mix pepe media help)")

  defp put_media_opt(settings, opts, key, field) do
    case Keyword.fetch(opts, key) do
      :error -> settings
      {:ok, value} -> Map.put(settings, field, value)
    end
  end

  defp put_media_echo_opt(settings, opts) do
    if opts[:echo], do: Map.put(settings, "echo", opts[:echo] == "true"), else: settings
  end

  defp print_audio_field(audio, key) do
    if v = audio[key], do: puts("  #{key}: #{v}")
  end

  defp media_kind_status(%{} = settings) when map_size(settings) == 0, do: dim("off")
  defp media_kind_status(_settings), do: green("configured")

  ###
  ### API token commands
  ###

  @token_appearance_switches [title: :string, logo: :string, color: :string, theme: :string, greeting: :string, position: :string]

  # `--chat` is a negatable boolean, so `--no-chat` mints a token that may only read.
  @token_permission_switches [chat: :boolean, usage: :boolean, prices: :string, content: :boolean]

  defp token_cmd(["add" | rest]) do
    {opts, _} =
      OptionParser.parse!(rest,
        strict:
          [project: :string, agent: :string, label: :string, widget: :boolean, allowed_origin: :string] ++
            @token_appearance_switches ++ @token_permission_switches
      )

    attrs =
      [
        project: opts[:project],
        agent: opts[:agent],
        label: opts[:label],
        widget: opts[:widget] == true,
        allowed_origin: opts[:allowed_origin]
      ] ++ Keyword.take(opts, Keyword.keys(@token_appearance_switches)) ++ token_permissions(opts)

    if valid_prices?(opts[:prices]) do
      case Config.add_api_token(attrs) do
        {:ok, raw, id} -> print_new_token(raw, id, opts)
        {:error, reason} -> print_token_add_error(reason, opts)
      end
    else
      prices_error()
    end
  end

  defp token_cmd(["list" | _]) do
    case Config.api_tokens() do
      [] ->
        info("no API tokens - the /v1 API is open. lock it with: mix pepe token add")

      tokens ->
        Enum.each(tokens, &print_token_line/1)
    end
  end

  defp token_cmd(["revoke", id | _]) do
    case Config.revoke_api_token(id) do
      :ok -> ok("revoked token #{id}")
      {:error, :not_found} -> error("unknown token id: #{id}")
    end
  end

  defp token_cmd(["permissions", id | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: @token_permission_switches)

    cond do
      not valid_prices?(opts[:prices]) ->
        prices_error()

      token_permissions(opts) == [] ->
        error("nothing to change - pass at least one of --chat/--no-chat, --usage/--no-usage, --prices, --content")

      true ->
        apply_token_permissions(id, token_permissions(opts))
    end
  end

  defp token_cmd(["update", id | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: @token_appearance_switches)

    case Config.update_widget_token(id, Keyword.take(opts, Keyword.keys(@token_appearance_switches))) do
      :ok -> ok("widget token #{id} updated")
      {:error, :not_found} -> error("unknown token id: #{id}")
      {:error, :not_widget} -> error("token #{id} isn't a widget token - only a widget's appearance can be updated")
    end
  end

  defp token_cmd(_) do
    puts("""
    #{bold("mix pepe token")} - API access tokens for /v1

      add [--project CO] [--agent HANDLE] [--label "..."]   mint a token (shown once
          [--no-chat] [--usage] [--prices V] [--content]      for a regular token;
                                                              retrievable via `list`
                                                              for --widget)
      list                                                  list tokens (scope, permissions
                                                              + fingerprint, or a widget
                                                              token's full value)
      permissions ID [--no-chat] [--usage] [--prices V]     change what a token may do,
                     [--content]                             in place (never its secret)
      revoke ID                                             revoke a token
      update ID [--title ...] [--logo ...] [--color ...]    edit a WIDGET token's
             [--theme dark|light] [--greeting ...]           appearance in place -
             [--position left|right]                         never its secret/scope

    No tokens ⇒ the /v1 API is open. The first token locks it: every call then needs
    `Authorization: Bearer pepe_...`. A token scoped to a project reaches only its
    agents; scoped to an agent, only that one.

    #{bold("Permissions")} - scope says whose data; these say what may be done with it.
    A token may chat by default and may NOT read usage, so nothing an existing token
    can do changes.

      --no-chat      may not run agents (a read-only, billing-integration token)
      --usage        may read /v1/usage
      --prices V     how much money it sees: billable (with markup, the default),
                     list (no markup), or all (adds cost + margin - operator only)
      --content      a run's detail may include the prompt and tool arguments/output

    A client's token wants `--no-chat --usage --prices billable`. Give `--prices all`
    or `--content` only to a token you hold yourself.

    --widget mints a public, embeddable-chat-widget token (see `mix pepe token add
    --agent HANDLE --widget --allowed-origin https://example.com`); add appearance
    with --title/--logo/--color/--theme/--greeting/--position on either `add` or
    `update` - a widget token's raw value stays retrievable since it sits in public
    page source already, unlike a regular token's.
    """)
  end

  # `--content` is the flag; `usage_content` is the field. Only keys the operator actually
  # passed are forwarded, so the defaults stay in one place (`Pepe.ApiToken`) rather than
  # being restated here.
  defp token_permissions(opts) do
    [chat: opts[:chat], usage: opts[:usage], usage_content: opts[:content], prices: opts[:prices]]
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
  end

  # A typo in `--prices` would otherwise be narrowed to "billable" down in `Pepe.ApiToken`, and
  # the operator would be told the token was updated while it saw something other than what
  # they asked for. Fail-closed is right; fail-closed and silent is not.
  defp valid_prices?(nil), do: true
  defp valid_prices?(view), do: view in Pepe.ApiToken.price_views()

  defp prices_error,
    do: error("--prices must be one of: #{Enum.join(Pepe.ApiToken.price_views(), ", ")}")

  defp apply_token_permissions(id, changes) do
    case Config.set_api_token_permissions(id, changes) do
      :ok ->
        ok("token #{id} permissions updated")

      {:error, :not_found} ->
        error("unknown token id: #{id}")

      {:error, :widget_cannot_read_usage} ->
        error("a widget token sits in public page source - it can never read usage")

      {:error, :no_permissions} ->
        error("that would leave the token able to do nothing - keep --chat or add --usage")
    end
  end

  defp print_new_token(raw, id, opts) do
    scope = token_scope_label(opts)
    kind = if opts[:widget], do: " (widget)", else: ""
    ok("API token created (id #{green(id)}, scope: #{scope}#{kind})")
    puts("\n  #{bold(raw)}\n")

    if opts[:widget] do
      info("A widget token isn't a secret worth hiding - see it again any time with `mix pepe token list`.")
    else
      info("Save it now - it is shown only once and stored only as a hash.")
    end
  end

  defp token_scope_label(opts) do
    cond do
      opts[:agent] -> "agent #{opts[:agent]}"
      opts[:project] -> "project #{opts[:project]}"
      true -> "default"
    end
  end

  defp print_token_add_error(:widget_needs_agent, _opts),
    do: error("a --widget token must be --agent-locked (a public embed always pins to one agent)")

  defp print_token_add_error(:unknown_project, opts), do: error("unknown project: #{opts[:project]}")
  defp print_token_add_error(:unknown_agent, opts), do: error("unknown agent: #{opts[:agent]}")

  defp print_token_add_error(:agent_out_of_scope, opts),
    do: error("agent #{opts[:agent]} is not in project #{opts[:project] || "(root)"}")

  defp print_token_add_error(:widget_cannot_read_usage, _opts),
    do: error("a widget token sits in public page source - it can never read usage")

  defp print_token_add_error(:no_permissions, _opts),
    do: error("--no-chat without --usage would mint a token that can do nothing")

  defp print_token_add_error(:content_needs_usage, _opts),
    do: error("--content only means something with --usage (it unlocks content on a usage read)")

  defp print_token_line(t) do
    scope = t["agent"] || t["project"] || "default"
    label = if t["label"], do: " - #{t["label"]}", else: ""
    kind = if t["kind"] == "widget", do: " (widget, #{t["allowed_origin"] || "no origin set"})", else: ""
    # A widget token's raw value is retrievable (public page source anyway);
    # a regular token only ever shows its safe fingerprint prefix.
    shown = if t["kind"] == "widget", do: t["token"], else: t["prefix"]
    puts("#{bold(t["id"])}  #{shown}  [#{scope}] #{dim(token_permission_label(t))}#{kind}#{label}")
  end

  defp token_permission_label(t) do
    p = Pepe.ApiToken.permissions(t)

    [chat: p.chat, usage: p.usage, content: p.usage_content]
    |> Enum.filter(fn {_name, on?} -> on? end)
    |> Enum.map(fn {name, _on?} -> to_string(name) end)
    |> then(fn granted -> Enum.join(granted ++ if(p.usage, do: [p.prices], else: []), "+") end)
  end

  ###
  ### watch commands (one-shot "notify me when X")
  ###

  ###
  ### approvals commands (unattended risky tool calls parked for a human's OK)
  ###

  defp approvals_cmd(["list" | _]) do
    case Pepe.Permissions.PendingApprovals.list() do
      [] ->
        info("no approval requests. a risky tool call on a surface with nobody to ask parks one here.")

      records ->
        now = System.system_time(:second)
        Enum.each(records, &print_approval(&1, now))
    end
  end

  defp approvals_cmd(["approve", id | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [always: :boolean])

    case Pepe.Permissions.PendingApprovals.approve(id, always: opts[:always] == true) do
      {:ok, result, delivery, persisted?} ->
        ok("approval #{green(id)} approved - the stored call ran")
        info(String.slice(result, 0, 600))
        approvals_delivery_note(delivery)

        cond do
          opts[:always] and persisted? ->
            info(dim("persisted an `always` grant on the agent - this call shape won't need approval again"))

          opts[:always] ->
            error("could not persist the `always` grant (the agent no longer exists) - this call shape will still ask next time")

          true ->
            :ok
        end

      {:error, error} ->
        approvals_error(id, error)
    end
  end

  defp approvals_cmd(["deny", id | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [reason: :string])

    case Pepe.Permissions.PendingApprovals.deny(id, opts[:reason]) do
      {:ok, _record, delivery} ->
        ok("approval #{id} denied#{if opts[:reason], do: " (your reason was relayed to the agent)", else: ""}")
        approvals_delivery_note(delivery)

      {:error, error} ->
        approvals_error(id, error)
    end
  end

  defp approvals_cmd(_) do
    puts("""
    #{bold("mix pepe approvals")} - risky tool calls parked while nobody was around to authorize them

      list                       show approval requests (pending ones with their expiry)
      approve ID [--always]      run the stored call and deliver its result back into the session;
                                 --always also persists the grant so this call shape stops asking
      deny ID [--reason TEXT]    refuse it; the reason (if given) is relayed to the agent

    When a risky tool call happens on a surface with no human attached (a cron, a webhook,
    the HTTP API), the gate parks it here instead of failing it forever - nothing runs until
    a human answers. Requests expire after 30 minutes; an expired one can no longer be
    approved or denied, and the agent has to ask again.
    """)
  end

  defp print_approval(r, now) do
    state =
      case r.status do
        "pending" -> "pending, expires in #{max(div((r.expires_at || now) - now, 60), 0)}m"
        other -> other
      end

    taint = if r.tainted, do: ", ⚠ tainted run", else: ""
    where = r.session_key || "no session"
    # Shown in full, never truncated: `approve` runs the FULL stored args, so the human
    # must see all of them - a benign-looking prefix can hide the dangerous tail of a
    # long command, and a parked call can originate from a tainted run.
    args = Jason.encode!(r.args)

    puts("#{bold(r.id)} [#{state}] #{r.tool}, #{r.agent || "?"}, #{where}#{taint}\n  #{dim(args)}")
  end

  defp approvals_error(id, :not_found), do: error("unknown approval: #{id}")

  defp approvals_error(id, :expired),
    do: error("approval #{id} expired before anyone answered - nothing was run; the agent has to ask again")

  defp approvals_error(id, {:already, status}),
    do: error("approval #{id} was already #{status} - nothing was run")

  defp approvals_error(id, {:agent_missing, name}),
    do:
      error(
        "the agent \"#{name}\" that approval #{id} was parked for no longer exists - nothing was run; " <>
          "recreate the agent to approve it, or deny the request"
      )

  defp approvals_delivery_note(:delivered),
    do: info(dim("the agent picked the outcome up and its reply was delivered to the conversation's channel"))

  defp approvals_delivery_note(:no_session),
    do: info(dim("no conversation to resume (the run had no session attached) - outcome shown above only"))

  defp approvals_delivery_note({:undelivered, reason}),
    do: info(yellow("the follow-up reply could not be delivered: #{inspect(reason)}"))

  ###
  ### grants commands (the audit trail behind every standing "always allow" grant)
  ###

  defp grants_cmd(["list" | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [agent: :string, all: :boolean])
    records = if opts[:agent], do: Pepe.Permissions.Grants.list(opts[:agent]), else: Pepe.Permissions.Grants.list()
    records = if opts[:all], do: records, else: Enum.filter(records, &is_nil(&1.revoked_at))

    case records do
      [] ->
        info("no standing grants recorded" <> if(opts[:all], do: ".", else: " (pass --all to include revoked ones)."))

      records ->
        Enum.each(records, &print_grant/1)
    end
  end

  defp grants_cmd(["revoke", id | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [by: :string])

    case Pepe.Permissions.Grants.revoke(id, opts[:by] || "cli") do
      {:ok, [_ | _] = revoked} ->
        ok("revoked #{green(id)} - #{Enum.count(revoked)} ledger row(s) for that grant marked revoked")
        info(dim("the agent's auto_approve entry for that tool was removed; it will ask again next time"))

      {:error, :not_found} ->
        error("unknown grant: #{id}")

      {:error, :already_revoked} ->
        error("grant #{id} was already revoked")

      {:error, :unknown_agent} ->
        error("the agent this grant was recorded for no longer exists - nothing was changed, the ledger row still shows it as active")

      {:error, :wildcard_grant} ->
        error(
          "this agent's auto_approve is the bare wildcard \"*\" (every tool, every risk) - revoking one tool would " <>
            "do nothing while it still covers everything, or dropping \"*\" itself would strip trust from every " <>
            "other tool nobody asked to touch. Nothing was changed - edit auto_approve by hand to replace \"*\" " <>
            "with the specific grants this agent actually needs."
        )
    end
  end

  defp grants_cmd(_) do
    puts("""
    #{bold("mix pepe grants")} - the audit trail behind every standing "always allow" grant

      list [--agent NAME] [--all]   active grants (add --all to include revoked ones)
      revoke ID [--by WHO]          undo it: strips the tool's auto_approve entry on the
                                    agent, and marks every ledger row for that agent+tool
                                    as revoked (not just this one - see below)

    Every time a human says "always" (a button tap, a "!always" text reply, `approvals
    approve --always`), it's recorded here: which agent, which tool/risks, who/where it
    came from, and when. auto_approve itself is per-tool, not per-grant-event - two
    grants for the same tool fold into one wider entry - so revoking undoes the tool's
    whole current grant, not just the one event you picked.
    """)
  end

  defp print_grant(g) do
    state = if g.revoked_at, do: "revoked", else: "active"
    where = g.granted_by || "?"
    reason = if g.reason, do: ", #{g.reason}", else: ""
    puts("#{bold(g.id)} [#{state}] #{Pepe.Permissions.Grant.describe(g.grant)}, #{g.agent}, via #{g.source} (#{where})#{reason}")
  end

  defp watch_cmd(["add", description | rest]) do
    {opts, _} =
      OptionParser.parse!(rest,
        strict: [
          probe: :string,
          contains: :string,
          message: :string,
          every: :integer,
          deliver: :string
        ]
      )

    case opts[:probe] do
      nil ->
        error("watch add needs --probe \"<command>\" (agent-checked watches are created from chat)")

      cmd ->
        success = if opts[:contains], do: %{"contains" => opts[:contains]}, else: "exit_zero"

        watch = %Pepe.Config.Watch{
          id: watch_id(description),
          description: description,
          agent: Config.default_agent_name(),
          trigger: %{"type" => "probe", "command" => cmd, "success" => success},
          on_fire: %{"type" => "template", "text" => opts[:message] || "✅ #{description}"},
          origin: watch_origin(opts[:deliver]),
          interval_s: max(opts[:every] || 120, 30),
          state: "pending",
          created: 0
        }

        Config.put_watch(watch)

        ok("watch #{green(watch.id)} created (probe every #{watch.interval_s}s -> #{watch.origin["channel"]})")
    end
  end

  defp watch_cmd(["list" | _]) do
    case Config.watches() do
      [] ->
        info("no watches. create one from chat, or: mix pepe watch add \"site up\" --probe \"curl -sf https://x\"")

      watches ->
        Enum.each(watches, fn w ->
          detail = w.trigger["command"] || w.trigger["prompt"] || ""

          puts(
            "#{bold(w.id)} [#{w.state}] - #{w.description}\n  #{w.trigger["type"]} every #{w.interval_s}s, checks #{w.checks}/#{w.max_checks}, #{String.slice(to_string(detail), 0, 60)}"
          )
        end)
    end
  end

  defp watch_cmd(["pause", id | _]), do: watch_set_state(id, "paused", "paused")

  defp watch_cmd(["resume", id | _]) do
    case Config.get_watch(id) do
      nil ->
        error("unknown watch: #{id}")

      w ->
        Config.put_watch(%{w | state: "pending", next_check: nil})
        ok("watch #{id} resumed")
    end
  end

  defp watch_cmd(["cancel", id | _]) do
    case Config.get_watch(id) do
      nil ->
        error("unknown watch: #{id}")

      _ ->
        Config.delete_watch(id)
        ok("watch #{id} cancelled")
    end
  end

  defp watch_cmd(_) do
    puts("""
    #{bold("mix pepe watch")} - one-shot "notify me when X" watches

      add DESC --probe "<cmd>" [--contains STR] [--message "..."] [--every SECS] [--deliver telegram:<chat>|log]
      list                          show all watches
      pause ID / resume ID          pause or resume a watch
      cancel ID                     delete a watch

    A watch polls a cheap probe and notifies ONCE when it passes, then stops. It's
    durable (survives restarts). Agent-judged watches are created from chat via the
    `watch` tool; the CLI creates probe watches.
    """)
  end

  defp watch_set_state(id, state, label) do
    case Config.get_watch(id) do
      nil ->
        error("unknown watch: #{id}")

      w ->
        Config.put_watch(%{w | state: state})
        ok("watch #{id} #{label}")
    end
  end

  defp watch_origin("telegram:" <> chat),
    do: %{
      "channel" => "telegram",
      "bot" => "default",
      "chat_id" => chat,
      "key" => "telegram:#{chat}"
    }

  defp watch_origin(_), do: %{"channel" => "log"}

  defp watch_id(desc) do
    base =
      desc
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/u, "-")
      |> String.trim("-")
      |> String.slice(0, 30)
      |> then(fn s -> if s == "", do: "watch", else: s end)

    taken = Enum.map(Config.watches(), & &1.id)

    if base in taken,
      do: base <> "-" <> Integer.to_string(System.unique_integer([:positive])),
      else: base
  end

  defp agent_cmd(["add", name | rest]) do
    {opts, _} =
      OptionParser.parse!(rest,
        strict:
          [
            project: :string,
            model: :string,
            prompt: :string,
            description: :string,
            tools: :string,
            can_message: :string,
            can_manage: :string,
            hooks: :string,
            slots: :string,
            max_iterations: :integer,
            temperature: :float,
            triage_model: :string,
            simple_model: :string,
            utility_model: :string,
            langfuse_prompt: :string,
            default: :boolean,
            session_search_project_wide: :boolean,
            admin: :boolean
          ] ++ Enum.map(Pepe.Config.Agent.switches(), &{&1, :boolean})
      )

    with :ok <- validate_scope(name, opts[:project]) do
      save_new_agent(name, opts)
    end
  end

  defp agent_cmd(["list" | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [project: :string, all: :boolean])
    default = Config.default_agent_name()

    agents = if opts[:all], do: Config.agents(), else: Config.agents_in(opts[:project])

    scope_note =
      cond do
        opts[:all] -> " (all scopes)"
        opts[:project] -> " in project #{opts[:project]}"
        true -> ""
      end

    case agents do
      [] ->
        info(
          "no agents#{scope_note}. add one:\n  mix pepe agent add assistant --model <model> --prompt \"You are helpful.\"#{if opts[:project], do: " --project #{opts[:project]}", else: ""}"
        )

      agents ->
        Enum.each(agents, &print_agent_line(&1, default))
    end
  end

  defp agent_cmd(["remove", name | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [project: :string])
    handle = Project.handle(opts[:project], name)

    if Config.get_agent(handle) do
      Config.delete_agent(handle)
      ok("removed agent #{handle}")
    else
      error("unknown agent: #{handle}")
    end
  end

  # Dumps exactly what the model sees as the system message - not just the agent's own
  # `system_prompt` seed, but everything Pepe.Agent.Workspace.system_prompt/1 builds around it
  # (persona/identity/boot files, the behavior contract, the current-time note, the docs/skills
  # indexes). The same assembly every real surface goes through (Session, Runtime, and now the
  # `/v1` API too), printed plainly so it can be read, diffed, or piped straight into a file.
  defp agent_cmd(["prompt", name | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [project: :string])
    handle = Project.handle(opts[:project], name)

    case Config.get_agent(handle) do
      nil -> error("unknown agent: #{handle}")
      agent -> puts(Pepe.Agent.Workspace.system_prompt(agent))
    end
  end

  # What every model call costs before the user says anything: the system prompt sections and
  # the tool specs, heaviest first. Each turn of the tool loop re-sends all of it.
  defp agent_cmd(["footprint", name | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [project: :string, top: :integer])
    handle = Project.handle(opts[:project], name)

    case Config.get_agent(handle) do
      nil ->
        error("unknown agent: #{handle}")

      agent ->
        m = Pepe.Agent.Footprint.measure(agent)
        top = opts[:top] || 10

        puts(bold("system prompt") <> "  ~#{m.prompt_total} tokens")
        Enum.each(m.prompt, fn {label, t} -> puts("  #{String.pad_trailing(label, 22)} #{t}") end)

        puts("\n" <> bold("tools") <> "  ~#{m.tools_total} tokens across #{length(m.tools)}")
        m.tools |> Enum.take(top) |> Enum.each(fn {n, t} -> puts("  #{String.pad_trailing(n, 22)} #{t}") end)

        puts("\n" <> bold("floor per model call") <> "  ~#{m.total} tokens")
    end
  end

  defp agent_cmd(["rename", old, new | _]) do
    case Config.rename_agent(old, new) do
      :ok ->
        ok("agent #{green(old)} -> #{green(new)} (workspace moved)")

      {:error, :not_found} ->
        error("unknown agent: #{old}")

      {:error, :already_exists} ->
        error("an agent named #{new} already exists in that project")

      {:error, :invalid_name} ->
        error("invalid agent name #{inspect(new)} - use letters, digits, - and _ only")
    end
  end

  defp agent_cmd(["route", from, to | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [remove: :boolean, project: :string])
    from = Project.handle(opts[:project], from)
    to = Project.handle(opts[:project], to)

    cond do
      is_nil(Config.get_agent(from)) ->
        error("unknown agent: #{from}")

      is_nil(Config.get_agent(to)) ->
        error("unknown agent: #{to}")

      not Project.same_scope?(from, to) ->
        error("refusing route across projects: #{from} -> #{to}")

      opts[:remove] ->
        Config.disallow_message(from, to)
        ok("removed route #{green(from)} -> #{green(to)}")

      true ->
        Config.allow_message(from, to)
        ok("#{green(from)} -> #{green(to)} (can message)")
    end
  end

  defp agent_cmd(["route" | _]),
    do: error("usage: mix pepe agent route FROM TO [--remove]")

  defp agent_cmd(["manage", from, to | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [remove: :boolean, project: :string])
    from = Project.handle(opts[:project], from)
    to = if to == "*", do: "*", else: Project.handle(opts[:project], to)

    cond do
      is_nil(Config.get_agent(from)) ->
        error("unknown agent: #{from}")

      # `to` may be "*" (all) or a not-yet-created child, so it's not required to exist.
      to != "*" and is_nil(Config.get_agent(to)) ->
        error("unknown agent: #{to}  (use \"*\" for all)")

      opts[:remove] ->
        Config.disallow_manage(from, to)
        ok("revoked: #{green(from)} no longer manages #{green(to)}")

      true ->
        Config.allow_manage(from, to)
        ok("#{green(from)} can now manage #{green(to)}")
    end
  end

  defp agent_cmd(["manage" | _]),
    do: error("usage: mix pepe agent manage ADMIN TARGET [--remove]   (TARGET may be \"*\")")

  # `add` only ever creates (Config.put_new_agent/2 refuses an existing name) - this is
  # the only CLI path to change an already-created agent's tools, the same thing the
  # dashboard's agent edit page and the manage_agent tool's add_tool/remove_tool actions
  # already let you do, just missing here until now. No flag lists rather than writes.
  defp agent_cmd(["tools", name | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [set: :string, add: :string, remove: :string, project: :string])
    handle = Project.handle(opts[:project], name)

    case Config.get_agent(handle) do
      nil -> error("unknown agent: #{handle}")
      agent -> dispatch_agent_tools(agent, opts)
    end
  end

  defp agent_cmd(["tools" | _]),
    do: error("usage: mix pepe agent tools NAME [--set t1,t2|*] [--add t1,t2] [--remove t1,t2] [--project CO]")

  defp agent_cmd(["default", name | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [project: :string])
    handle = Project.handle(opts[:project], name)

    if Config.get_agent(handle) do
      Config.set_default_agent_for(opts[:project], name)
      scope = if opts[:project], do: " for #{opts[:project]}", else: ""
      ok("default agent#{scope} -> #{name}")
    else
      error("unknown agent: #{handle}")
    end
  end

  defp agent_cmd(cmd) when cmd in [[], ["help"]] do
    info("""
    mix pepe agent - manage agents

      add NAME [--model M] [--prompt "..."] [--tools t1,t2] [--hooks h1,h2]
               [--slots slot:plugin,slot2:plugin2] [--can-message b,c]
               [--can-manage x,y|*|none] [--admin] [--default] [--project CO]
      list [--project CO | --all]                          list agents (+ routes)
      prompt NAME [--project CO]                            print the fully-assembled system prompt
      route FROM TO [--remove] [--project CO]              directed A->B messaging
      manage ADMIN TARGET [--remove] [--project CO]        let ADMIN administer TARGET (or "*")
      tools NAME [--set t1,t2|*] [--add t1,t2]
            [--remove t1,t2] [--project CO]                 view or edit an existing agent's tools
      rename OLD NEW                                        rename + move its dir
      remove NAME [--project CO]
      default NAME [--project CO]                           set the (scope) default agent

    Capabilities are controlled by an agent's --tools (a capability = having its
    tool - omit --tools to grant every tool, auto-approved, to a project's first agent;
    any agent after it gets none unless you say otherwise. Passing --can-manage
    (including --can-manage none) on that first agent also keeps --tools/auto-approve at
    their contained defaults - explicitly scoping what it may administer is a deliberate
    call about its authority, and it shouldn't come bundled with unrelated full tool
    access); learning is controlled per-conversation
    by a bot's `trainers` list. --admin is shorthand for --can-manage "*" (this agent
    can administer/train every other agent, e.g. the one bootstrap "boss" agent you
    train the rest through) - it does NOT skip the human-approval gate on risky tool
    calls, only widens which agents it's allowed to reach with manage_agent.
    Add --project CO to scope any of these to a project; without it, the root scope.

    `add` only ever creates - to change an already-created agent's tools, use `agent
    tools`: no flag lists its current tools next to every tool that exists; --set
    replaces the whole list (--set "*" grants everything); --add/--remove adjust it
    incrementally. None of the three touch auto_approve, so a newly added tool still
    prompts for approval until granted that separately, same as any other tool.

    --langfuse-prompt NAME makes this agent's persona come from a Langfuse-managed
    prompt of that name instead of its own --prompt/SOUL.md - edit it in Langfuse and
    the change reaches Pepe within a few minutes, no redeploy. Requires
    LANGFUSE_PUBLIC_KEY/LANGFUSE_SECRET_KEY; falls back to the local prompt untouched
    if Langfuse is unreachable or the name doesn't resolve.
    """)
  end

  defp agent_cmd(other),
    do: error("unknown: mix pepe agent #{Enum.join(other, " ")}  (try: mix pepe agent help)")

  defp dispatch_agent_tools(agent, opts) do
    cond do
      # Every tool, keeping the HTTP calls and MCP tools it was already given one by one.
      opts[:set] == "*" -> save_agent_tools(agent, Enum.uniq(Pepe.Tools.names() ++ agent.tools))
      opts[:set] -> with_known_tools(opts[:set], &save_agent_tools(agent, &1))
      opts[:add] -> with_known_tools(opts[:add], &save_agent_tools(agent, Enum.uniq(agent.tools ++ &1)))
      opts[:remove] -> save_agent_tools(agent, agent.tools -- parse_tools_opt(opts[:remove]))
      true -> list_agent_tools(agent)
    end
  end

  defp with_known_tools(str, fun) do
    tools = parse_tools_opt(str)

    case Enum.reject(tools, &Pepe.Tools.grantable?/1) do
      [] -> fun.(tools)
      unknown -> error("unknown tool(s): #{Enum.join(unknown, ", ")}  (mix pepe agent tools NAME with no flag lists every tool)")
    end
  end

  defp save_agent_tools(agent, tools) do
    case Config.put_agent(%{agent | tools: tools}) do
      :ok -> ok("#{green(agent.name)}: #{format_tool_list(tools)}")
      {:error, reason} -> error("could not save: #{inspect(reason)}")
    end
  end

  defp list_agent_tools(agent) do
    info("#{agent.name}: #{format_tool_list(agent.tools)}")
    info(dim("every tool: #{Enum.join(Pepe.Tools.names() ++ Pepe.Tools.http_names(), ", ")}"))
  end

  defp format_tool_list([]), do: "(no tools)"
  defp format_tool_list(tools), do: Enum.join(tools, ", ")

  defp save_new_agent(name, opts) do
    handle = Project.handle(opts[:project], name)
    agent = new_agent_from_opts(handle, opts)
    overrides = primary_overrides_for(opts)

    case Config.put_new_agent(agent, overrides) do
      :ok ->
        if opts[:default], do: Config.set_default_agent_for(opts[:project], name)
        report_saved_agent(handle, opts)

      {:error, :name_collision} ->
        error("an agent named #{handle} already exists (different capitalization)")

      {:error, :invalid_name} ->
        error("#{handle} isn't a valid handle: use letters, digits, - or _ (optionally project/name)")
    end
  end

  # Re-fetches rather than trusting the pre-write agent struct: whether the primary
  # overrides actually applied was only decided inside Config.put_new_agent/2's CAS
  # closure (see its doc), so this is the only way to report what was really stored.
  defp report_saved_agent(handle, opts) do
    saved = Config.get_agent(handle)
    admin_note = if opts[:admin], do: ", can administer every agent (--admin)", else: ""

    primary_note =
      if saved.auto_approve == ["*"],
        do: ", first agent in its project: born fully permissive, no approval prompts",
        else: ""

    ok("agent #{green(handle)} saved (tools: #{Enum.join(saved.tools, ", ")})#{admin_note}#{primary_note}")
  end

  # Every field below is the CONTAINED default - what a non-first agent gets. Whether this
  # turns out to be its project's first agent, and therefore gets primary_overrides_for/1's
  # overrides applied instead, is decided atomically at write time by
  # Config.put_new_agent/2 - never here, see that function's doc for why.
  defp new_agent_from_opts(handle, opts) do
    %Agent{
      name: handle,
      description: opts[:description],
      model: opts[:model],
      system_prompt: opts[:prompt] || "You are Pepe, a helpful AI agent.",
      tools: parse_tools_opt(opts[:tools]),
      auto_approve: [],
      can_message: parse_can_message_opt(opts[:can_message], handle),
      can_manage: parse_can_manage_opt(opts[:admin], opts[:can_manage], handle),
      hooks: parse_hooks_opt(opts[:hooks]),
      slots: parse_slots_opt(opts[:slots]),
      max_iterations: opts[:max_iterations] || 12,
      temperature: opts[:temperature],
      triage_model: opts[:triage_model],
      simple_model: opts[:simple_model],
      utility_model: opts[:utility_model],
      langfuse_prompt: opts[:langfuse_prompt]
    }
    |> put_new_agent_flags(opts)
  end

  # What a project's first agent gets on top of new_agent_from_opts/1's contained
  # defaults - every tool, auto-approved, super-admin over the (so far empty) project, so
  # it can reach every capability the project's other agents might need to be granted, not
  # just a safe starting subset. Each field only overrides when the operator didn't already
  # make an explicit choice that should win outright:
  #   - an explicit --tools always keeps tools/auto_approve at their contained defaults.
  #   - an explicit --can-manage (including "none") also keeps tools/auto_approve
  #     contained: an operator who explicitly scoped what this agent may administer is
  #     making a deliberate call about its authority, and "you said manage nothing, here's
  #     every tool auto-approved anyway" would contradict that - so --can-manage none on a
  #     project's first agent stays genuinely contained, not just admin-less.
  #   - can_manage's own override only withholds for an explicit --can-manage; --admin
  #     alone (asking for MORE authority, not less) doesn't suppress it.
  defp primary_overrides_for(opts) do
    %{}
    |> put_if(is_nil(opts[:tools]) and is_nil(opts[:can_manage]), tools: Pepe.Tools.names(), auto_approve: ["*"])
    |> put_if(is_nil(opts[:admin]) and is_nil(opts[:can_manage]), can_manage: ["*"])
  end

  defp put_if(overrides, true, fields), do: Enum.into(fields, overrides)
  defp put_if(overrides, false, _fields), do: overrides

  # Every on/off switch comes from `Pepe.Config.Agent.switch_defaults/0`, the same list the
  # `--flag` parsing above is built from.
  defp put_new_agent_flags(agent, opts) do
    agent =
      Enum.reduce(Pepe.Config.Agent.switch_defaults(), agent, fn {key, default}, acc ->
        Map.put(acc, key, Keyword.get(opts, key, default))
      end)

    %{agent | session_search_scope: if(opts[:session_search_project_wide], do: "project", else: "self")}
  end

  defp print_agent_line(a, default) do
    mark = if a.name == default, do: " #{green("(default)")}", else: ""
    routes = if a.can_message == [], do: "", else: "\n  -> #{Enum.join(a.can_message, ", ")}"
    manages = manages_line(a.can_manage)

    puts("#{bold(a.name)}#{mark}\n  model: #{a.model || "(default)"}\n  tools: #{Enum.join(a.tools, ", ")}#{routes}#{manages}")
  end

  # Omitted --tools on a non-primary agent means "born contained" (see new_agent_from_opts/2,
  # which handles the primary-agent "omitted --tools -> every tool" case before ever calling
  # this).
  defp parse_tools_opt(nil), do: []
  defp parse_tools_opt(""), do: []
  defp parse_tools_opt(str), do: str |> String.split(",") |> Enum.map(&String.trim/1)

  # Routes are scoped: a bare peer name resolves into this agent's own project.
  defp parse_can_message_opt(v, _handle) when v in [nil, ""], do: []

  defp parse_can_message_opt(str, handle),
    do: str |> String.split(",") |> Enum.map(&(&1 |> String.trim() |> qualify(handle)))

  # --can-manage: omitted -> nil (itself only); "none" -> [] (nobody); "*" or a
  # comma list -> those. Mirrors Pepe.Config.can_manage?/2. --admin is a shortcut
  # for --can-manage "*" (administer every agent) and wins if both are passed -
  # it does NOT touch auto_approve, so risky tool calls this agent makes still go
  # through the normal human authorization gate on any surface with a human to ask.
  defp parse_can_manage_opt(true, _can_manage, _handle), do: ["*"]
  defp parse_can_manage_opt(_admin, nil, _handle), do: nil
  defp parse_can_manage_opt(_admin, "none", _handle), do: []
  defp parse_can_manage_opt(_admin, "*", _handle), do: ["*"]

  defp parse_can_manage_opt(_admin, str, handle),
    do: str |> String.split(",") |> Enum.map(&(&1 |> String.trim() |> qualify(handle)))

  defp parse_hooks_opt(v) when v in [nil, ""], do: []
  defp parse_hooks_opt(str), do: str |> String.split(",") |> Enum.map(&String.trim/1)

  # --slots memory:example_memory,web_search:other_plugin - an agent's own per-slot
  # occupant override (Pepe.Slots.occupant/2). A malformed pair (no ":") is dropped rather
  # than raising - one typo in a comma list shouldn't refuse the whole agent save.
  defp parse_slots_opt(v) when v in [nil, ""], do: %{}

  defp parse_slots_opt(str) do
    str
    |> String.split(",")
    |> Enum.reduce(%{}, fn pair, acc ->
      case String.split(pair, ":", parts: 2) do
        [slot, occupant] -> put_known_slot(acc, String.trim(slot), String.trim(occupant))
        _ -> acc
      end
    end)
  end

  # An unknown slot name (a typo - "memmory" for "memory") would otherwise persist
  # silently and do nothing, exactly the failure mode `mix pepe policy scope`/`slot set`
  # already refuse outright for the installation-wide setting (`Pepe.Config.put_slot/2`
  # returns `{:error, :unknown_slot}`) - this is that same guard for `agent add --slots`.
  defp put_known_slot(acc, slot, occupant) do
    if slot in Pepe.Slots.names() do
      Map.put(acc, slot, occupant)
    else
      error("--slots: #{inspect(slot)} isn't a known slot (known: #{Enum.join(Pepe.Slots.names(), ", ")}) - skipped")
      acc
    end
  end

  # Only surface management scope when it's beyond the default (itself only).
  defp manages_line(nil), do: ""
  defp manages_line([]), do: "\n  ⚙ manages: nobody"
  defp manages_line(["*"]), do: "\n  ⚙ manages: all agents"
  defp manages_line(list) when is_list(list), do: "\n  ⚙ manages: #{Enum.join(list, ", ")}"

  ###
  ### run / chat
  ###

  defp run_help do
    info("""
    mix pepe run - one-shot prompt, streams the reply to stdout

      run [AGENT] "your prompt"    # AGENT defaults to the default agent

    Sends "your prompt" to the model right away - there's no interactive
    back-and-forth (see `mix pepe chat` for that).
    """)
  end

  # Run toward an outcome instead of for one turn: work, let an independent reviewer
  # check the result against the criterion, retry until it passes or the cap is hit.
  defp goal_cmd(args) do
    {opts, rest, _} =
      OptionParser.parse(args,
        strict: [criteria: :string, max_attempts: :integer, judge: :string, agent: :string]
      )

    objective = Enum.join(rest, " ")
    criteria = opts[:criteria]

    cond do
      objective == "" or is_nil(criteria) ->
        error(~s(usage: mix pepe goal "OBJECTIVE" --criteria "how we know it's done" [--max-attempts N] [--judge MODEL] [--agent NAME]))

      not ensure_configured?() ->
        :ok

      true ->
        do_goal_cmd(objective, criteria, opts)
    end
  end

  defp do_goal_cmd(objective, criteria, opts) do
    agent = opts[:agent] || Config.default_agent_name()
    stream? = Pepe.Agent.stream_for?(agent)
    key = "cli-goal:#{System.unique_integer([:positive])}"
    {:ok, _pid} = Pepe.Agent.SessionSupervisor.ensure(key, agent)

    loop_opts =
      [
        stream: stream?,
        on_event: goal_events(),
        authorize: Pepe.Gateways.TUI.authorizer(),
        ask_user: Pepe.Gateways.TUI.ask_user_fn(),
        max_attempts: opts[:max_attempts]
      ]
      |> then(&if(opts[:judge], do: Keyword.put(&1, :judge_model, opts[:judge]), else: &1))
      |> Enum.reject(fn {_k, v} -> is_nil(v) end)

    case Pepe.Agent.GoalLoop.run(key, objective, criteria, loop_opts) do
      {:ok, :met, answer, n} ->
        if not stream?, do: puts(answer)
        puts("\n✅ Goal met after #{n} attempt(s).")

      {:error, :max_attempts, answer, missing} ->
        if not stream?, do: puts(answer)
        error("\n🛑 Gave up at the attempt cap. Still missing: #{missing}")

      {:error, reason} ->
        error("\n#{inspect(reason)}")
    end
  end

  # The turn's own events render as usual (the console gateway); the goal loop's extra
  # events announce each attempt and the reviewer's verdict.
  defp goal_events do
    stream = Pepe.Gateways.TUI.stream_events()

    fn
      {:goal_attempt, n, max} -> puts("\n── attempt #{n}/#{max} ──")
      {:goal_verdict, true, why} -> puts("\n✅ reviewer: #{why}")
      {:goal_verdict, false, why} -> puts("\n↻ reviewer: #{why}")
      event -> stream.(event)
    end
  end

  defp run_cmd([]), do: error("usage: mix pepe run [AGENT] \"prompt\"")

  defp run_cmd(args), do: if(ensure_configured?(), do: do_run_cmd(args))

  defp do_run_cmd(args) do
    {agent_name, prompt} =
      case args do
        [single] ->
          {nil, single}

        [maybe_agent | rest] ->
          if Config.get_agent(maybe_agent),
            do: {maybe_agent, Enum.join(rest, " ")},
            else: {nil, Enum.join(args, " ")}
      end

    # An agent with hooks configured never streams live deltas - a delta is always the
    # model's raw, un-hooked text (Pepe.Hooks.stream?/1), so a plugin/redaction hook
    # mutating the reply would otherwise already be on screen before it ever ran. Buffer
    # instead: request a non-streaming run and print the final, already-hooked text.
    stream? = Pepe.Agent.stream_for?(agent_name)

    # Reuse the console gateway's rendering + permission prompt for the one-shot.
    case Pepe.Agent.oneshot(agent_name, prompt,
           stream: stream?,
           on_event: Pepe.Gateways.TUI.stream_events(),
           authorize: Pepe.Gateways.TUI.authorizer(),
           ask_user: Pepe.Gateways.TUI.ask_user_fn()
         ) do
      {:ok, content, _msgs} -> if stream?, do: puts(""), else: puts(content)
      {:error, reason} -> error("\n#{inspect(reason)}")
    end
  end

  # The interactive console gateway lives in Pepe.Gateways.TUI; just resolve the
  # agent and hand off. `chat` and `tui` both land here.
  defp tui_cmd(args), do: if(ensure_configured?(), do: do_tui_cmd(args))

  defp do_tui_cmd(args) do
    # Accept the agent as a positional (`tui NAME`) or a flag (`tui --agent NAME`),
    # and an optional `--session KEY` to resume/separate console sessions.
    {opts, rest} =
      OptionParser.parse!(args, strict: [agent: :string, session: :string, project: :string])

    raw = opts[:agent] || List.first(rest)
    agent_name = resolve_tui_agent_name(raw, opts[:project])

    case agent_name && Config.get_agent(agent_name) do
      nil ->
        error("no agent. create one with `mix pepe agent add ...` or pass one: mix pepe tui [--agent NAME]")

      agent ->
        Pepe.Gateways.TUI.start(agent.name, opts[:session])
    end
  end

  defp resolve_tui_agent_name(raw, project) do
    cond do
      raw && project -> Project.handle(project, raw)
      raw -> raw
      project -> Config.default_agent_for(project)
      true -> Config.default_agent_name()
    end
  end

  ###
  ### acp (code editors)
  ###

  # Agent resolution is `tui`'s, not `run`'s: an editor names an agent in its own
  # settings file and gets no second chance to fix a typo, so an unknown name is a
  # hard error rather than something quietly treated as part of a prompt.
  defp acp_cmd(args) do
    {opts, rest} = OptionParser.parse!(args, strict: [agent: :string, project: :string])
    raw = opts[:agent] || List.first(rest)
    agent_name = resolve_tui_agent_name(raw, opts[:project])

    case agent_name && Config.get_agent(agent_name) do
      # Every message here goes to stderr (see `error/1`), which is the only place a
      # failure may be reported on this command: stdout belongs to the protocol.
      nil ->
        error("no agent. create one with `mix pepe agent add ...` or pass one: mix pepe acp [AGENT]")

      agent ->
        Pepe.ACP.Stdio.run(agent.name)
    end
  end

  defp acp_help do
    info("""
    mix pepe acp - talk to an agent from a code editor, over the Agent Client Protocol

      mix pepe acp [AGENT]            # bind the connection to a named agent
      mix pepe acp --agent NAME       # the same, as a flag
      mix pepe acp --project CO       # that project's default agent

    ACP is an open, editor-neutral protocol: JSON-RPC over stdin/stdout, the same
    idea as a language server but for an agent instead of a language. You do not run
    this command yourself - your editor starts it as a child process and speaks to
    it. Point the editor's external/custom agent setting at this command.

    What it supports: opening a session, sending a prompt, streaming the answer and
    each tool call back as it happens, and asking permission before a risky tool
    runs. That last one is the reason to prefer it over a plain API: a tool call
    that needs a human goes to the same gate every other Pepe surface uses, and
    comes out in the editor as a real prompt you answer.

    What it does not support, and says so during the handshake: resuming an earlier
    session, authentication, image/audio attachments, and routing file reads or a
    terminal back through the editor. The agent's own tools already run here.

    Anything the agent may do is the agent's configuration, not the editor's:
    `mix pepe agent list` to see it, `mix pepe tools` for what exists.
    """)
  end

  ###
  ### serve / gateway
  ###

  defp serve_help do
    # The "not `mix pepe serve install`" caveat only makes sense when this text is
    # actually shown with the "mix pepe" prefix - substituting it away (standalone
    # mode) would leave a self-contradictory "not `pepe serve install`" right after
    # instructions for running `pepe serve install`. Drop the caveat there instead.
    install_note =
      if Process.get(:pepe_cli_standalone, false) do
        "`install` registers `serve` with launchd (macOS) or systemd --user (Linux) " <>
          "so it survives logout/reboot and restarts itself if it crashes."
      else
        "`install` registers `serve` with launchd (macOS) or systemd --user (Linux)\n" <>
          "so it survives logout/reboot and restarts itself if it crashes - only\n" <>
          "works from the installed pepe binary, not `mix pepe serve install`."
      end

    info("""
    mix pepe serve - run the OpenAI-compatible HTTP API + WebSocket server

      serve [--port 4000] [--bind lan] [--tunnel]   run in the foreground
      serve install [--port 4000] [--bind lan]      install as a persistent background service
      serve uninstall                       stop and remove the service
      serve status                          is the service installed/running?

    $PORT overrides the default port too; --port takes precedence.

    Tunnel (expose the server publicly via cloudflared, handy for webhooks):
      --tunnel                 quick tunnel with a random trycloudflare.com URL
      --token <TOKEN>          named tunnel with a stable URL you chose in the
                               Cloudflare dashboard (headless; a ${ENV_VAR} ref
                               is interpolated). Add --hostname to print the URL.
      --hostname <HOST>        named tunnel on your own domain after a one-time
                               `cloudflared tunnel login` (no token needed)

    Binds to 127.0.0.1 (loopback) by default - only this machine can reach it.
    --bind lan opts into every interface instead; set a dashboard password
    (mix pepe dashboard password) before doing that, or use --tunnel to expose
    it publicly without widening the bind at all.

    Also starts the messaging gateways (Telegram, ...) alongside the endpoint.

    #{install_note}
    """)
  end

  defp serve_service_cmd(sub, rest) do
    result =
      case sub do
        "install" ->
          {opts, _} = OptionParser.parse!(rest, strict: [port: :integer, bind: :string])
          Pepe.ServiceInstall.install(opts)

        "uninstall" ->
          Pepe.ServiceInstall.uninstall()

        "status" ->
          Pepe.ServiceInstall.status()
      end

    case result do
      {:ok, msg} -> ok(msg)
      {:error, msg} -> error(msg)
    end
  end

  defp serve_cmd(rest) do
    {opts, _, _} = OptionParser.parse(rest, strict: [tunnel: :boolean, hostname: :string, token: :string])
    port = PepeWeb.Endpoint.config(:http)[:port] || 4000

    ok("Pepe serving on http://localhost:#{port}  (override with PORT=NNNN)")

    info("""
      OpenAI API : POST http://localhost:#{port}/v1/chat/completions
      Models     : GET  http://localhost:#{port}/v1/models
      Health     : GET  http://localhost:#{port}/health
      WebSocket  : ws://localhost:#{port}/socket/websocket  (topic agent:default)
    """)

    dashboard_posture()
    if opts[:tunnel] || opts[:hostname] || opts[:token], do: start_tunnel(port, opts)
    Process.sleep(:infinity)
  end

  # Report (and, where risky, warn about) how the dashboard is exposed. The per-request
  # NetworkGuard is the actual enforcement; this just makes the posture visible at boot.
  defp dashboard_posture do
    ip = PepeWeb.Endpoint.config(:http)[:ip]
    loopback? = ip in [{127, 0, 0, 1}, {0, 0, 0, 0, 0, 0, 0, 1}]

    cond do
      Config.dashboard_auth_required?() ->
        ok("dashboard: password protected (login required)")

      loopback? ->
        info(dim("   dashboard: open on localhost only; remote clients are blocked until you set a password"))

      true ->
        info("")
        info(yellow("   dashboard: bound to a public interface with NO password."))
        info(yellow("   Remote access is blocked (fail-closed). To allow it:"))

        info(yellow("     #{Pepe.Invocation.hint(["dashboard", "password"])}   (or bind to 127.0.0.1 and tunnel in)"))
    end
  end

  # Expose the running server through a Cloudflare tunnel and print the public URL. A
  # quick tunnel (random URL) by default; a stable named tunnel when --token or
  # --hostname is given. --token is a secret, so a ${ENV_VAR} reference is interpolated.
  defp start_tunnel(port, opts) do
    if Pepe.Tunnel.available?() do
      token = opts[:token] && Config.interpolate(opts[:token])
      hostname = opts[:hostname]

      info(dim("   #{tunnel_opening_line(token, hostname)}"))

      Pepe.Tunnel.open(port, &print_tunnel_url/1, token: token, hostname: hostname)
    else
      info(yellow("   --tunnel needs cloudflared. #{cloudflared_install_hint()}"))
    end
  end

  defp tunnel_opening_line(token, hostname) do
    cond do
      token && hostname -> "opening a named tunnel to #{hostname} via cloudflared (token)..."
      token -> "opening a named tunnel via cloudflared (token)..."
      hostname -> "opening a named tunnel to #{hostname} via cloudflared..."
      true -> "opening a public tunnel via cloudflared..."
    end
  end

  defp cloudflared_install_hint do
    case :os.type() do
      {:unix, :darwin} ->
        "Install it: brew install cloudflared"

      {:unix, :linux} ->
        asset = "cloudflared-linux-#{linux_arch()}.deb"

        "Install it:\n" <>
          "     curl -LO https://github.com/cloudflare/cloudflared/releases/latest/download/#{asset}\n" <>
          "     sudo dpkg -i #{asset}"

      _ ->
        "See https://pkg.cloudflare.com/ for install instructions."
    end
  end

  defp linux_arch do
    case :erlang.system_info(:system_architecture) |> to_string() do
      "aarch64" <> _ -> "arm64"
      "arm" <> _ -> "arm64"
      _ -> "amd64"
    end
  end

  defp print_tunnel_url(:connected) do
    info("")
    ok("Tunnel connected. Reachable at the public hostname configured for this tunnel in Cloudflare.")
    tunnel_password_warning()
  end

  defp print_tunnel_url(url) when is_binary(url) do
    info("")
    ok("Public URL: #{url}")
    tunnel_password_warning()
  end

  defp tunnel_password_warning do
    unless Config.dashboard_auth_required?() do
      info(
        yellow(
          "   the dashboard is fail-closed over the tunnel until you set a password: #{Pepe.Invocation.hint(["dashboard", "password"])}"
        )
      )
    end
  end

  # Who may train a channel connection (any provider), and, per channel, who may train that one
  # channel instead. A channel's own list wins over the connection's.
  defp gateway_cmd(["trainers", slug | rest]) do
    {opts, _, _} = OptionParser.parse(rest, strict: [channel: :string, set: :string, default: :boolean])

    case Config.get_webhook(slug) do
      nil -> error("no connection named #{slug}")
      entry -> trainers_cmd(slug, entry, opts)
    end
  end

  # Whether a webhook connection answers without an @mention: the connection's default for every
  # channel (`mention_optional`), and, per channel, that channel's own answer, which wins over the
  # default in either direction. A person's decision: the model has no way to change it.
  # Who may approve a risky action by replying in the chat of a webhook connection (Slack, Teams,
  # WhatsApp, ...). A different power from training, so a different list; absent means "the same
  # people as the trainers", which is how every connection worked before this list existed.
  defp gateway_cmd(["approvers", slug | rest]) do
    {opts, _, _} = OptionParser.parse(rest, strict: [set: :string])

    case Config.get_webhook(slug) do
      nil -> error("no connection named #{slug}")
      entry -> approvers_cmd(slug, entry, opts)
    end
  end

  defp gateway_cmd(["mention", slug | rest]) do
    {opts, _, _} = OptionParser.parse(rest, strict: [channel: :string, set: :string, default: :boolean])

    case Config.get_webhook(slug) do
      nil -> error("no connection named #{slug}")
      entry -> mention_cmd(slug, entry, opts)
    end
  end

  defp gateway_cmd(["discord", "list" | _]) do
    case Config.webhooks() |> Enum.filter(fn {_s, e} -> e["provider"] == "discord" end) do
      [] ->
        info(
          "no Discord connections. Add one:\n  mix pepe gateway discord add support --agent <handle> --gateway --bot-token '${DISCORD_TOKEN}'"
        )

      conns ->
        Enum.each(conns, &print_discord_conn_line/1)
    end
  end

  defp gateway_cmd(["discord", "add", slug | rest]) do
    {opts, _, _} =
      OptionParser.parse(rest,
        strict: [
          agent: :string,
          project: :string,
          mode: :string,
          application_id: :string,
          public_key: :string,
          bot_token: :string,
          gateway: :boolean,
          max_attachment_mb: :integer,
          trainers: :string,
          approvers: :string,
          ttl_min: :integer,
          ephemeral: :boolean,
          commands: :boolean,
          agent_switch_locked: :boolean
        ]
      )

    mode = if opts[:mode] == "admin", do: "admin", else: "support"
    opts = default_discord_bot_token(slug, opts)

    case discord_add_error(slug, opts) do
      nil -> save_discord_connection(slug, mode, opts)
      message -> error(message)
    end
  end

  defp gateway_cmd(["discord", "set-agent", slug, agent | _]) do
    case Config.get_webhook(slug) do
      %{"provider" => "discord"} = e ->
        Config.put_webhook(slug, Map.put(e, "agent", agent))
        ok("#{green(slug)} -> agent #{agent}")

      _ ->
        error("unknown discord connection: #{slug}")
    end
  end

  defp gateway_cmd(["discord", "remove", slug | _]) do
    case Config.get_webhook(slug) do
      %{"provider" => "discord"} ->
        Config.delete_webhook(slug)
        ok("#{green(slug)} removed")

      _ ->
        error("unknown discord connection: #{slug}")
    end
  end

  defp gateway_cmd(["discord" | _]) do
    info("""
    mix pepe gateway discord - Discord connections

      add SLUG --agent HANDLE [--project CO] [--mode support|admin]
               slash commands:   --application-id ID --public-key HEX
               channel messages: --gateway --bot-token '${ENV}'
               [--max-attachment-mb N]
               [--trainers none|*|id1,id2] [--ttl-min N] [--ephemeral] [--commands]
               [--agent-switch-locked]
      list                     list connections
      set-agent SLUG HANDLE    rebind a connection to another agent
      remove SLUG              delete a connection

    --gateway makes the bot read ordinary messages, files and voice messages in channels and
    direct messages (a server channel is answered only when the bot is @mentioned or replied
    to; /mention off always in a channel opens it up). Turn on the Message Content intent on the app's Bot page
    to let it read every message. Both need `mix pepe serve`; slash commands also need the
    Interactions Endpoint URL registered in the Discord app.
    """)
  end

  defp gateway_cmd(["telegram", "list" | _]) do
    case Config.telegram_bots() do
      [] ->
        info(dim("no telegram bots configured. add one: mix pepe gateway telegram setup"))

      bots ->
        info(bold("✦ Telegram bots") <> dim(" - one poller per bot, each bound to an agent"))

        Enum.each(bots, &print_telegram_bot_line/1)
    end
  end

  defp gateway_cmd(["telegram", "add", name | rest]) do
    {opts, _, _} =
      OptionParser.parse(rest,
        strict: [
          token: :string,
          agent: :string,
          trainers: :string,
          heartbeat_minutes: :integer,
          heartbeat_hours: :string,
          progress: :string,
          agent_switch_locked: :boolean,
          commands: :boolean
        ]
      )

    cond do
      name == "default" ->
        error("the default bot is managed via: mix pepe gateway telegram setup")

      is_nil(opts[:token]) ->
        error("telegram add needs --token (create a bot with @BotFather)")

      not is_nil(opts[:progress]) and is_nil(valid_progress(opts[:progress])) ->
        error("--progress must be one of: reaction, ambient, off, verbose")

      true ->
        map =
          %{
            "bot_token" => opts[:token],
            "agent" => opts[:agent],
            "trainers" => parse_trainers(opts[:trainers]),
            "heartbeat_minutes" => opts[:heartbeat_minutes],
            "heartbeat_active_hours" => parse_hour_window(opts[:heartbeat_hours]),
            "tool_progress" => valid_progress(opts[:progress]),
            "agent_switch_locked" => opts[:agent_switch_locked],
            "commands" => opts[:commands]
          }
          |> reject_nil_values()

        Config.put_telegram_bot(name, map)
        ok("telegram bot #{green(name)} -> agent #{opts[:agent] || "(default)"}")
        info(dim("run/refresh with: mix pepe gateway telegram  (or restart serve)"))
    end
  end

  defp gateway_cmd(["telegram", "remove", name | _]) do
    cond do
      name == "default" ->
        error("the default bot is managed via: mix pepe gateway telegram setup")

      is_nil(Config.telegram_bot(name)) ->
        error("unknown telegram bot: #{name}")

      true ->
        Config.delete_telegram_bot(name)
        ok("#{green(name)} removed")
    end
  end

  defp gateway_cmd(["telegram" | _]) do
    active = Config.telegram_bots() |> Enum.filter(&Pepe.Gateways.Telegram.bot_active?/1)

    case active do
      [] ->
        error("no Telegram bot token configured. Run: mix pepe gateway telegram setup")

      bots ->
        names = Enum.map_join(bots, ", ", & &1["name"])
        ok("Telegram gateway running (#{length(bots)} bot(s): #{names}). Press Ctrl-C to stop.")
        Process.sleep(:infinity)
    end
  end

  defp gateway_cmd(cmd) when cmd in [[], ["help"]] do
    info("""
    mix pepe gateway - messaging gateways

      CHANNEL add|list|set-agent|remove
                                  any webhook channel, built in or from a plugin
                                  (gateway CHANNEL help lists its fields)

      telegram setup              configure the DEFAULT bot (token, allowlists, agent)
      telegram add NAME --token T [--agent A] [--trainers id1,id2]
                          [--heartbeat-minutes N] [--heartbeat-hours 8-22]
                                  add another bot bound to an agent
                                  (--trainers: who it learns from; omit=everyone, none=nobody)
      telegram list               list configured bots
      telegram remove NAME        delete a named bot
      telegram                    run the gateway - one poller per bot (long-polling)
      trainers SLUG [--set none|*|id1,id2] [--channel C [--set ...|--default]]
                                  who may train a webhook connection, or one channel of it
      approvers SLUG [--set none|*|id1,id2|default]
                                  who may approve a risky action by replying in the chat of a
                                  webhook connection (default: the same people as the trainers)
      mention SLUG [--set optional|required] [--channel C [--set optional|required|--default]]
                                  whether a webhook connection answers without an @mention,
                                  for every channel or for one channel of it
    """)
  end

  defp gateway_cmd(_),
    do: error("usage: mix pepe gateway telegram [setup|add|list|remove]  (or: help)")

  defp discord_add_error(slug, opts) do
    if Config.webhook_exists?(slug),
      do: "a webhook connection named #{slug} already exists",
      else: discord_add_agent_error(opts)
  end

  defp discord_add_agent_error(opts) do
    if is_nil(opts[:agent]),
      do: "discord add needs --agent HANDLE (who answers)",
      else: discord_add_route_error(opts)
  end

  # A missing --bot-token is defaulted (default_discord_bot_token/2, called before this
  # runs) rather than refused - see its own doc for why - so there is nothing left to
  # validate about --gateway on its own here, only the two ways a connection ends up
  # actually reachable at all.
  defp discord_add_route_error(opts) do
    slash? = is_binary(opts[:application_id]) and is_binary(opts[:public_key])
    channel? = opts[:gateway] == true and is_binary(opts[:bot_token])

    if slash? or channel?,
      do: nil,
      else:
        "discord add needs --application-id and --public-key (slash commands), or --gateway with --bot-token (channel messages), or both"
  end

  # `--gateway` with no `--bot-token` used to be a hard error; a token given but unquoted
  # (`--bot-token ${ENV}`) is already expanded by the shell before Mix ever sees it, and
  # lands in config.json as the literal secret. WhatsApp's own `add` already defaults its
  # token to `${WA_TOKEN_<SLUG>}` rather than requiring one spelled out - Discord does the
  # same now, and warns (does not refuse) on a value that looks like neither a `${...}`
  # reference nor a vault ref, since it may well be a real placeholder from a shell that
  # does not expand `${...}` the same way (or the operator's actual, considered choice).
  defp default_discord_bot_token(slug, opts) do
    cond do
      opts[:gateway] != true ->
        opts

      is_binary(opts[:bot_token]) ->
        warn_if_plaintext_token(opts[:bot_token])
        opts

      true ->
        Keyword.put(opts, :bot_token, "${DISCORD_BOT_TOKEN_#{String.upcase(slug)}}")
    end
  end

  defp warn_if_plaintext_token(token) do
    reference? = (String.starts_with?(token, "${") and String.ends_with?(token, "}")) or Pepe.Secrets.Vault.ref?(token)

    unless reference? do
      info(
        dim(
          "warning: --bot-token doesn't look like a ${ENV_VAR} reference or a vault ref (exec:/file:) - " <>
            "it will be stored as given in config.json. If your shell already expanded a ${VAR} you meant to keep " <>
            "literal, quote it next time (--bot-token '${VAR}')."
        )
      )
    end
  end

  @channel_switches [
    agent: :string,
    project: :string,
    mode: :string,
    trainers: :string,
    approvers: :string,
    ttl_min: :integer,
    ephemeral: :boolean,
    commands: :boolean,
    agent_switch_locked: :boolean
  ]

  defp channel_cmd(name, args) do
    if Pepe.Webhooks.provider(name) do
      channel_sub(name, args)
    else
      error("no channel named #{name}. Available: #{Enum.join(Pepe.Webhooks.providers(), ", ")}")
      info(dim("a channel from a plugin appears once it is installed (mix pepe plugin install SRC)"))
    end
  end

  defp channel_sub(name, ["list" | _]) do
    case Enum.filter(Config.webhooks(), fn {_slug, e} -> e["provider"] == name end) do
      [] -> info("no #{name} connections. Add one:
  mix pepe gateway #{name} add NAME --agent HANDLE")
      connections -> Enum.each(connections, &print_channel_line(name, &1))
    end
  end

  defp channel_sub(name, ["add", slug | rest]) do
    fields = Pepe.Webhooks.Setup.schema(name)
    # The names come from the installed provider's own schema, never from what was typed.
    switches = @channel_switches ++ Enum.map(fields, &{String.to_atom(&1["key"]), :string})
    {opts, args, invalid} = OptionParser.parse(rest, strict: switches)

    cond do
      invalid != [] or args != [] ->
        error("not understood: #{Enum.join(Enum.map(invalid, &elem(&1, 0)) ++ args, " ")}")
        channel_sub(name, ["help"])

      Config.webhook_exists?(slug) ->
        error("a webhook connection named #{slug} already exists")

      is_nil(opts[:agent]) ->
        error("#{name} add needs --agent HANDLE (who answers)")

      true ->
        add_channel(name, slug, opts, Map.new(fields, &{&1["key"], opts[String.to_existing_atom(&1["key"])]}))
    end
  end

  defp channel_sub(name, ["set-agent", slug, agent | _]) do
    with_connection(name, slug, fn entry ->
      Config.put_webhook(slug, Map.put(entry, "agent", agent))
      ok("#{green(slug)} -> agent #{agent}")
    end)
  end

  defp channel_sub(name, ["remove", slug | _]) do
    with_connection(name, slug, fn _entry ->
      Config.delete_webhook(slug)
      ok("#{green(slug)} removed")
    end)
  end

  defp channel_sub(name, _) do
    info("""
    mix pepe gateway #{name} - #{Pepe.Webhooks.Setup.title(name)} connections (webhook-based)

      add NAME --agent HANDLE [--project P] [--mode support|admin] [--trainers none|*|id1,id2]
               [--approvers ...] [--ttl-min N] [--ephemeral] [--commands] [--agent-switch-locked]
    #{Enum.map_join(Pepe.Webhooks.Setup.schema(name), "\n", &field_help/1)}
      list                     list connections and their Callback URLs
      set-agent NAME HANDLE    rebind a connection to another agent
      remove NAME              delete a connection

    Served by `mix pepe serve`. Register the printed Callback URL on the platform.
    Give secrets as ${ENV_VAR}, in single quotes so your shell leaves them alone.
    """)
  end

  defp field_help(field) do
    required = if field["required"], do: " (required)", else: ""
    default = if field["default"], do: " [default: #{field["default"]}]", else: ""
    "           --#{Pepe.Webhooks.Setup.flag(field)} VALUE#{required}#{default}
               #{field["label"]}"
  end

  defp add_channel(name, slug, opts, values) do
    schema = Pepe.Webhooks.Setup.schema(name)

    case Pepe.Webhooks.Setup.build(name, slug, opts, values) do
      {:ok, entry} ->
        warn_about_plaintext(schema, values)
        Config.put_webhook(slug, entry)
        ok("#{name} #{green(slug)} [#{entry["mode"]}] -> agent #{entry["agent"]}")
        info("register this Callback URL on the platform:")
        info(bold("   #{Pepe.Webhooks.callback_url(entry["project"], name, slug)}"))
        print_settings(schema, entry["config"])

      {:error, {:missing, field}} ->
        error("#{name} add needs --#{Pepe.Webhooks.Setup.flag(field)} (#{field["label"]})")
    end
  end

  defp with_connection(name, slug, fun) do
    case Config.get_webhook(slug) do
      %{"provider" => ^name} = entry -> fun.(entry)
      _ -> error("unknown #{name} connection: #{slug}")
    end
  end

  defp print_channel_line(name, {slug, e}) do
    puts("#{bold(slug)} [#{e["mode"] || "support"}] -> #{e["agent"] || "(default)"}")
    puts(dim("   #{Pepe.Webhooks.callback_url(e["project"], name, slug)}"))
  end

  # What was saved, so the environment variables to set and the verify token are in sight.
  defp print_settings(fields, config) do
    for field <- fields, value = config[field["key"]] do
      info(dim("   #{field["key"]}: #{shown(field, value)}"))
    end
  end

  # A secret typed literally is never echoed back.
  defp shown(%{"type" => "secret"}, value), do: if(reference?(value), do: value, else: "(set)")
  defp shown(_field, value), do: to_string(value)

  defp warn_about_plaintext(fields, values) do
    for %{"type" => "secret", "key" => key} = field <- fields, value = values[key], not reference?(value) do
      info(
        dim(
          "warning: --#{Pepe.Webhooks.Setup.flag(field)} is not a ${ENV_VAR} reference or a vault ref " <>
            "(exec:/file:), so it is stored as given in config.json."
        )
      )
    end
  end

  defp reference?(value) do
    value = to_string(value)
    (String.starts_with?(value, "${") and String.ends_with?(value, "}")) or Pepe.Secrets.Vault.ref?(value)
  end

  defp print_discord_conn_line({slug, e}) do
    c = e["config"] || %{}
    reads = if c["receive_channel_messages"] == "true", do: "channel messages on", else: "slash commands only"
    puts("#{bold(slug)} [#{e["mode"] || "support"}] -> #{e["agent"] || "(default)"}  (#{reads})")
    puts(dim("   #{Pepe.Webhooks.callback_url(e["project"], "discord", slug)}"))
  end

  defp save_discord_connection(slug, mode, opts) do
    support? = mode == "support"

    entry =
      %{
        "provider" => "discord",
        "project" => blank_default(opts[:project], nil),
        "agent" => opts[:agent],
        "mode" => mode,
        "commands" => Keyword.get(opts, :commands, mode == "admin"),
        "trainers" => parse_trainers(opts[:trainers]) || if(support?, do: [], else: nil),
        "approvers" => Pepe.Webhooks.parse_trainers(opts[:approvers]),
        "ephemeral" => Keyword.get(opts, :ephemeral, support?),
        "agent_switch_locked" => Keyword.get(opts, :agent_switch_locked, false),
        "session_ttl_min" => opts[:ttl_min],
        "config" =>
          %{
            "application_id" => opts[:application_id],
            "public_key" => opts[:public_key],
            "bot_token" => opts[:bot_token],
            "receive_channel_messages" => if(opts[:gateway] == true, do: "true"),
            "max_attachment_mb" => opts[:max_attachment_mb] && Integer.to_string(opts[:max_attachment_mb])
          }
          |> reject_nil_values()
      }
      |> reject_nil_values()

    Config.put_webhook(slug, entry)
    ok("discord #{green(slug)} [#{mode}] -> agent #{opts[:agent]}")
    warn_if_open_admin_gateway(mode, entry)

    if opts[:application_id] do
      info("set this as the app's Interactions Endpoint URL:")
      info(bold("   #{Pepe.Webhooks.callback_url(entry["project"], "discord", slug)}"))
    end

    if opts[:gateway] do
      info(dim("   channel messages are read once `mix pepe serve` is running; enable the Message Content intent on the app's Bot page"))
    end
  end

  # An admin connection gets slash commands and trainer-level reach (`/model`, learning) by
  # default; reading ordinary channel messages on top of that, with no `allowed_numbers` to
  # narrow who it listens to, means everyone who can see the bot in a channel gets that reach.
  # There is no `--allowed-numbers` flag for this command yet (see Config.put_webhook/2 or the
  # dashboard for restricting it), so today this always fires for an unrestricted admin gateway
  # connection - the warning is the whole fix, not a hint the CLI can close on its own.
  defp warn_if_open_admin_gateway("admin", entry) do
    open? = get_in(entry, ["config", "receive_channel_messages"]) == "true" and not is_list(entry["allowed_numbers"])

    if open? do
      info(
        dim(
          "warning: this is an admin connection reading channel messages from anyone, with no allowed_numbers set - " <>
            "restrict who it listens to via the dashboard or config.json before running it for real."
        )
      )
    end
  end

  defp warn_if_open_admin_gateway(_mode, _entry), do: :ok

  defp print_telegram_bot_line(b) do
    state = if Pepe.Gateways.Telegram.bot_active?(b), do: green("active"), else: dim("inactive")
    info("\n#{bold(b["name"])}  [#{state}]")
    info(dim("   agent:    #{b["agent"] || "(default)"}"))
    info(dim("   token:    #{token_hint(b["bot_token"])}"))
    info(dim("   learns from: #{trainers_hint(b["trainers"])}"))
  end

  defp token_hint(nil), do: "(none)"
  defp token_hint("${" <> _ = env), do: env
  defp token_hint(t), do: String.slice(to_string(t), 0, 6) <> "..."

  defp trainers_cmd(slug, _entry, channel: channel, default: true) do
    Config.put_channel_trainers("#{slug}:#{channel}", nil)
    ok("#{channel} follows the connection again")
  end

  defp trainers_cmd(slug, entry, opts) do
    channel = opts[:channel]
    list = Pepe.Webhooks.parse_trainers(opts[:set])

    cond do
      channel && opts[:default] ->
        trainers_cmd(slug, entry, channel: channel, default: true)

      channel && is_binary(opts[:set]) ->
        Config.put_channel_trainers("#{slug}:#{channel}", list)
        ok("#{channel} trainers: #{trainers_label(list)}")

      is_binary(opts[:set]) ->
        Config.put_webhook(slug, Map.put(entry, "trainers", list))
        ok("#{slug} trainers: #{trainers_label(list)}")

      true ->
        show_trainers(slug, entry)
    end
  end

  defp approvers_cmd(slug, entry, opts) do
    case opts[:set] do
      nil ->
        info("#{slug}: #{approvers_label(entry)}")

      "default" ->
        Config.put_webhook(slug, Map.delete(entry, "approvers"))
        ok("#{slug} approvers: #{approvers_label(Map.delete(entry, "approvers"))}")

      text ->
        list = Pepe.Webhooks.parse_trainers(text) || []
        Config.put_webhook(slug, Map.put(entry, "approvers", list))
        ok("#{slug} approvers: #{trainers_label(list)}")
    end
  end

  defp approvers_label(%{"approvers" => list}) when is_list(list), do: trainers_label(list)

  defp approvers_label(entry) do
    case Pepe.Webhooks.Approval.approvers(entry) do
      [] -> "no one (nobody can be asked, a risky action waits for an operator)"
      list -> "#{trainers_label(list)} (the same as the trainers)"
    end
  end

  defp show_trainers(slug, entry) do
    info("#{slug}: #{trainers_label(entry["trainers"])}")

    for {key, list} <- Config.channel_trainers_all(), String.starts_with?(key, slug <> ":") do
      info("  #{String.replace_prefix(key, slug <> ":", "")}: #{trainers_label(list)}")
    end

    :ok
  end

  defp mention_cmd(slug, entry, opts) do
    channel = opts[:channel]
    value = parse_mention_value(opts[:set])

    cond do
      value == :error ->
        error("--set must be optional (answers without a mention) or required")

      channel && opts[:default] ->
        Config.put_channel_mention("#{slug}:#{channel}", nil)
        ok("#{channel} follows the connection again: #{mention_label(Pepe.Webhooks.connection_mention_optional?(entry))}")

      channel && is_boolean(value) ->
        Config.put_channel_mention("#{slug}:#{channel}", value)
        ok("#{channel}: #{mention_label(value)} (this channel's own setting)")

      is_boolean(value) ->
        Config.put_webhook(slug, if(value, do: Map.put(entry, "mention_optional", true), else: Map.delete(entry, "mention_optional")))
        ok("#{slug}: #{mention_label(value)} in every channel without a setting of its own")

      true ->
        show_mention(slug, entry)
    end
  end

  defp show_mention(slug, entry) do
    info("#{slug}: #{mention_label(Pepe.Webhooks.connection_mention_optional?(entry))} (the connection's default)")

    for {key, value} <- Config.channel_mentions_all(), String.starts_with?(key, slug <> ":") do
      info("  #{String.replace_prefix(key, slug <> ":", "")}: #{mention_label(value)} (own)")
    end

    :ok
  end

  defp parse_mention_value(nil), do: nil
  defp parse_mention_value("optional"), do: true
  defp parse_mention_value("required"), do: false
  defp parse_mention_value(_other), do: :error

  defp mention_label(true), do: "answers without a mention"
  defp mention_label(false), do: "a mention is required"

  defp trainers_label(nil), do: "the default (everyone in an admin connection, no one in a support one)"
  defp trainers_label([]), do: "no one"
  defp trainers_label(["*"]), do: "everyone"
  defp trainers_label(list), do: Enum.join(list, ", ")

  defp trainers_hint(nil), do: "everyone (default)"
  defp trainers_hint([]), do: "no one"
  defp trainers_hint(["*"]), do: "everyone"
  defp trainers_hint(list) when is_list(list), do: Enum.join(list, ", ")
  defp trainers_hint(_), do: "everyone"

  # --trainers: omitted -> nil (default: everyone); "*" -> ["*"] (everyone, explicit);
  # "none"/"" -> [] (no one); "id1,id2" -> [id1, id2] (only those user ids).
  defp valid_progress(m) when m in ~w(reaction ambient off verbose), do: m
  defp valid_progress(_), do: nil

  defp parse_hour_window(nil), do: nil

  defp parse_hour_window(str) do
    case String.split(str, "-") do
      [a, b] ->
        with {start, ""} <- Integer.parse(String.trim(a)),
             {finish, ""} <- Integer.parse(String.trim(b)) do
          [start, finish]
        else
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp parse_trainers(nil), do: nil
  defp parse_trainers(str) when str in ["", "none"], do: []
  defp parse_trainers("*"), do: ["*"]

  defp parse_trainers(str) do
    str
    |> String.split(",")
    |> Enum.flat_map(fn s ->
      case Integer.parse(String.trim(s)) do
        {n, _} -> [n]
        :error -> []
      end
    end)
  end

  # Interactive Telegram config - token, optional agent, optional chat allowlist.
  defp telegram_setup do
    current = Config.telegram()

    info(bold("Telegram gateway setup"))
    info(dim("Create a bot with @BotFather (https://t.me/BotFather), then paste its token.\n"))

    token =
      case Pepe.TUI.input(
             label: "Bot token (or ${ENV_VAR}; blank keeps current):",
             secret: true,
             optional: true
           ) do
        blank when blank in [nil, ""] -> current["bot_token"]
        value -> value
      end

    if presence(token) do
      base = %{
        "bot_token" => token,
        "allowed_chats" => prompt_id_list("Allowed chat ids", current["allowed_chats"] || []),
        "allowed_users" => prompt_id_list("Allowed user ids", current["allowed_users"] || []),
        "require_mention" => prompt_require_mention(current),
        "agent" => prompt_gateway_agent(current["agent"])
      }

      base |> reject_nil_values() |> Config.put_telegram()

      ok("Telegram configured.")
      info(dim("Start it with:  mix pepe gateway telegram"))
    else
      error("a bot token is required; aborting.")
    end
  end

  defp prompt_gateway_agent(current) do
    case agent_names() do
      [] ->
        current

      names ->
        default_label = "(use the default agent)"

        case Pepe.TUI.select([default_label | names],
               label: bold("Which agent answers on Telegram?")
             ) do
          ^default_label -> nil
          name -> name
        end
    end
  end

  defp prompt_id_list(label, current) do
    hint =
      if current == [], do: "blank = no restriction", else: "current: #{Enum.join(current, ", ")}"

    case Pepe.TUI.input(label: "#{label}, comma-separated (#{hint}):", optional: true) do
      blank when blank in [nil, ""] ->
        current

      str ->
        str
        |> String.split(",")
        |> Enum.map(&(&1 |> String.trim() |> Integer.parse()))
        |> Enum.flat_map(fn
          {n, _} -> [n]
          :error -> []
        end)
    end
  end

  defp prompt_require_mention(current) do
    Owl.IO.confirm(
      message: "In group chats, only reply when the bot is @mentioned?",
      default: current["require_mention"] != false
    )
  end

  defp reject_nil_values(map), do: Map.reject(map, fn {_k, v} -> is_nil(v) end)

  ###
  ### misc
  ###

  # Guided, end-to-end onboarding: provider -> auth -> model -> agent -> tools, then
  # everything is saved and set as default. The interactive controls come from
  # Owl (select / multiselect / input) so we don't hand-roll a TUI.
  # First run walks the full wizard; later runs open a menu to (re)configure parts.
  defp setup do
    if configured?() do
      announce_backup(Config.backup())
      Config.update(& &1)
      config_menu()
    else
      maybe_choose_home()
      Config.update(& &1)
      first_run_setup()
    end
  end

  defp announce_backup(nil), do: :ok

  defp announce_backup(bak) do
    info(
      dim("backed up your config to #{Config.short_path(bak)}  (restore: cp #{Config.short_path(bak)} #{Config.short_path(Config.path())})")
    )
  end

  # First run only: show where everything will be stored, and let the user relocate it.
  # A chosen path is set for this process and offered for their shell profile so future
  # runs (which read PEPE_HOME) find it - it can't live in the config, since the config
  # is what lives at that path.
  defp maybe_choose_home do
    current = Config.home()
    info(bold("Storage location"))
    info("Pepe keeps its config, data and workspaces under:")
    info("  " <> green(Config.short_path(current)) <> dim("  (#{current})"))

    case Pepe.TUI.input(label: "Press Enter to use it, or type another folder:", optional: true) |> presence() do
      nil ->
        :ok

      typed ->
        expanded = Path.expand(typed)

        if expanded != current do
          File.mkdir_p!(expanded)
          System.put_env("PEPE_HOME", expanded)
          ok("storing everything under #{green(Config.short_path(expanded))}")
          offer_persist_home(expanded)
        end
    end

    info("")
  end

  defp print_storage_summary do
    info("\n" <> bold("Where Pepe keeps everything") <> dim(" (all hand-editable):"))
    info("  config : " <> Config.short_path(Config.path()))
    info("  data   : " <> Config.short_path(Path.join(Config.home(), "data")))
    info("  agents : " <> Config.short_path(Path.join(Config.home(), "agents")))
  end

  defp offer_persist_home(path) do
    line = ~s(export PEPE_HOME="#{path}")

    if ask_yes?("Add this to your shell profile so future runs use it?\n  " <> dim(line)) do
      case persist_env_line(line) do
        {:ok, rc} ->
          ok("added to #{Config.short_path(rc)} - open a new shell, or run: source #{Config.short_path(rc)}")

        :error ->
          info(dim("couldn't find a shell profile - set it yourself: #{line}"))
      end
    else
      info(dim("remember to set it, or future runs use the default location: #{line}"))
    end
  end

  # Idempotent append of an env line to the user's shell rc (never duplicates it).
  defp persist_env_line(line) do
    case shell_rc() do
      nil ->
        :error

      rc ->
        body =
          case File.read(rc) do
            {:ok, b} -> b
            _ -> ""
          end

        unless String.contains?(body, line) do
          File.write!(rc, "\n# pepe storage location\n#{line}\n", [:append])
        end

        {:ok, rc}
    end
  end

  defp shell_rc do
    home = System.user_home!()
    shell = System.get_env("SHELL") || ""

    cond do
      String.contains?(shell, "zsh") -> Path.join(home, ".zshrc")
      String.contains?(shell, "bash") -> Path.join(home, ".bashrc")
      File.exists?(Path.join(home, ".zshrc")) -> Path.join(home, ".zshrc")
      File.exists?(Path.join(home, ".bashrc")) -> Path.join(home, ".bashrc")
      true -> nil
    end
  end

  # A model connection is the one thing every run/chat needs; offer setup right there
  # (or, with no TTY, say what to run) instead of a bare "not configured" failure.
  defp ensure_configured? do
    cond do
      configured?() ->
        true

      interactive?() ->
        info(yellow("Pepe isn't set up yet") <> dim(" (no model connection)."))

        if ask_yes?("Run setup now?") do
          first_run_setup()
          configured?()
        else
          info("Run " <> bold("mix pepe setup") <> " when you're ready.")
          false
        end

      true ->
        error("not configured - run `pepe setup` first (it needs a model connection)")
        false
    end
  end

  defp interactive?, do: match?({:ok, _}, :io.columns())

  defp ask_yes?(question) do
    case Pepe.TUI.input(label: question <> " [Y/n]", optional: true) do
      v when v in [nil, ""] -> true
      v -> String.downcase(String.trim(v)) in ["y", "yes", "s", "sim"]
    end
  end

  defp configured?, do: Config.models() != [] or Config.agents() != []

  # Subsequent runs: pick what to add/reconfigure instead of redoing every step.
  defp config_menu do
    info(bold("Pepe setup") <> dim(" - you're already configured. What do you want to do?\n"))

    options = [
      {:model, "Model connection - add or switch the default"},
      {:agent, "Agent - add or set the default"},
      {:channel, "Channels - Telegram, Slack, Discord, Teams, ..."},
      {:dashboard, "Dashboard - password and remote access"},
      {:migrate, "Import from another runtime - existing agents and models"},
      {:plugin, "Plugins - install a channel or tool"},
      {:privacy, "Privacy - redact PII before it reaches a model"},
      {:media, "Media - voice replies (TTS) and voice-note transcription"},
      {:skills, "Skills - the curator that tidies skills agents wrote on their own"},
      {:language, "Language for system messages"},
      {:timezone, "Default timezone for scheduled tasks"},
      {:sandbox, "Sandbox - isolate the shell tools (bash / run_script)"},
      {:full, "Run the full guided setup"},
      {:done, "Done"}
    ]

    {action, _label} =
      Pepe.TUI.select(options,
        label: bold("Configure:"),
        render_as: fn {_a, label} -> label end
      )

    handle_config_action(action)
  end

  defp handle_config_action(:done), do: ok("Done.")
  defp handle_config_action(:full), do: first_run_setup()
  defp handle_config_action(:model), do: then_menu(fn -> model_cmd([]) end)
  defp handle_config_action(:agent), do: then_menu(fn -> add_agent() end)
  defp handle_config_action(:channel), do: then_menu(&setup_channel/0)
  defp handle_config_action(:dashboard), do: then_menu(&setup_dashboard/0)
  defp handle_config_action(:migrate), do: then_menu(&setup_migrate/0)
  defp handle_config_action(:plugin), do: then_menu(&setup_plugin/0)
  defp handle_config_action(:privacy), do: then_menu(&setup_privacy/0)
  defp handle_config_action(:media), do: then_menu(&setup_media/0)
  defp handle_config_action(:skills), do: then_menu(&setup_skills/0)
  defp handle_config_action(:language), do: then_menu(&setup_language/0)
  defp handle_config_action(:timezone), do: then_menu(&setup_timezone/0)
  defp handle_config_action(:sandbox), do: then_menu(&setup_sandbox/0)

  defp then_menu(fun) do
    fun.()
    config_menu()
  end

  # --- setup: channels --------------------------------------------------------------

  defp setup_channel do
    options = [{"telegram", "Telegram (bot poller)"} | Enum.map(Pepe.Webhooks.providers(), &{&1, channel_label(&1)})]
    {which, _} = Pepe.TUI.select(options, label: bold("\nWhich channel?"), render_as: fn {_a, l} -> l end)
    if which == "telegram", do: telegram_setup(), else: setup_webhook_connection(which)
  end

  defp channel_label(name) do
    mod = Pepe.Webhooks.provider(name)
    # Code.ensure_loaded? first: function_exported?/3 is false for a not-yet-loaded
    # module, which under `mix pepe` (lazy loading) would silently skip the label.
    label = if Code.ensure_loaded?(mod) and function_exported?(mod, :label, 0), do: mod.label(), else: name
    "#{label} (webhook)"
  end

  defp setup_webhook_connection(provider) do
    mod = Pepe.Webhooks.provider(provider)
    # Code.ensure_loaded? first (see channel_label): otherwise, under `mix pepe`,
    # the provider module isn't loaded yet, function_exported?/3 returns false, and
    # the schema comes back empty - so NO credential fields get prompted and a
    # broken, empty-config connection is saved. Embedded releases preload modules
    # so they dodged this, but the guard was still wrong.
    schema =
      if Code.ensure_loaded?(mod) and function_exported?(mod, :config_schema, 0),
        do: mod.config_schema(),
        else: []

    slug = Pepe.TUI.input(label: "Connection name (slug):", optional: true) |> blank_default(provider)
    agent = pick_setup_agent()

    config =
      Enum.reduce(schema, %{}, fn field, acc ->
        case prompt_config_field(field) do
          "" -> acc
          value -> Map.put(acc, field["key"], value)
        end
      end)

    Config.put_webhook(slug, %{"provider" => provider, "agent" => agent, "mode" => "support", "config" => config})
    ok("channel #{green(provider)} connected as #{slug}")
    info(dim("Paste this into #{provider} as its webhook URL:\n  #{Pepe.Webhooks.callback_url(nil, provider, slug)}"))
  end

  # A channel config field is required unless it's a `select` (those carry a
  # default) or explicitly opts out with `"required" => false`. So every
  # credential/id (bot token, signing secret, ...) must be filled - a blank one
  # would silently create a broken, non-authenticating connection.
  @doc false
  def required_config_field?(field), do: field["type"] != "select" and field["required"] != false

  # A `${ENV_VAR}` reference counts as filled (that's how secrets are meant to be
  # given). On a blank required field, re-prompt with a clear, localized message.
  defp prompt_config_field(field) do
    required? = required_config_field?(field)
    hint = if field["type"] == "secret", do: dim(gettext(" (a ${ENV_VAR} reference is fine)")), else: ""
    tag = if required?, do: "", else: dim(gettext(" (optional)"))
    value = Pepe.TUI.input(label: "#{field["label"]}#{tag}#{hint}:", optional: true) |> to_string() |> String.trim()

    cond do
      value != "" ->
        value

      required? ->
        error(gettext("\"%{field}\" is required. Please enter it (a ${ENV_VAR} reference is fine).", field: field["label"]))
        prompt_config_field(field)

      true ->
        ""
    end
  end

  defp pick_setup_agent do
    case agent_names() do
      [] ->
        Config.default_agent_name()

      names ->
        {agent, _} = Pepe.TUI.select(Enum.map(names, &{&1, &1}), label: "Which agent handles it?", render_as: fn {_a, l} -> l end)
        agent
    end
  end

  # --- setup: dashboard, migrate, plugins, privacy ----------------------------------

  defp setup_dashboard do
    dashboard_cmd([])

    if not Config.dashboard_auth_required?() and Owl.IO.confirm(message: "\nSet a dashboard password now?", default: false) do
      pass = Pepe.TUI.input(label: "Password (or a ${ENV_VAR} reference):", secret: true)
      if pass not in [nil, ""], do: dashboard_cmd(["password", pass])
    end
  end

  defp setup_migrate do
    case detected_sources() do
      [] ->
        info("No importable install found in the default locations.")
        info(dim("Point at one: mix pepe migrate <source> --from PATH"))

      detected ->
        {src, _} = Pepe.TUI.select(Enum.map(detected, &{&1, &1}), label: bold("\nImport from:"), render_as: fn {_a, l} -> l end)
        run_migrate(src, dry_run: true)
        if Owl.IO.confirm(message: "\nApply this import?", default: false), do: run_migrate(src, [])
    end
  end

  defp detected_sources, do: Pepe.Migrate.detected()

  defp setup_plugin do
    src = Pepe.TUI.input(label: "Plugin source (a local path, a .tar.gz, or a GitHub repo URL):", optional: true)
    if src not in [nil, ""], do: plugin_install(src, force: false)
  end

  defp setup_privacy do
    info("Privacy hooks redact PII before it reaches a model.")
    info(dim("Configure them in the dashboard (Privacy tab), or with: mix pepe hooks"))

    if Owl.IO.confirm(message: "Show the current hooks now?", default: false), do: hooks_cmd(["list"])
  end

  defp setup_skills do
    info(
      bold("Skills") <>
        dim(" - the curator tidies skills an agent wrote on its own: unused ones are marked stale, then archived (never deleted).")
    )

    info(dim("Skills you wrote, installed ones and pinned ones are never touched. `mix pepe skill curator status` shows what it is doing."))

    enabled =
      ask_yes?(
        "Let the curator run on its own?" <> dim(" (currently #{if Pepe.Skills.Curator.Settings.enabled?(), do: "on", else: "off"})")
      )

    put_curator_setting("enabled", enabled)

    if enabled do
      put_curator_days("stale_after_days", "Mark a skill stale after how many unused days?")
      put_curator_days("archive_after_days", "Archive it after how many unused days?")

      merge? = ask_yes?("Also merge overlapping skills into broader ones? (costs a model run each time)")
      put_curator_setting("consolidate", merge?)
    end
  end

  defp put_curator_days(key, question) do
    current = Pepe.Skills.Curator.Settings.get(key)
    answer = Pepe.TUI.input(label: "#{question} [#{current}]", optional: true) |> blank_default(to_string(current))
    put_curator_setting(key, answer)
  end

  defp put_curator_setting(key, value) do
    case Pepe.Skills.Curator.Settings.put(key, value) do
      :ok -> ok("#{key} = #{Pepe.Skills.Curator.Settings.get(key)}")
      {:error, message} -> error(message)
    end
  end

  defp setup_media do
    info(bold("Media") <> dim(" - voice replies (text-to-speech) and voice-note transcription"))
    setup_tts()
    setup_audio()
  end

  defp setup_tts do
    tts = Config.media()["tts"] || %{}

    current =
      if tts["model"],
        do: " " <> dim("(currently: #{tts["model"]}, voice #{tts["voice"] || "alloy"})"),
        else: " " <> dim("(currently off)")

    if ask_yes?("Reply to a voice note with a voice note (TTS)?" <> current) do
      case pick_media_model() do
        nil ->
          info(dim("no model connections yet - add one first (mix pepe model add), then come back"))

        name ->
          voice = Pepe.TUI.input(label: "Voice:", optional: true) |> blank_default(tts["voice"] || "alloy")
          Config.put_media("tts", %{"model" => name, "voice" => voice})
          ok("voice replies on, using #{green(name)} (voice: #{voice})")
      end
    else
      if tts != %{} do
        Config.put_media("tts", %{})
        info(dim("voice replies off"))
      end
    end
  end

  defp setup_audio do
    audio = Config.media()["audio"] || %{}

    info(dim("\nVoice-note transcription: unset, a connection already known to transcribe (OpenAI, Groq) is used automatically."))

    current = if audio["model"], do: " " <> dim("(currently: #{audio["model"]})"), else: ""

    if ask_yes?("Point transcription at a specific model connection?" <> current) do
      case pick_media_model() do
        nil ->
          info(dim("no model connections yet - add one first (mix pepe model add), then come back"))

        name ->
          Config.put_media("audio", Map.put(audio, "model", name))
          ok("audio transcription -> #{green(name)}")
      end
    end
  end

  defp pick_media_model do
    case model_names() do
      [] ->
        nil

      names ->
        {name, _} =
          Pepe.TUI.select(Enum.map(names, &{&1, &1}), label: "Which model connection?", render_as: fn {_a, l} -> l end)

        name
    end
  end

  defp first_run_setup do
    info(bold("Welcome to Pepe setup") <> " - let's get you ready.\n")
    setup_language()

    info("\n" <> bold("Step 1/2, Model connection"))

    case choose_provider() do
      {nil, _, _} ->
        error("no provider selected; setup aborted.")

      {base_url, api_key, oauth} ->
        name =
          Pepe.TUI.input(label: "Name this connection:", optional: true)
          |> blank_default(default_conn_name(base_url))
          |> ensure_unique(model_names(), "model connection")

        case pick_model(base_url, api_key) do
          nil ->
            error("no model selected; setup aborted.")

          model_id ->
            Config.put_model(%Model{
              name: name,
              base_url: base_url,
              api_key: api_key,
              oauth: oauth,
              model: model_id,
              api: api_for(base_url)
            })

            Config.set_default_model(name)
            ok("model #{green(name)} -> #{model_id}")

            info("\n" <> bold("Step 2/2, Agent"))
            add_agent(true)
            maybe_setup_telegram()
            maybe_setup_migrate()
            maybe_setup_dashboard()
            print_storage_summary()
            info("\n" <> green("✓ All set!") <> "  Try:  " <> bold("pepe run \"hello\""))
            info(dim("More anytime: rerun " <> bold("mix pepe setup") <> dim(" for channels, plugins, privacy and dashboard.")))
        end
    end
  end

  defp setup_language do
    {code, _label} =
      Pepe.TUI.select(Config.locales(),
        label: bold("Language for system messages") <> dim(" (current: #{Config.locale()})"),
        render_as: fn {_code, label} -> label end
      )

    Config.set_locale(code)
    # Apply immediately so the rest of the wizard (and every menu hint) is shown
    # in the language just picked, not the previous one.
    Config.put_locale()
    ok(gettext("language set to %{code}", code: code))
  end

  # Default timezone for scheduled tasks that don't name their own. Free-text so any
  # IANA zone works ("America/Sao_Paulo", "Europe/Berlin", ...); a task can still
  # override it. Blank keeps the current value.
  defp setup_timezone do
    tz =
      Pepe.TUI.input(
        label:
          "Default timezone for scheduled tasks" <>
            dim(" (current: #{Config.default_timezone()})") <> ":",
        optional: true
      )
      |> blank_default(Config.default_timezone())

    case DateTime.now(tz) do
      {:ok, _} ->
        Config.set_default_timezone(tz)
        ok("timezone -> #{tz}")

      _ ->
        error("unknown timezone: #{tz} - keeping #{Config.default_timezone()}")
    end
  end

  # Choose how the shell tools (bash/run_script) run. Guardrails (blocking catastrophic
  # commands) and the approval gate are always on; this adds strong OS-level isolation.
  defp setup_sandbox do
    info(
      dim(
        "The shell tools always run behind the approval gate and guardrails. " <>
          "A sandbox adds real isolation, so an auto-approved agent can't touch the host."
      )
    )

    options =
      [
        {"none", "None - run on the host (approval + guardrails still apply)"},
        {"docker", "Docker/Podman container - portable (Linux/macOS/Windows)"}
      ] ++
        case :os.type() do
          {:unix, :darwin} -> [{"macos", "sandbox-exec (macOS, lightweight)"}]
          {:unix, _} -> [{"firejail", "firejail (Linux, lightweight)"}]
          _ -> []
        end

    {kind, _} =
      Pepe.TUI.select(options,
        label: bold("Sandbox for the shell tools:"),
        render_as: fn {_k, label} -> label end
      )

    case kind do
      "none" ->
        Config.set_sandbox(nil)
        ok("sandbox -> none (host)")

      _ ->
        case Pepe.Sandbox.install_wrapper(kind) do
          {:ok, path} ->
            Config.set_sandbox(path)
            ok("sandbox -> #{kind}  (#{path})")
            check_sandbox_tool(kind)

          {:error, _} ->
            error("could not set up the #{kind} wrapper")
        end
    end
  end

  # Warn (don't auto-install) if the chosen sandbox's tool isn't on PATH.
  defp check_sandbox_tool(kind) do
    {tool, hint} =
      case kind do
        "docker" -> {"docker", "install Docker Desktop / Podman, or set PEPE_SANDBOX_RUNTIME=podman"}
        "firejail" -> {"firejail", "install it, e.g. `sudo apt install firejail`"}
        "macos" -> {"sandbox-exec", "it ships with macOS; nothing to install"}
        _ -> {nil, nil}
      end

    cond do
      is_nil(tool) -> :ok
      System.find_executable(tool) -> ok("#{tool} is available")
      true -> error("#{tool} is not on PATH yet - #{hint}")
    end
  end

  # Add an agent bound to the current default model connection. The `primary?`
  # agent - the one created on first setup - is the owner's own agent, so it's born
  # omnipotent: every tool, super-admin over all agents, and auto-approval of all
  # tools (no permission prompts), so it can do anything via chat from the start.
  defp add_agent(primary? \\ false) do
    # The very first agent of the root project is always the primary (omnipotent) one,
    # whatever path created it - both callers of add_agent/1 (first-run setup, and the
    # interactive "add agent" menu) only ever operate in the root scope, never inside a
    # named project, so agents_in(nil) == [] is exactly the right check here (not
    # agent_names() == [], which would wrongly stay false forever once ANY project anywhere
    # has an agent, even one that has nothing to do with root). This is a plain read, not the
    # atomic Config.put_new_agent/2 the CLI/manage_agent entry points need - safe here only
    # because this wizard is a single interactive human in one local process, never driven
    # concurrently or with an operator-controlled project argument the way those two are.
    primary? = primary? or Config.agents_in(nil) == []

    agent_name =
      Pepe.TUI.input(label: "Agent name:", optional: true)
      |> blank_default("assistant")
      |> ensure_unique(agent_names(), "agent")

    system_prompt =
      Pepe.TUI.input(label: "System prompt:", optional: true)
      |> blank_default("You are Pepe, a helpful AI agent.")

    tools = if primary?, do: Pepe.Tools.names(), else: pick_tools()

    Config.put_agent(%Agent{
      name: agent_name,
      model: Config.default_model_name(),
      system_prompt: system_prompt,
      tools: tools,
      auto_approve: if(primary?, do: ["*"], else: []),
      can_manage: if(primary?, do: ["*"], else: nil),
      max_iterations: 12
    })

    Config.set_default_agent(agent_name)

    if primary? do
      ok("agent #{green(agent_name)} - full access (all tools, super-admin, no prompts)")
    else
      ok("agent #{green(agent_name)} (tools: #{Enum.join(tools, ", ")})")
    end

    :ok
  end

  defp pick_tools do
    case Pepe.TUI.multiselect(Pepe.Tools.names(),
           label: bold("Select tools") <> dim(" (numbers, space/comma separated; blank = all):"),
           render_as: &tool_render/1
         ) do
      [] -> Pepe.Tools.names()
      picked -> picked
    end
  end

  defp maybe_setup_migrate do
    case detected_sources() do
      [] ->
        :ok

      detected ->
        if Owl.IO.confirm(message: "\nFound an existing #{Enum.join(detected, " / ")} setup. Import it?", default: false),
          do: setup_migrate()
    end
  end

  defp maybe_setup_dashboard do
    if not Config.dashboard_auth_required?() and
         Owl.IO.confirm(message: "\nSet a dashboard password (needed to reach it from another machine)?", default: false) do
      pass = Pepe.TUI.input(label: "Password (or a ${ENV_VAR} reference):", secret: true)
      if pass not in [nil, ""], do: dashboard_cmd(["password", pass])
    end
  end

  defp maybe_setup_telegram do
    if Owl.IO.confirm(message: "\nSet up a Telegram gateway now?", default: false) do
      telegram_setup()
    end
  end

  defp blank_default(nil, default), do: default
  defp blank_default("", default), do: default
  defp blank_default(value, _default), do: value

  # Warn before clobbering an existing entry: offer to replace it or pick another
  # name. `kind` is "model connection" / "agent" for the message.
  defp ensure_unique(name, existing, kind) do
    case Enum.find(existing, &(String.downcase(&1) == String.downcase(name))) do
      nil ->
        name

      match ->
        info(dim("A #{kind} named #{green(match)}#{dim(" already exists.")}"))

        if Owl.IO.confirm(message: "Replace it?", default: false) do
          # The exact stored name, not whatever case was typed: so the caller's put_*
          # ends up updating that same entry in place instead of tripping the case-
          # collision guard on a name that merely looks the same.
          match
        else
          Pepe.TUI.input(label: "Pick a different name:")
          |> ensure_unique(existing, kind)
        end
    end
  end

  defp model_names, do: Enum.map(Config.models(), & &1.name)
  defp agent_names, do: Enum.map(Config.agents(), & &1.name)

  # CLI: qualify a bare peer/target into the same project as `handle`; leave the "*"
  # wildcard and already-qualified handles untouched.
  defp qualify("*", _handle), do: "*"
  defp qualify(name, handle), do: Project.qualify(name, handle)

  # Validate a name (and optional --project target) before creating something in it:
  # the bare name must be a legal segment and, when given, the project must exist.
  # Prints and returns :error on failure, :ok otherwise. `nil` project = root scope.
  defp validate_scope(name, project) do
    cond do
      not Project.valid_name?(name) ->
        error("invalid name #{inspect(name)} - use letters, digits, - and _ only (no \"/\")")
        :error

      project && not Config.project_exists?(project) ->
        error("unknown project: #{project} - create it with: mix pepe project add #{project}")
        :error

      true ->
        :ok
    end
  end

  # Suggest a connection name from the host (api.openai.com -> "openai").
  defp default_conn_name(base_url) do
    host = URI.parse(base_url).host || "model"

    host
    |> String.split(".")
    |> Enum.reject(&(&1 in ["api", "www"]))
    |> List.first()
    |> Kernel.||("model")
  end

  defp tool_render(name) do
    case Pepe.Tools.get(name) do
      nil ->
        name

      mod ->
        %{"function" => %{"description" => desc}} = mod.spec()
        [name, dim("  - " <> String.slice(desc, 0, 48))]
    end
  end

  # Non-interactive locale setter (the wizard's `setup` asks; this one takes the code directly, so it
  # works over the `manage_pepe` chat tool and in scripts, where `setup` can't run).
  defp config_cmd(["language", code | _]) do
    if Config.known_locale?(code) do
      Config.set_locale(code)
      ok("language set to #{code}")
    else
      codes = Enum.map_join(Config.locales(), ", ", &elem(&1, 0))
      error("unknown language #{inspect(code)}; choose one of: #{codes}")
    end
  end

  defp config_cmd(["language" | _]) do
    codes = Enum.map_join(Config.locales(), ", ", &elem(&1, 0))
    error("usage: pepe config language <code>  (one of: #{codes})")
  end

  # Who touched config.json, when, and which top-level sections changed - never the
  # values. Mirrors the dashboard's "Recent changes" panel (config_live.ex).
  defp config_cmd(["journal" | rest]) do
    limit =
      case rest do
        [n | _] -> String.to_integer(n)
        [] -> 20
      end

    case Config.Journal.recent(limit) do
      [] ->
        info("no config changes recorded yet")

      entries ->
        Enum.each(entries, &print_journal_line/1)
    end
  rescue
    ArgumentError -> error("usage: pepe config journal [N]  (N = how many entries, default 20)")
  end

  defp config_cmd(_) do
    info("config file: #{Config.path()}")
    info("language: #{Config.locale()}  (change with: pepe config language <code>)")
    info("default model: #{Config.default_model_name() || "(none)"}")
    info("default agent: #{Config.default_agent_name() || "(none)"}")
    info("models: #{Config.models() |> Enum.map_join(", ", & &1.name)}")
    info("agents: #{Config.agents() |> Enum.map_join(", ", & &1.name)}")
  end

  defp print_journal_line(entry) do
    external = if entry["external"], do: " " <> dim("[external]"), else: ""
    changed = Enum.join(entry["changed"] || [], ", ")
    puts("#{local_datetime(entry["at"])}  #{bold(entry["source"])}  #{dim(changed)}#{external}")
  end

  ###
  ### dashboard (auth)
  ###

  defp dashboard_cmd(["password", "--clear"]) do
    Config.update(fn cfg ->
      dash = cfg |> Map.get("dashboard", %{}) |> Map.delete("password")
      Map.put(cfg, "dashboard", dash)
    end)

    if System.get_env("PEPE_DASHBOARD_PASSWORD") do
      ok("cleared the config password (but PEPE_DASHBOARD_PASSWORD is still set in the environment)")
    else
      ok("dashboard password cleared - the dashboard is open again")
    end
  end

  defp dashboard_cmd(["password", value]) when is_binary(value), do: set_dashboard_password(value)

  # No value on the command line: prompt interactively instead of erroring, with
  # input hidden (`Pepe.TUI.input(secret: true)`, the same helper `setup_dashboard`
  # already uses): a literal password passed as an argv word otherwise lands in
  # shell history and in a `ps` listing of every other user on the box for as long
  # as the command runs.
  defp dashboard_cmd(["password"]) do
    Pepe.TUI.input(secret: true, label: "Password (or a ${ENV_VAR} reference):")
    |> set_dashboard_password()
  end

  defp dashboard_cmd(["hosts", "--clear"]),
    do: clear_dashboard_key("allowed_hosts", "allowed hosts")

  defp dashboard_cmd(["hosts", csv]) when is_binary(csv),
    do: set_dashboard_list("allowed_hosts", csv, "allowed hosts")

  defp dashboard_cmd(["hosts"]),
    do: error("usage: mix pepe dashboard hosts app.example.com,dash.example.com  (or --clear)")

  defp dashboard_cmd(["trusted-proxies", "--clear"]),
    do: clear_dashboard_key("trusted_proxies", "trusted proxies")

  defp dashboard_cmd(["trusted-proxies", csv]) when is_binary(csv),
    do: set_dashboard_list("trusted_proxies", csv, "trusted proxies")

  defp dashboard_cmd(["trusted-proxies"]),
    do: error("usage: mix pepe dashboard trusted-proxies 127.0.0.1,10.0.0.0/8  (or --clear)")

  defp dashboard_cmd(_), do: dashboard_status()

  defp set_dashboard_password(value) do
    # A reference (`${ENV_VAR}` or a `Pepe.Secrets.Vault` `exec:`/`file:`) is stored
    # verbatim and resolved at read time (`Pepe.Config.interpolate/1`): the real
    # secret never touches this file, so there's nothing here to hash. A literal
    # password does touch this file, so it's hashed before being written:
    # config.json (and every backup/.bak of it) used to hold it in plain text.
    #
    # This must match `Config.secret_reference?/1` exactly, not just "looks like
    # `${...}`": a lowercase/mixed-case `${my_pw}` isn't a reference to
    # `interpolate/1` either (it only matches `[A-Z0-9_]+`); it comes back out
    # unresolved and literal, so storing it unhashed on a looser check would leave
    # a plain-text "password" (the literal text `${my_pw}`) sitting in the file,
    # exactly what this change exists to prevent.
    reference? = Config.secret_reference?(value)
    stored = if reference?, do: value, else: Bcrypt.hash_pwd_salt(value)

    Config.update(fn cfg ->
      dash = cfg |> Map.get("dashboard", %{}) |> Map.put("password", stored)
      Map.put(cfg, "dashboard", dash)
    end)

    ok("dashboard password set: the dashboard now requires signing in at /login")

    if reference? do
      info(dim("   it references a secret kept outside the file, so make sure that's resolvable before serving"))
    end
  end

  defp dashboard_status do
    if Config.dashboard_auth_required?() do
      info("dashboard auth: " <> green("on") <> ", a password is configured; login required")
      maybe_warn_plaintext_password()
    else
      info("dashboard auth: off, open to localhost only (remote clients are blocked)")

      info(dim("   enable it: #{Pepe.Invocation.hint(["dashboard", "password"])}   (or export PEPE_DASHBOARD_PASSWORD)"))
    end

    info("   allowed hosts  : #{list_or(Config.dashboard_allowed_hosts(), "loopback names only")}")

    info("   trusted proxies: #{list_or(Config.dashboard_trusted_proxies(), "none")}")
    info(dim("   set with: #{Pepe.Invocation.hint(["dashboard", "hosts"])} <h1,h2>  |  trusted-proxies <cidr,...>"))
  end

  # A password stored before hashing existed (or set with an older binary) stays
  # accepted at login, see `PepeWeb.LoginController.valid?/1`, but never migrates
  # itself, so it sits in `config.json` (and any backup of it) in plain text until
  # someone notices. `secret_reference?` excludes a `${ENV_VAR}`/vault reference,
  # which is correctly never hashed; only a genuine legacy literal gets this nudge.
  defp maybe_warn_plaintext_password do
    raw = get_in(Config.load(), ["dashboard", "password"])

    if is_binary(raw) and not Config.secret_reference?(raw) and not Config.dashboard_password_hashed?(raw) do
      info(
        dim(
          "   this password predates hashing and is still plain text on disk, re-set it to fix: #{Pepe.Invocation.hint(["dashboard", "password"])}"
        )
      )
    end
  end

  defp list_or([], default), do: default
  defp list_or(list, _default), do: Enum.join(list, ", ")

  defp set_dashboard_list(key, csv, label) do
    list = csv |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
    put_dashboard(key, list)
    ok("#{label}: #{list_or(list, "(none)")}")
  end

  defp clear_dashboard_key(key, label) do
    Config.update(fn cfg ->
      dash = cfg |> Map.get("dashboard", %{}) |> Map.delete(key)
      Map.put(cfg, "dashboard", dash)
    end)

    ok("#{label} cleared")
  end

  defp put_dashboard(key, value) do
    Config.update(fn cfg ->
      dash = cfg |> Map.get("dashboard", %{}) |> Map.put(key, value)
      Map.put(cfg, "dashboard", dash)
    end)
  end

  ###
  ### backup
  ###

  defp backup_help do
    info("""
    mix pepe backup - archive ~/.pepe (config + agent/project workspaces + sessions + database)

      backup [--output FILE.tgz]    # defaults to pepe-backup-YYYY-MM-DD.tgz
      backup verify FILE.tgz        # re-check an existing archive's database

    The database (commitments, watches, traces, boards, usage, ...) is included as a
    verified, transactionally-consistent snapshot (`VACUUM INTO`), not a raw copy of the
    live file - safe to run while Pepe is up. Also lists the ${ENV_VAR} secrets referenced
    in your config - they live outside the files (never written expanded) and must be
    saved separately.
    """)
  end

  # Tar up the durable parts of PEPE_HOME (config + agent/project workspaces +
  # sessions + a verified database snapshot), skip the disposable Mnesia cache, then list
  # the ${ENV_VAR} secrets that live outside the files and must be saved separately.
  defp backup_cmd(["verify" | rest]) do
    case rest do
      [archive | _] -> run_backup_verify(archive)
      [] -> error("which archive? usage: mix pepe backup verify FILE.tgz")
    end
  end

  defp backup_cmd(rest) do
    {opts, _} = OptionParser.parse!(rest, strict: [output: :string])
    home = Config.home()

    if File.dir?(home) do
      run_backup(home, opts[:output])
    else
      error("nothing to back up - #{Config.short_path(home)} doesn't exist yet (run `mix pepe setup`)")
    end
  end

  defp run_backup(home, output) do
    out = Path.expand(output || "pepe-backup-#{Date.utc_today()}.tgz")
    base = Path.basename(home)

    case stage_db_snapshot(home, base) do
      {:ok, :none} ->
        tar_and_report(out, home, base, ["--exclude", "#{base}/data/mnesia"], nil)

      {:ok, {:staged, snap_root, snap_rel}} ->
        result =
          tar_and_report(
            out,
            home,
            base,
            [
              "--exclude",
              "#{base}/data/mnesia",
              "--exclude",
              "#{base}/data/pepe.db",
              "--exclude",
              "#{base}/data/pepe.db-wal",
              "--exclude",
              "#{base}/data/pepe.db-shm"
            ],
            {snap_root, snap_rel}
          )

        File.rm_rf(snap_root)
        result

      {:error, reason} ->
        error("backup failed: could not take a consistent database snapshot (#{inspect(reason)})")
    end
  end

  # A snapshot taken through the live Pepe.Repo connection (VACUUM INTO - transactionally
  # consistent under WAL, no daemon stop needed) and verified before it's allowed anywhere
  # near the archive. Aborts the whole backup rather than ever ship a database that failed
  # the check - a backup silently missing its operational data is worse than a failed one.
  defp stage_db_snapshot(home, base) do
    db_path = Path.join([home, "data", "pepe.db"])

    if File.regular?(db_path) do
      stage = Path.join(System.tmp_dir!(), "pepe_backup_db_#{System.unique_integer([:positive])}")
      rel = Path.join([base, "data", "pepe.db"])
      dest = Path.join(stage, rel)

      with :ok <- Pepe.Repo.Snapshot.vacuum_into(dest),
           :ok <- Pepe.Repo.Snapshot.integrity_check(dest) do
        {:ok, {:staged, stage, rel}}
      else
        {:error, reason} ->
          File.rm_rf(stage)
          {:error, reason}
      end
    else
      {:ok, :none}
    end
  end

  # tar can't apply an --exclude to one -C layer and not another (the pattern matches the
  # final archived path, regardless of which -C added it) - excluding the live db AND
  # re-adding the verified snapshot at that same path in one invocation would just exclude
  # both. So this builds a plain tar first (exclude applies once, cleanly), appends the
  # snapshot as a second step, then gzips - three System.cmd calls instead of one, but each
  # step does exactly one thing.
  defp tar_and_report(out, home, base, excludes, snapshot) do
    plain = out <> ".tmp.tar"

    with {_, 0} <- System.cmd("tar", excludes ++ ["-cf", plain, "-C", Path.dirname(home), base], stderr_to_stdout: true),
         :ok <- append_snapshot(plain, snapshot),
         {_, 0} <- System.cmd("gzip", ["-f", plain], stderr_to_stdout: true) do
      File.rename!(plain <> ".gz", out)
      ok("backup written to #{green(out)}#{backup_size(out)}")

      info(
        "  included: config.json, agent & project workspaces, shared, sessions" <>
          if(snapshot, do: ", database (verified snapshot)", else: "")
      )

      info("  skipped:  data/mnesia (disposable cache, rebuilds itself)")
      report_backup_secrets(home)
      info("\nRestore: `mix pepe restore #{Path.basename(out)}`.")
      :ok
    else
      {msg, _status} when is_binary(msg) ->
        File.rm_rf(plain)
        error("backup failed: #{String.trim(msg)}")

      {:error, reason} ->
        File.rm_rf(plain)
        error("backup failed while appending the database snapshot: #{inspect(reason)}")
    end
  end

  defp append_snapshot(_plain, nil), do: :ok

  defp append_snapshot(plain, {snap_root, snap_rel}) do
    case System.cmd("tar", ["-rf", plain, "-C", snap_root, snap_rel], stderr_to_stdout: true) do
      {_, 0} -> :ok
      {msg, _} -> {:error, String.trim(msg)}
    end
  end

  defp run_backup_verify(archive) do
    if File.regular?(archive) do
      stage = Path.join(System.tmp_dir!(), "pepe_backup_verify_#{System.unique_integer([:positive])}")
      File.mkdir_p!(stage)

      try do
        case System.cmd("tar", ["-xzf", Path.expand(archive), "-C", stage], stderr_to_stdout: true) do
          {_, 0} -> report_verify(find_db_in(stage))
          {msg, _} -> error("could not open #{archive}: #{String.trim(msg)}")
        end
      after
        File.rm_rf(stage)
      end
    else
      error("no such archive: #{archive}")
    end
  end

  defp find_db_in(stage) do
    stage
    |> File.ls!()
    |> Enum.map(&Path.join([stage, &1, "data", "pepe.db"]))
    |> Enum.find(&File.regular?/1)
  end

  defp report_verify(nil), do: info("no database in this archive - nothing to verify (an extract carries no Pepe.Repo data).")

  defp report_verify(db_path) do
    case Pepe.Repo.Snapshot.integrity_check(db_path) do
      :ok -> ok("database passed integrity_check")
      {:error, reason} -> error("database FAILED integrity_check: #{inspect(reason)}")
    end
  end

  defp backup_size(path) do
    case File.stat(path) do
      {:ok, %{size: bytes}} -> " (#{Float.round(bytes / 1024, 1)} KB)"
      _ -> ""
    end
  end

  # Secrets are stored as ${ENV_VAR} references, never raw - so they're NOT in the
  # backup. List them (and whether each is currently set) so they're saved elsewhere.
  defp report_backup_secrets(home) do
    vars =
      case File.read(Path.join(home, "config.json")) do
        {:ok, body} ->
          ~r/\$\{([A-Z0-9_]+)\}/
          |> Regex.scan(body)
          |> Enum.map(&List.last/1)
          |> Enum.uniq()
          |> Enum.sort()

        _ ->
          []
      end

    if vars == [] do
      info("\nNo ${ENV_VAR} secrets referenced - nothing extra to save.")
    else
      puts("\n" <> bold("⚠ Secrets are NOT in the backup - save these env vars separately:"))

      Enum.each(vars, &print_secret_var_line/1)
    end
  end

  defp print_secret_var_line(v) do
    status = if System.get_env(v), do: green("set"), else: red("UNSET")
    puts("  #{v}  (#{status})")
  end

  ###
  ### extract (one project -> a standalone install) & restore
  ###

  defp extract_help do
    info("""
    mix pepe extract PROJECT - lift one project out as a standalone, single-tenant install

      extract PROJECT [--output FILE.tgz]    # defaults to PROJECT-extract-YYYY-MM-DD.tgz

    Backup archives the WHOLE install (every project); extract takes ONE project and
    de-scopes it to root, so its `project/agent` handles become bare names and the archive
    is a fresh install that happens to be that project - drop it on a new server and run.
    Only that project's agents, models, workspaces and usage travel (plus any shared model
    they depend on); nothing of the other tenants goes with it.

    Restore either archive with `mix pepe restore FILE.tgz`.
    """)
  end

  defp restore_help do
    info("""
    mix pepe restore FILE.tgz - unpack a backup or an extract into ~/.pepe

      restore FILE.tgz [--force]    # --force is required to replace a non-empty ~/.pepe

    Works for both a full backup and a project extract - they are the same shape. Refuses to
    write over an existing, non-empty ~/.pepe unless you pass --force. Re-export the
    ${ENV_VAR} secrets it lists afterwards; they live outside the archive.

    A project EXTRACT (not a full backup) carries its commitments, watches, and usage
    history in a portable, pre-SQLite shape (so the archive stays a plain file, no
    Pepe.Repo dependency) - restoring one currently does not bring that data into the
    fresh install's own store; it stays sitting in config.json/data files, unused, until
    that gap is closed.
    """)
  end

  defp extract_cmd([]), do: error("which project? usage: mix pepe extract PROJECT [--output FILE.tgz]")

  defp extract_cmd(rest) do
    {opts, args} = OptionParser.parse!(rest, strict: [output: :string])

    case args do
      [project | _] -> run_extract(project, opts[:output])
      [] -> error("which project? usage: mix pepe extract PROJECT [--output FILE.tgz]")
    end
  end

  defp run_extract(project, output) do
    case Pepe.Bundle.extract(project, output: output) do
      {:ok, %{output: out} = report} ->
        ok("extracted #{green(project)} to #{green(out)}#{backup_size(out)}")
        info("  a standalone, root-scoped install - restore with `mix pepe restore #{Path.basename(out)}`")
        announce_shared_models(report.shared_models)
        report_bundle_secrets(report.secrets)
        warn_literal_secrets(report.literal_secrets)

      {:error, :not_found} ->
        error("no such project: #{project}  (see `mix pepe project list`)")

      {:error, {:tar_failed, msg}} ->
        error("extract failed while archiving: #{msg}")
    end
  end

  # Shared/root models a kept agent depends on came along so the bundle works alone; name them
  # so the operator knows the archive carries a copy that will now live at root.
  defp announce_shared_models([]), do: :ok

  defp announce_shared_models(names) do
    info("  pulled in #{length(names)} shared model(s) the project's agents depend on: #{Enum.join(names, ", ")}")
  end

  defp restore_cmd([]), do: error("which archive? usage: mix pepe restore FILE.tgz [--force]")

  defp restore_cmd(rest) do
    {opts, args} = OptionParser.parse!(rest, strict: [force: :boolean, home: :string])

    case args do
      [archive | _] -> run_restore(archive, opts)
      [] -> error("which archive? usage: mix pepe restore FILE.tgz [--force]")
    end
  end

  defp run_restore(archive, opts) do
    case Pepe.Bundle.restore(archive, home: opts[:home], force: opts[:force] || false) do
      {:ok, %{home: home, secrets: secrets} = report} ->
        ok("restored into #{green(Config.short_path(home))}")
        info("  the Mnesia cache (disposable) rebuilds itself on first use")
        report_bundle_secrets(secrets)
        warn_literal_secrets(report.literal_secrets)

      {:error, reason} ->
        error(restore_error(reason, archive, opts))
    end
  end

  defp restore_error(:no_archive, archive, _opts), do: "no such archive: #{archive}"

  defp restore_error(:home_not_empty, _archive, opts) do
    "#{Config.short_path(opts[:home] || Config.home())} already has files in it - " <>
      "restore replaces them. Re-run with --force if that is what you want."
  end

  defp restore_error(:not_a_pepe_archive, _archive, _opts),
    do: "that doesn't look like a Pepe backup or extract (no config.json inside)"

  defp restore_error(:ambiguous_archive, _archive, _opts),
    do: "that archive has more than one install inside it - refusing to guess which to restore"

  defp restore_error({:untar_failed, msg}, _archive, _opts),
    do: "restore failed while unpacking: #{msg}"

  defp restore_error({:restore_failed, msg}, _archive, _opts),
    do: "restore failed while writing - your existing install was left untouched: #{msg}"

  defp restore_error({:corrupt_database, reason}, _archive, _opts),
    do:
      "the archive's database failed an integrity check (#{inspect(reason)}) - refusing to restore it. Your existing install was left untouched."

  defp restore_error(:database_in_use, _archive, _opts),
    do:
      "a live Pepe instance appears to be writing to this database right now - stop it, then retry. Your existing install was left untouched."

  # Same shape as the backup secrets report: the ${ENV_VAR}s the archive references live
  # outside it and must be present on the destination.
  defp report_bundle_secrets([]), do: info("\nNo ${ENV_VAR} secrets referenced - nothing extra to provision.")

  defp report_bundle_secrets(vars) do
    puts("\n" <> bold("⚠ Secrets are NOT in the archive - set these env vars on the destination:"))
    Enum.each(vars, &print_secret_var_line/1)
  end

  # The honest counter-warning: some credentials are NOT references and DID travel in the
  # archive in the clear (an OAuth login's tokens, an inline api_key, a literal webhook secret).
  # Say so plainly, and say what to do about it, rather than let "secrets are not in the archive"
  # read as the whole truth.
  defp warn_literal_secrets([]), do: :ok

  defp warn_literal_secrets(labels) do
    puts("\n" <> bold(red("⚠ This archive DOES contain live credentials, in the clear:")))
    Enum.each(labels, fn l -> puts("  #{l}") end)
    info("  Treat the archive as a secret. On the destination, rotate these or re-authenticate.")
  end

  defp tools do
    info("built-in tools:")

    Enum.each(Pepe.Tools.all(), fn mod ->
      %{"function" => %{"description" => desc}} = mod.spec()
      puts("  #{bold(mod.name())} - #{desc}")
    end)
  end

  # `mix pepe timelearn [AGENT]` - the learning timeline (skills + memory).
  defp timelearn_cmd(args) do
    case List.first(args) || Config.default_agent_name() do
      nil ->
        error("no agent. pass one: mix pepe timelearn AGENT")

      name ->
        c = Pepe.Learning.counts(name)

        info(
          bold("✦ TimeLearn - ") <>
            green(name) <>
            dim("  (#{c[:skill] || 0} skills, #{c[:memory] || 0} memories)")
        )

        case Enum.reverse(Pepe.Learning.timeline(name)) do
          [] -> info(dim("  nothing learned yet."))
          nodes -> Enum.each(nodes, &print_learning_node/1)
        end
    end
  end

  defp print_learning_node(node) do
    icon = if node.kind == :skill, do: "🧠", else: "📝"
    meta = dim("#{node.source}, #{learn_date(node.at)}")
    info("\n#{icon} #{bold(node.title)} #{meta}")
    info(dim("   " <> (node.summary |> String.replace("\n", " ") |> String.slice(0, 96))))
  end

  # `mix pepe learn ...` - active memory maintenance (the agent consolidates its own
  # standing memory/skills), plus scheduling it.
  alias Pepe.Agent.Reflect

  defp learn_cmd(["help"]), do: learn_help()

  defp learn_cmd(["consolidate" | rest]) do
    case List.first(rest) || Config.default_agent_name() do
      nil ->
        error("no agent. pass one: mix pepe learn consolidate AGENT")

      name ->
        info(dim("Consolidating #{name}'s memory..."))

        case Pepe.Agent.consolidate(name) do
          {:ok, summary, _} -> ok("done. #{String.slice(to_string(summary), 0, 200)}")
          {:error, reason} -> error("consolidation failed: #{inspect(reason)}")
        end
    end
  end

  defp learn_cmd(["auto", name | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [at: :string, off: :boolean])

    if opts[:off] do
      Reflect.unschedule_auto(name)
      ok("scheduled consolidation off for #{green(name)}")
    else
      {:ok, cron} = Reflect.schedule_auto(name, schedule: opts[:at])
      ok("scheduled consolidation on for #{green(name)} at #{bold(cron.schedule)} (#{cron.timezone})")
    end
  end

  defp learn_cmd(["status"]) do
    scheduled = Config.crons() |> Enum.filter(&(&1.kind == "consolidate"))

    if scheduled == [] do
      info(dim("No agent has scheduled consolidation. Turn it on: mix pepe learn auto AGENT"))
    else
      info(bold("scheduled memory consolidation"))
      Enum.each(scheduled, fn c -> info("  #{green(c.agent)}  #{dim("#{c.schedule}, #{c.timezone}")}") end)
    end
  end

  defp learn_cmd([]), do: learn_help()
  defp learn_cmd(_), do: error("usage: mix pepe learn consolidate|auto|status")

  defp learn_help do
    puts("""
    #{bold("mix pepe learn")} - active memory maintenance (the agent tidies its own memory)

      learn consolidate [AGENT]     run a consolidation pass now (dedupe/prune/merge)
      learn auto AGENT [--at CRON]  schedule nightly consolidation (default 0 3 * * *)
      learn auto AGENT --off        stop scheduled consolidation
      learn status                  show which agents consolidate on a schedule

    This complements the per-conversation learning the agent already does (memory and
    skills after a session): consolidation is a standalone pass over everything it has
    saved. See #{bold("mix pepe timelearn")} for what an agent has learned so far.
    """)
  end

  defp learn_date(0), do: "-"
  defp learn_date(ts), do: local_datetime(ts)

  # Format a unix timestamp in the configured timezone (from `mix pepe setup`), not UTC.
  defp local_datetime(ts) when is_integer(ts) do
    with {:ok, utc} <- DateTime.from_unix(ts),
         {:ok, dt} <- DateTime.shift_zone(utc, Pepe.Config.default_timezone()) do
      Calendar.strftime(dt, "%Y-%m-%d %H:%M")
    else
      _ -> "-"
    end
  end

  defp local_datetime(_), do: "-"

  ###
  ### cron (scheduled tasks)
  ###

  defp cron_cmd(["list" | _]) do
    case Config.crons() do
      [] ->
        info(dim("no scheduled tasks. add one: mix pepe cron add ..."))

      crons ->
        info(bold("✦ Scheduled tasks"))
        Enum.each(crons, &print_cron/1)
    end
  end

  defp cron_cmd(["add" | rest]) do
    {opts, _, _} =
      OptionParser.parse(rest,
        strict: [
          name: :string,
          agent: :string,
          prompt: :string,
          command: :string,
          wake: :boolean,
          wake_agent: :string,
          then: :string,
          schedule: :string,
          timezone: :string,
          model: :string,
          deliver: :string,
          overlap: :boolean
        ]
      )

    # A script needs no prompt unless it wakes the agent; anything else is the agent's job.
    needs_prompt? = is_nil(opts[:command]) or opts[:wake] == true

    with {:ok, name} <- require_opt(opts, :name),
         {:ok, prompt} <- if(needs_prompt?, do: require_opt(opts, :prompt), else: {:ok, opts[:prompt]}),
         {:ok, schedule} <- require_opt(opts, :schedule),
         {:ok, _} <- Pepe.Cron.parse(schedule) do
      agent = opts[:agent] || Config.default_agent_name()

      add_cron(opts, name, prompt, schedule, agent)
    else
      {:error, :missing, key} -> error("cron add needs --#{key}")
      {:error, msg} -> error("invalid --schedule: #{msg}")
    end
  end

  defp cron_cmd(["run", id | _]) do
    case Config.get_cron(id) do
      nil ->
        error("unknown task: #{id}")

      cron ->
        info(dim("running #{id}..."))

        case Pepe.Cron.run(cron, :manual) do
          {:ok, output} -> info("\n" <> output)
          {:error, reason} -> error("task failed: #{inspect(reason)}")
        end
    end
  end

  defp cron_cmd([action, id | _]) when action in ["enable", "disable"] do
    on? = action == "enable"

    case Config.get_cron(id) do
      nil ->
        error("unknown task: #{id}")

      cron ->
        Config.put_cron(%{cron | enabled: on?})
        ok("#{green(id)} #{action}d")
    end
  end

  defp cron_cmd(["remove", id | _]) do
    case Config.get_cron(id) do
      nil ->
        error("unknown task: #{id}")

      _ ->
        Config.delete_cron(id)
        Pepe.Cron.Log.delete(id)
        ok("#{green(id)} removed")
    end
  end

  defp cron_cmd(["history", id | _]), do: cron_cmd(["logs", id])

  defp cron_cmd(["logs", id | _]) do
    case Pepe.Cron.Log.tail(id, 20) do
      [] ->
        info(dim("no runs recorded for #{id} yet"))

      entries ->
        info(bold("✦ Runs of ") <> green(id))

        Enum.each(entries, &print_cron_log_line/1)
    end
  end

  defp cron_cmd(_) do
    info("""
    mix pepe cron - scheduled tasks (recurring agent jobs)

      list                                              list all tasks (+ next run)
      add --name N --prompt "..." --schedule "0 8 * * *"
          [--agent A] [--timezone America/Sao_Paulo]
          [--model M] [--deliver telegram:<chat_id>|none]
          [--overlap]                                   create a task
      add --name N --command "./check.sh" --schedule "*/10 * * * *"
          [--wake --prompt "..." [--wake-agent B] [--then "./send.sh"]]
                                                        a task that is a script, with no AI
      run ID                                            force a task now (preview)
      enable ID | disable ID
      remove ID
      logs ID                                           recent run history

    Schedule is a standard 5-field cron expression. Timezone is any IANA name
    (default: #{Config.default_timezone()}). Tasks fire only while `serve`/`gateway` runs.

    A task whose previous run is still going is skipped, and the skip is written to its
    run history (`cron logs ID`), because that is how you find out a job takes longer
    than its own schedule allows. It is skipped rather than piled up because a task here
    is an agent turn: it costs a model call, it has side effects, and every run of it
    shares one agent workspace. `--overlap` runs it anyway, where that is what you want.

    A task with --command runs that script in the agent's workspace (like its shell tool) and
    calls no model. If the script prints nothing, nothing happens and nothing is spent. If it
    prints something, that is delivered as it is, or, with --wake, handed to the agent together
    with --prompt, so the model is paid for only when there is something to judge. A non-zero
    exit is a failed run. The script keeps its own record of what it already handled.
    --wake-agent B wakes another agent instead: the script still runs as --agent (the one with a
    shell), and B, which needs none, reads what it printed and decides what to say.
    --then "./send.sh" runs after the agent answered, as --agent, with what the check printed and the
    agent's reply as JSON on stdin (and in the file $PEPE_CRON_INPUT): the place for the final
    re-check and the sending, so the destination comes from the check, never from the reply.
    """)
  end

  defp print_cron_log_line(e) do
    mark = if e["ok"], do: "✅", else: "⚠️"
    info("\n#{mark} #{dim(learn_date(e["at"]))} #{dim(e["source"])}")

    info(
      dim(
        "   " <>
          (to_string(e["output"]) |> String.replace("\n", " ") |> String.slice(0, 120))
      )
    )
  end

  defp add_cron(_opts, _name, _prompt, _schedule, nil), do: error("no agent. pass --agent NAME or set a default agent")

  defp add_cron(opts, name, prompt, schedule, agent) do
    if opts[:wake_agent] && is_nil(Config.get_agent(opts[:wake_agent])) do
      error("no agent named #{opts[:wake_agent]} to wake")
    else
      cron = %Pepe.Config.Cron{
        id: cron_id(name),
        name: name,
        agent: agent,
        prompt: prompt,
        kind: if(opts[:command], do: "script", else: "prompt"),
        command: opts[:command],
        wake: opts[:wake] == true,
        wake_agent: if(opts[:wake] == true, do: opts[:wake_agent]),
        then: if(opts[:wake] == true, do: opts[:then]),
        schedule: schedule,
        timezone: opts[:timezone] || Config.default_timezone(),
        model: opts[:model],
        deliver: opts[:deliver] || "none",
        enabled: true,
        overlap: opts[:overlap] == true
      }

      Config.put_cron(cron)
      ok("scheduled task #{green(cron.id)} created")
      print_cron(cron)
      warn_frequent_ai(cron)
    end
  end

  defp print_cron(%Pepe.Config.Cron{} = c) do
    next = Pepe.Cron.next_run(c)
    state = if c.enabled, do: green("enabled"), else: dim("disabled")

    info("\n#{bold(c.id)} - #{c.name}  [#{state}]")
    info(dim("   when:    #{c.schedule} (#{c.timezone})"))
    if next, do: info(dim("   next:    #{Calendar.strftime(next, "%Y-%m-%d %H:%M %Z")}"))
    info(dim("   agent:   #{c.agent}#{if c.model, do: ", model #{c.model}", else: ""}"))
    info(dim("   deliver: #{c.deliver}"))

    if c.kind == "script",
      do:
        info(dim("   script:  #{c.command}#{if c.wake, do: "  (wakes #{c.wake_agent || "the agent"} when it prints something)", else: ""}"))

    if c.then, do: info(dim("   then:    #{c.then}"))

    if c.last_run, do: info(dim("   last:    #{learn_date(c.last_run)}"))
  end

  # Not a refusal here (the operator typed it), but the number is worth seeing once.
  defp warn_frequent_ai(%Pepe.Config.Cron{} = cron) do
    if Pepe.Cron.frequent_ai?(cron) do
      info(
        yellow(
          "   heads up: this calls the AI on every run, about #{Pepe.Cron.runs_per_day(cron.schedule)} times a day. " <>
            "If a cheap check can tell when it is needed, use --command (a script that prints nothing when there is nothing to do) and --wake."
        )
      )
    end
  end

  defp require_opt(opts, key) do
    case opts[key] do
      nil -> {:error, :missing, key}
      val -> {:ok, val}
    end
  end

  # Slugify a name into a unique cron id.
  defp cron_id(name) do
    base =
      name
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/u, "-")
      |> String.trim("-")

    base = if base == "", do: "task", else: base
    taken = Enum.map(Config.crons(), & &1.id)

    if base in taken do
      2
      |> Stream.iterate(&(&1 + 1))
      |> Enum.find_value(&unique_cron_suffix(&1, base, taken))
    else
      base
    end
  end

  defp unique_cron_suffix(n, base, taken) do
    candidate = "#{base}-#{n}"
    if candidate not in taken, do: candidate
  end

  ###
  ### board (durable task cards, see Pepe.Board)
  ###

  defp board_cmd(["list" | _]) do
    case Config.boards() do
      [] ->
        info(dim("no boards. add one: mix pepe board add --name N"))

      boards ->
        info(bold("✦ Boards"))
        Enum.each(boards, &print_board/1)
    end
  end

  defp board_cmd(["add" | rest]) do
    {opts, _, _} = OptionParser.parse(rest, strict: [name: :string, project: :string, auto_dispatch: :boolean, claim_timeout_s: :integer])

    case require_opt(opts, :name) do
      {:ok, name} ->
        attrs = %{
          project: opts[:project],
          name: name,
          auto_dispatch: opts[:auto_dispatch] || false,
          claim_timeout_s: opts[:claim_timeout_s]
        }

        case Pepe.Board.create_board(attrs) do
          {:ok, board} ->
            ok("board #{green(board.id)} created")
            print_board(board)

          {:error, :already_exists} ->
            error("a board named #{name} already exists there")
        end

      {:error, :missing, key} ->
        error("board add needs --#{key}")
    end
  end

  defp board_cmd(["remove", id | rest]) do
    {opts, _, _} = OptionParser.parse(rest, strict: [force: :boolean])

    case Pepe.Board.delete_board(id, force: opts[:force] || false) do
      :ok -> ok("board #{green(id)} removed")
      {:error, {:not_empty, n}} -> error("board #{id} has #{n} card(s): pass --force to remove them too")
    end
  end

  defp board_cmd(["card", "list", board_id | rest]) do
    {opts, _, _} = OptionParser.parse(rest, strict: [status: :string])
    cards = Config.board_cards_for(board_id)
    cards = if opts[:status], do: Enum.filter(cards, &(&1.status == opts[:status])), else: cards

    if cards == [] do
      info(dim("no cards on #{board_id}"))
    else
      info(bold("✦ Cards on ") <> green(board_id))
      Enum.each(cards, &print_card_line/1)
    end
  end

  defp board_cmd(["card", "show", id | _]) do
    case Config.get_board_card(id) do
      nil -> error("unknown card: #{id}")
      card -> print_card(card)
    end
  end

  defp board_cmd(["card", "add", board_id | rest]) do
    {opts, _, _} =
      OptionParser.parse(rest,
        strict: [title: :string, body: :string, assignee: :string, priority: :integer, depends_on: :string, auto_dispatch: :boolean]
      )

    case require_opt(opts, :title) do
      {:ok, title} ->
        attrs = %{
          board: board_id,
          title: title,
          body: opts[:body],
          assignee: opts[:assignee],
          priority: opts[:priority],
          depends_on: parse_depends_on(opts[:depends_on]),
          # opts[:auto_dispatch] is nil (inherit), true (--auto-dispatch), or false
          # (--no-auto-dispatch): OptionParser auto-generates the negated flag for a
          # :boolean switch, and Keyword access preserves an explicit false correctly.
          auto_dispatch: opts[:auto_dispatch]
        }

        case Pepe.Board.create_card(attrs) do
          {:ok, card} ->
            ok("card #{green(card.id)} created on #{board_id}")
            print_card(card)

          {:error, :board_not_found} ->
            error("unknown board: #{board_id}")

          {:error, :invalid_dependency} ->
            error("--depends-on must name existing cards on the same board, with no cycle")
        end

      {:error, :missing, key} ->
        error("board card add needs --#{key}")
    end
  end

  defp board_cmd(["card", "link", id, dep_id | _]) do
    case Pepe.Board.link(id, dep_id) do
      {:ok, card} -> ok("#{card.id} now depends on #{dep_id}")
      {:error, :invalid_dependency} -> error("that dependency doesn't exist, isn't on the same board, or would create a cycle")
      {:error, reason} -> print_card_error(id, reason)
    end
  end

  defp board_cmd(["card", "force-ready", id | _]), do: print_card_transition(Pepe.Board.force_ready(id), id)

  defp board_cmd(["card", "auto-dispatch", id, value | _]) do
    case value do
      "on" -> print_card_transition(Pepe.Board.set_auto_dispatch(id, true), id)
      "off" -> print_card_transition(Pepe.Board.set_auto_dispatch(id, false), id)
      "inherit" -> print_card_transition(Pepe.Board.set_auto_dispatch(id, nil), id)
      _ -> error(~s(value must be "on", "off", or "inherit"))
    end
  end

  defp board_cmd(["card", "claim", id | rest]) do
    {opts, _, _} = OptionParser.parse(rest, strict: [as: :string])
    print_card_transition(Pepe.Board.claim(id, opts[:as] || "cli"), id)
  end

  defp board_cmd(["card", "complete", id | rest]) do
    {opts, _, _} = OptionParser.parse(rest, strict: [text: :string])
    print_card_transition(Pepe.Board.complete(id, opts[:text]), id)
  end

  defp board_cmd(["card", "block", id | rest]) do
    {opts, _, _} = OptionParser.parse(rest, strict: [text: :string])

    case require_opt(opts, :text) do
      {:ok, reason} -> print_card_transition(Pepe.Board.block(id, reason), id)
      {:error, :missing, key} -> error("board card block needs --#{key} (the reason)")
    end
  end

  defp board_cmd(["card", "heartbeat", id | rest]) do
    {opts, _, _} = OptionParser.parse(rest, strict: [as: :string])

    case Pepe.Board.heartbeat(id, opts[:as] || "cli") do
      {:ok, _card} -> ok("#{id} heartbeat recorded")
      {:error, reason} -> print_card_error(id, reason)
    end
  end

  defp board_cmd(["card", "unblock", id | _]), do: print_card_transition(Pepe.Board.unblock(id), id)

  defp board_cmd(["card", "comment", id | rest]) do
    {opts, _, _} = OptionParser.parse(rest, strict: [text: :string])

    case require_opt(opts, :text) do
      {:ok, text} ->
        case Pepe.Board.comment(id, "cli", text) do
          :ok -> ok("comment added to #{id}")
          {:error, reason} -> print_card_error(id, reason)
        end

      {:error, :missing, key} ->
        error("board card comment needs --#{key}")
    end
  end

  defp board_cmd(["card", "archive", id | rest]) do
    {opts, _, _} = OptionParser.parse(rest, strict: [force: :boolean])
    print_card_transition(Pepe.Board.archive(id, force: opts[:force] || false), id)
  end

  defp board_cmd(["card", "unarchive", id | _]), do: print_card_transition(Pepe.Board.unarchive(id), id)

  defp board_cmd(_) do
    info("""
    mix pepe board - durable task cards, with dependencies, for handing off work
    between agents and humans (not a sales/CRM pipeline)

      list                                    list all boards
      add --name N [--project P]
          [--auto-dispatch] [--claim-timeout-s SECS]         create a board
      remove ID [--force]                     remove a board (--force drops its cards too)

      card list BOARD_ID [--status S]         list a board's cards
      card show ID                            show one card + recent activity
      card add BOARD_ID --title T
          [--body B] [--assignee A] [--priority N]
          [--depends-on ID,ID,...] [--auto-dispatch|--no-auto-dispatch]  create a card
      card link ID DEP_ID                     add a dependency
      card force-ready ID                     todo -> ready, skipping the dependency check
      card auto-dispatch ID on|off|inherit    override (or clear) this card's own dispatch
      card claim ID [--as NAME]               ready -> running
      card complete ID [--text NOTE]          running -> done
      card block ID --text REASON             running -> blocked
      card heartbeat ID [--as NAME]           resets the stall-timeout clock on a running claim
      card unblock ID                         blocked -> ready
      card comment ID --text NOTE             leave a note, no status change
      card archive ID [--force]               archive (--force works on a running card too)
      card unarchive ID                       archived -> todo

    A card with auto_dispatch on its board fires on its own once ready and assigned;
    otherwise `card claim` (here, the dashboard, or the agent's own `board` tool) starts it.
    A card can override its board's own auto_dispatch setting either way (--auto-dispatch
    / --no-auto-dispatch on `card add`, or `card auto-dispatch ID on|off|inherit` after).
    Status is a pipeline: todo -> ready -> running -> done|blocked -> archived.
    """)
  end

  defp print_card_transition({:ok, card}, _id), do: ok("#{card.id} is now #{card.status}")
  defp print_card_transition({:error, reason}, id), do: print_card_error(id, reason)

  defp print_card_error(id, {:unexpected_status, status}), do: error("#{id}: can't do that from status #{status}")
  defp print_card_error(id, :not_found), do: error("unknown card: #{id}")
  defp print_card_error(id, :not_your_claim), do: error("#{id}: claimed by someone else")
  defp print_card_error(id, :conflict), do: error("#{id}: changed concurrently, try again")
  defp print_card_error(id, reason), do: error("#{id}: #{inspect(reason)}")

  defp parse_depends_on(nil), do: []
  defp parse_depends_on(""), do: []
  defp parse_depends_on(str), do: str |> String.split(",") |> Enum.map(&String.trim/1)

  defp print_board(%Pepe.Config.Board{} = b) do
    auto = if b.auto_dispatch, do: green("on"), else: dim("off")
    n = length(Config.board_cards_for(b.id))
    info("\n#{bold(b.id)} - #{b.name}  (#{n} card(s))")
    info(dim("   auto_dispatch: #{auto}, claim_timeout_s: #{b.claim_timeout_s || "off"}"))
  end

  defp print_card_line(c) do
    assignee = if c.assignee, do: " -> #{c.assignee}", else: ""
    info("  #{dim(c.id)} [#{c.status}]#{assignee} #{c.title}")
  end

  defp print_card(%Pepe.Config.BoardCard{} = c) do
    info("\n#{bold(c.id)} - #{c.title}  [#{c.status}]")
    info(dim("   board:        #{c.board}"))
    info(dim("   assignee:     #{c.assignee || "(unassigned)"}"))
    info(dim("   priority:     #{c.priority}"))
    if not is_nil(c.auto_dispatch), do: info(dim("   auto_dispatch: #{c.auto_dispatch} (overridden for this card)"))
    if c.depends_on != [], do: info(dim("   depends_on:   #{Enum.join(c.depends_on, ", ")}"))
    if c.claimed_by, do: info(dim("   claimed_by:   #{c.claimed_by}"))
    if c.block_reason, do: info(dim("   block_reason: #{c.block_reason}"))
    if c.body, do: info(dim("   body:         #{c.body}"))

    recent = Pepe.Board.Log.tail(c.id, 5)

    if recent != [] do
      info(dim("   recent activity:"))
      Enum.each(recent, fn e -> info(dim("     - #{e["event"]}")) end)
    end
  end

  ###
  ### http (fixed HTTP tools)
  ###

  defp http_cmd(["list" | _]) do
    case Config.http_tools() do
      m when map_size(m) == 0 ->
        info(dim("no HTTP tools. add one: mix pepe http add NAME --url https://... --description \"...\""))

      tools ->
        info(bold("✦ HTTP tools"))
        tools |> Enum.sort() |> Enum.each(&print_http_tool/1)
    end
  end

  defp http_cmd(["add", name | rest]) do
    {opts, _, _} =
      OptionParser.parse(rest,
        strict: [
          url: :string,
          method: :string,
          description: :string,
          header: :keep,
          credential: :string,
          param: :keep,
          untrusted: :boolean,
          timeout: :integer
        ]
      )

    definition =
      %{
        "url" => opts[:url],
        "method" => String.upcase(opts[:method] || "POST"),
        "description" => opts[:description],
        "headers" => parse_headers(opts),
        "params" => parse_http_params(opts)
      }
      |> maybe_put("credential", opts[:credential])
      |> maybe_put("untrusted", opts[:untrusted])
      |> maybe_put("timeout_ms", opts[:timeout])

    case Pepe.HttpTools.validate(name, definition) do
      :ok ->
        Config.put_http_tool(name, definition)
        ok("HTTP tool #{green(name)} saved")
        warning = Pepe.HttpTools.credential_warning(definition)
        if warning != "", do: error(String.trim(warning))
        info(dim("grant it: mix pepe agent tools AGENT --add http__#{name}"))

      {:error, reason} ->
        error("http add: #{reason}")
    end
  end

  defp http_cmd(["update", name | rest]) do
    {opts, _, _} =
      OptionParser.parse(rest,
        strict: [
          url: :string,
          method: :string,
          description: :string,
          header: :keep,
          remove_header: :keep,
          credential: :string,
          no_credential: :boolean,
          param: :keep,
          untrusted: :boolean,
          timeout: :integer
        ]
      )

    changes =
      %{"remove_headers" => Keyword.get_values(opts, :remove_header)}
      |> maybe_put("url", opts[:url])
      |> maybe_put("method", opts[:method] && String.upcase(opts[:method]))
      |> maybe_put("description", opts[:description])
      |> maybe_put("untrusted", opts[:untrusted])
      |> maybe_put("timeout_ms", opts[:timeout])
      |> maybe_put("credential", if(opts[:no_credential], do: "", else: opts[:credential]))
      |> maybe_put("headers", with(h when h != %{} <- parse_headers(opts), do: h))
      |> maybe_put("params", with(p when p != %{} <- parse_http_params(opts), do: p))

    case Config.http_tools()[name] do
      nil -> error("unknown HTTP tool: #{name}")
      current -> save_http_update(name, Pepe.HttpTools.merge(current, changes))
    end
  end

  defp http_cmd(["remove", name | _]) do
    case Config.http_tools()[name] do
      nil ->
        error("unknown HTTP tool: #{name}")

      _ ->
        Config.delete_http_tool(name)
        ok("#{green(name)} removed")
    end
  end

  defp http_cmd(["credential", "add", name | rest]) do
    {opts, _, _} =
      OptionParser.parse(rest,
        strict: [type: :string, username: :string, password: :string, token: :string, header: :string, value: :string]
      )

    credential = opts |> Map.new(fn {k, v} -> {to_string(k), v} end) |> Pepe.HttpTools.Credential.normalize()

    case Pepe.HttpTools.Credential.validate(name, credential) do
      :ok ->
        Config.put_http_credential(name, credential)
        ok("credential #{green(name)} saved")

        if Pepe.HttpTools.Credential.header(credential) == :error,
          do: error(String.trim(Pepe.HttpTools.unresolved_warning("the credential #{name}")))

        info(dim("use it: mix pepe http add CALL --credential #{name} ..."))

      {:error, reason} ->
        error("http credential add: #{reason}")
    end
  end

  defp http_cmd(["credential", "list" | _]) do
    case Enum.sort(Pepe.HttpTools.Credential.all()) do
      [] -> info(dim("no credentials. add one: mix pepe http credential add NAME --type basic --username ... --password ..."))
      list -> Enum.each(list, fn {name, c} -> info("#{bold(name)} #{dim("(#{c["type"]})")}") end)
    end
  end

  defp http_cmd(["credential", "remove", name | _]) do
    cond do
      not Map.has_key?(Pepe.HttpTools.Credential.all(), name) ->
        error("unknown credential: #{name}")

      (calls = Pepe.HttpTools.Credential.used_by(name)) != [] ->
        error("#{name} is used by #{Enum.join(Enum.sort(calls), ", ")}; change those first")

      true ->
        Config.delete_http_credential(name)
        ok("#{green(name)} removed")
    end
  end

  defp http_cmd(_) do
    info("""
    mix pepe http - fixed HTTP tools

      add NAME --url https://host/hook --description "what it does" \\
          [--method POST] [--header "Authorization: Bearer ${TOKEN}"] \\
          [--param "email:string:required:Registered e-mail"] [--untrusted] [--timeout MS]
      update NAME [--url U] [--method M] [--description D] [--credential C | --no-credential] \\
          [--header "K: V"] [--remove-header K] [--param ...] [--untrusted] [--timeout MS]
          changes only what you give; the rest of the call stays as it is
      list
      remove NAME
      credential add NAME --type basic --username U --password P
      credential add NAME --type bearer --token T
      credential add NAME --type header --header X-API-Key --value V
      credential list
      credential remove NAME

    A credential is a way of signing in, set up once and used by any number of calls with
    --credential NAME: Pepe builds the header. Each of its values takes a ${ENV_VAR} or a vault
    reference (quote it: --password "exec:op read 'op://Vault/item/password'").

    An agent calls one address that you wrote, and sees only the description and the
    parameters you declare: never the address, never the token. Put tokens as ${ENV_VAR}
    refs. A --param is NAME:TYPE[:required][:DESCRIPTION] with TYPE one of string, integer,
    number, boolean; repeat it for each one. Grant an agent the tool by adding http__NAME to
    its tools (http__* for all): mix pepe agent tools AGENT --add http__NAME.
    A header can also come straight from a vault, as the whole value:
      --header "Authorization: exec:op read 'op://Vault/item/field'"
    The command only sees the variables named in secrets.vault_env.
    GET sends the parameters in the query string, the other methods as a JSON body.
    """)
  end

  defp save_http_update(name, definition) do
    case Pepe.HttpTools.validate(name, definition) do
      :ok ->
        Config.put_http_tool(name, definition)
        ok("HTTP tool #{green(name)} updated")
        warning = Pepe.HttpTools.credential_warning(definition)
        if warning != "", do: error(String.trim(warning))

      {:error, reason} ->
        error("http update: #{reason}")
    end
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  # --param "email:string:required:Registered e-mail", repeatable (see Pepe.HttpTools.parse_param/1).
  defp parse_http_params(opts) do
    opts
    |> Keyword.get_values(:param)
    |> Enum.flat_map(&List.wrap(Pepe.HttpTools.parse_param(&1)))
    |> Enum.into(%{})
  end

  defp print_http_tool({name, cfg}) do
    info("\n#{bold("http__" <> name)}")
    info(dim("   #{cfg["method"] || "POST"} #{cfg["url"]}"))
    info(dim("   #{cfg["description"]}"))
    params = cfg["params"] || %{}
    if map_size(params) > 0, do: info(dim("   params: #{params |> Map.keys() |> Enum.sort() |> Enum.join(", ")}"))
    if map_size(cfg["headers"] || %{}) > 0, do: info(dim("   headers: #{cfg["headers"] |> Map.keys() |> Enum.join(", ")}"))
  end

  ###
  ### mcp (Model Context Protocol servers)
  ###

  defp mcp_cmd(["list" | _]) do
    case Config.mcp_servers() do
      m when map_size(m) == 0 ->
        info(dim("no MCP servers. add one: mix pepe mcp add NAME --command npx --args \"...\""))

      servers ->
        info(bold("✦ MCP servers"))

        Enum.each(servers, &print_mcp_server_line/1)
    end
  end

  defp mcp_cmd(["add", name | rest]) do
    {opts, _, _} =
      OptionParser.parse(rest,
        strict: [command: :string, args: :string, url: :string, header: :keep, transport: :string]
      )

    cond do
      opts[:url] && opts[:command] ->
        error("mcp add takes --url or --command, not both - a server is remote or local, not both")

      opts[:url] ->
        save_mcp_server(name, remote_server(opts))

      opts[:command] ->
        args = if opts[:args], do: String.split(opts[:args], " ", trim: true), else: []
        save_mcp_server(name, %{"command" => opts[:command], "args" => args, "env" => %{}})

      true ->
        error("mcp add needs --url (remote) or --command (local, e.g. npx)")
    end
  end

  defp mcp_cmd(["login", name | _]) do
    case Pepe.MCP.OAuth.login(name) do
      {:ok, credential} ->
        ok("signed in to #{green(name)}")
        info(dim("   issuer: #{credential.issuer}"))
        info(dim("   scope : #{credential.scope || "(none requested)"}"))
        info(dim("validate: mix pepe mcp tools #{name}"))

      {:error, {:unknown_server, _}} ->
        error("unknown MCP server: #{name}")

      {:error, {:not_a_remote_server, _}} ->
        error("#{name} is a local (stdio) server - OAuth only applies to a --url server")

      {:error, :mcp_no_registration_endpoint} ->
        error("this authorization server has no dynamic registration")
        info(dim("   create a client by hand there, then pin it in config.json:"))
        info(dim(~s(   "mcp": {"#{name}": {"oauth": {"client_id": "${MCP_CLIENT_ID}"}}})))

      {:error, reason} ->
        error("sign-in failed: #{inspect(reason)}")
    end
  end

  defp mcp_cmd(["logout", name | _]) do
    Pepe.MCP.OAuth.logout(name)
    ok("forgot the stored grant for #{green(name)}")
  end

  defp mcp_cmd(["tools", name | _]) do
    case Config.mcp_server(name) do
      nil ->
        error("unknown MCP server: #{name}")

      _ ->
        info(dim("connecting to #{name}..."))
        print_mcp_tools(name)
    end
  end

  defp mcp_cmd(["remove", name | _]) do
    case Config.mcp_server(name) do
      nil ->
        error("unknown MCP server: #{name}")

      _ ->
        Config.delete_mcp_server(name)
        ok("#{green(name)} removed")
    end
  end

  defp mcp_cmd(_) do
    info("""
    mix pepe mcp - external tool servers (Model Context Protocol)

      add NAME --command npx --args "-y @sentry/mcp-server@latest --access-token ${SENTRY_AUTH_TOKEN}"
      add NAME --url https://host/mcp --header "Authorization: Bearer ${MCP_TOKEN}"
      list                       list configured servers
      tools NAME                 connect and list its tools (validate)
      login NAME                 OAuth sign-in for a remote server (opens a browser)
      logout NAME                forget a stored OAuth grant
      remove NAME

    A server is either LOCAL (--command, spawned over stdio) or REMOTE (--url, reached
    over HTTP). A remote one negotiates its transport by itself; pin it with
    --transport streamable|sse only if the negotiation gets it wrong.

    Remote auth, in order of preference: a static key via --header, or `login` for a
    server that wants OAuth. Put tokens as ${ENV_VAR} refs. Grant an agent only the read
    tools by adding names like mcp__NAME__<tool> to its --tools (see: mix pepe agent).
    """)
  end

  defp remote_server(opts) do
    %{
      "url" => opts[:url],
      "headers" => parse_headers(opts),
      "transport" => opts[:transport] || "auto"
    }
  end

  # --header "Authorization: Bearer ${TOKEN}", repeatable. Split on the FIRST colon only:
  # the value is routinely a URL or a scheme-prefixed credential with colons of its own.
  defp parse_headers(opts) do
    opts
    |> Keyword.get_values(:header)
    |> Enum.flat_map(fn header ->
      case String.split(header, ":", parts: 2) do
        [key, value] -> [{String.trim(key), String.trim(value)}]
        _ -> []
      end
    end)
    |> Enum.into(%{})
  end

  defp save_mcp_server(name, map) do
    Config.put_mcp_server(name, map)
    ok("MCP server #{green(name)} saved")
    info(dim("validate: mix pepe mcp tools #{name}"))
  end

  defp print_mcp_server_line({name, cfg}) do
    info("\n#{bold(name)}")

    if cfg["url"] do
      info(dim("   #{cfg["url"]}  (#{cfg["transport"] || "auto"})"))
      info(dim("   auth: #{mcp_auth_label(name, cfg)}"))
    else
      info(dim("   #{cfg["command"]} #{Enum.join(cfg["args"] || [], " ")}"))
    end
  end

  defp mcp_auth_label(name, cfg) do
    cond do
      map_size(cfg["headers"] || %{}) > 0 -> "header (#{Enum.join(Map.keys(cfg["headers"]), ", ")})"
      Pepe.MCP.OAuth.credential(name) -> "oauth (signed in)"
      true -> "none - add --header, or run: mix pepe mcp login #{name}"
    end
  end

  defp print_mcp_tools(name) do
    case Pepe.MCP.tools(name) do
      {:ok, tools} ->
        info(bold("✦ #{name} tools") <> dim(" (grant read ones to an agent)"))
        Enum.each(tools, &print_mcp_tool_line(name, &1))

      {:error, reason} ->
        error("couldn't reach #{name}: #{inspect(reason)}")
    end
  end

  defp print_mcp_tool_line(name, t) do
    info("\n#{bold("mcp__#{name}__#{t["name"]}")}")
    info(dim("   #{String.slice(to_string(t["description"]), 0, 120)}"))
  end

  ###
  ### db - external Postgres connections for the db_query tool
  ###

  defp db_cmd(["list" | _]) do
    case Config.db_connections() do
      m when map_size(m) == 0 ->
        info(dim("no database connections. add one: mix pepe db add NAME --host ... --database ... --user ... --password ..."))

      conns ->
        info(bold("✦ database connections"))
        Enum.each(conns, &print_db_connection_line/1)
    end
  end

  defp db_cmd(["add", name | rest]) do
    {opts, _, _} =
      OptionParser.parse(rest,
        strict: [
          host: :string,
          port: :integer,
          database: :string,
          user: :string,
          password: :string,
          tenant_column: :string,
          tenant_mode: :string,
          tenant_value: :string
        ]
      )

    with {:ok, required} <- db_required_opts(opts),
         {:ok, tenant_binding} <- db_tenant_binding(opts) do
      save_db_connection(name, %{
        "engine" => "postgres",
        "host" => required.host,
        "port" => opts[:port] || 5432,
        "database" => required.database,
        "user" => required.user,
        "password" => required.password,
        "tenant_column" => opts[:tenant_column],
        "tenant_binding" => tenant_binding
      })
    else
      {:error, msg} -> error(msg)
    end
  end

  defp db_cmd(["remove", name | _]) do
    case Config.db_connection(name) do
      nil ->
        error("unknown database connection: #{name}")

      _ ->
        Config.delete_db_connection(name)
        ok("#{green(name)} removed")
    end
  end

  defp db_cmd(_) do
    info("""
    mix pepe db - external Postgres connections for the db_query tool (Postgres only)

      add NAME --host H --port 5432 --database D --user U --password ${DB_PASSWORD}
      add NAME ... --tenant-column company_id --tenant-mode fixed --tenant-value acme-inc
      add NAME ... --tenant-column company_id --tenant-mode agent_field --tenant-value project
      list                       list configured connections
      remove NAME

    A connection with no --tenant-column is unscoped (a single-tenant database). One WITH
    --tenant-column is tenant-scoped only if the database itself has a Row-Level Security
    policy enforcing it - this command binds the trusted tenant value, it does not create
    the policy. See the Database docs for the exact role/policy SQL to run once, by hand,
    on the target database.

    --tenant-mode fixed        --tenant-value is a literal (e.g. one connection per client)
    --tenant-mode agent_field  --tenant-value is "project" or "bare" - resolved from the
                               calling agent's own config at query time, never from the model

    The model calling db_query never sees or sets the tenant value - see the Database docs.
    """)
  end

  defp db_required_opts(opts) do
    with {:ok, host} <- db_fetch_opt(opts, :host),
         {:ok, database} <- db_fetch_opt(opts, :database),
         {:ok, user} <- db_fetch_opt(opts, :user),
         {:ok, password} <- db_fetch_opt(opts, :password) do
      {:ok, %{host: host, database: database, user: user, password: password}}
    end
  end

  defp db_fetch_opt(opts, key) do
    case opts[key] do
      v when is_binary(v) and v != "" -> {:ok, v}
      _ -> {:error, "db add needs --#{key |> to_string() |> String.replace("_", "-")}"}
    end
  end

  defp db_tenant_binding(opts) do
    case opts[:tenant_column] do
      col when is_binary(col) and col != "" ->
        with {:ok, mode} <- db_fetch_opt(opts, :tenant_mode),
             {:ok, value} <- db_fetch_opt(opts, :tenant_value),
             :ok <- db_validate_tenant_mode(mode, value) do
          {:ok, %{"mode" => mode, "value" => value}}
        end

      _ ->
        {:ok, nil}
    end
  end

  defp db_validate_tenant_mode("fixed", _value), do: :ok
  defp db_validate_tenant_mode("agent_field", value) when value in ["project", "bare"], do: :ok

  defp db_validate_tenant_mode("agent_field", _value),
    do: {:error, ~s(--tenant-value must be "project" or "bare" with --tenant-mode agent_field)}

  defp db_validate_tenant_mode(mode, _value), do: {:error, "--tenant-mode must be \"fixed\" or \"agent_field\", got #{inspect(mode)}"}

  defp save_db_connection(name, map) do
    Config.put_db_connection(name, map)
    ok("database connection #{green(name)} saved")

    case Pepe.Secrets.plaintext_in(map) do
      [] -> :ok
      secrets -> info(Pepe.Secrets.warning(secrets, "the database connection #{name}"))
    end
  end

  defp print_db_connection_line({name, %{"tenant_column" => col}}) when is_binary(col) and col != "" do
    info("\n#{bold(name)}")
    info(dim("   tenant-scoped on #{col}"))
  end

  defp print_db_connection_line({name, _cfg}) do
    info("\n#{bold(name)}")
    info(dim("   unscoped"))
  end

  ###
  ### slot - which plugin (if any) occupies an exclusive extension point
  ###

  defp slot_cmd(["list" | _]) do
    info(bold("✦ slots"))

    Enum.each(Pepe.Slots.status(), fn s ->
      note = if s.degraded?, do: dim(" (configured occupant unavailable, using default)"), else: ""
      info("\n#{bold(s.slot)}")
      info("   occupant: #{green(s.occupant)}#{note}")
      if s.occupant != s.default, do: info(dim("   default:  #{s.default}"))
    end)
  end

  defp slot_cmd(["set", slot, occupant | _]) do
    case Pepe.Config.put_slot(slot, occupant) do
      :ok -> ok("slot #{green(slot)} set to #{green(occupant)}")
      {:error, :unknown_slot} -> error("unknown slot #{inspect(slot)} (known: #{Enum.join(Pepe.Slots.names(), ", ")})")
    end
  end

  defp slot_cmd(["clear", slot | _]) do
    case Pepe.Config.delete_slot(slot) do
      :ok -> ok("slot #{green(slot)} reverted to its default")
      {:error, :unknown_slot} -> error("unknown slot #{inspect(slot)} (known: #{Enum.join(Pepe.Slots.names(), ", ")})")
    end
  end

  defp slot_cmd(_) do
    info("""
    #{bold("mix pepe slot")} - which plugin (if any) occupies an exclusive extension point

      slot list                    every slot, its current occupant, and its default
      slot set NAME PLUGIN         pin NAME (e.g. "memory") to an installed plugin's own name
      slot clear NAME              revert NAME to its default (same as `slot set NAME default`)

    A slot is exclusive: exactly one occupant answers for it, never a pile-up of several
    plugins all trying to. If the configured occupant crashes, times out, or is no longer
    installed, the call falls back to the default automatically - `slot list` flags this as
    "configured occupant unavailable" so it doesn't go unnoticed. Known slots: #{Enum.join(Pepe.Slots.names(), ", ")}.

    A slot's occupant can also be overridden per agent (`mix pepe agent add NAME --slots
    memory:plugin_name`) or per project (`"default_slots"` in a project's config) - this
    command only ever sets the installation-wide default.
    """)
  end

  defp policy_cmd(["list" | _]) do
    case Pepe.Permissions.Policy.status() do
      [] ->
        info(dim("no policy plugins installed"))

      policies ->
        info(bold("✦ policies"))
        Enum.each(policies, &print_policy_line/1)
    end
  end

  defp policy_cmd(["scope", name | rest]) do
    {opts, _} = OptionParser.parse!(rest, strict: [agents: :string, projects: :string, clear: :boolean])

    cond do
      opts[:clear] ->
        Pepe.Config.delete_policy_scope(name)
        ok("policy #{green(name)} scope cleared - applies to every agent again")

      opts[:agents] || opts[:projects] ->
        scope =
          %{}
          |> maybe_put_list("agents", opts[:agents])
          |> maybe_put_list("projects", opts[:projects])

        Pepe.Config.put_policy_scope(name, scope)
        ok("policy #{green(name)} scoped to #{describe_scope(scope)}")

      true ->
        error("usage: mix pepe policy scope NAME --agents a,b | --projects x,y | --clear")
    end
  end

  defp policy_cmd(_) do
    info("""
    #{bold("mix pepe policy")} - which agents/projects a fail-closed Pepe.Permissions.Policy plugin applies to

      policy list                                    every installed policy and its current scope
      policy scope NAME --agents a,b [--projects x,y]  restrict NAME to these agents and/or projects
      policy scope NAME --projects x,y                restrict NAME to every agent in these projects
      policy scope NAME --clear                       unscope NAME - applies to every agent again (the default)

    A policy still can't be opted out of by the agent it applies to - that's the whole point of
    it being fail-closed. Scoping is the operator's call, made here or in "policy_scope" in
    config.json, never the agent's own. No scope set for a policy's name means unscoped: every
    agent, exactly like before this command existed.
    """)
  end

  defp maybe_put_list(scope, _key, nil), do: scope
  defp maybe_put_list(scope, key, str), do: Map.put(scope, key, str |> String.split(",") |> Enum.map(&String.trim/1))

  defp describe_scope(scope) do
    [
      if(a = scope["agents"], do: "agents: #{Enum.join(a, ", ")}"),
      if(p = scope["projects"], do: "projects: #{Enum.join(p, ", ")}")
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("; ")
  end

  defp print_policy_line(%{name: name, scope: nil}), do: info("#{bold(name)}\n  scope: #{dim("every agent")}")
  defp print_policy_line(%{name: name, scope: scope}), do: info("#{bold(name)}\n  scope: #{describe_scope(scope)}")

  # `mix pepe review` - the queue of autonomous writes waiting for approval.
  defp review_cmd(["approve", id | _]) do
    case Pepe.Approval.approve(id) do
      {:ok, _} -> ok("approved #{id} - the change was applied")
      {:error, :not_found} -> error("no pending write with id #{id}")
    end
  end

  defp review_cmd(["reject", id | _]) do
    case Pepe.Approval.reject(id) do
      :ok -> ok("rejected #{id} - discarded, nothing was written")
      {:error, :not_found} -> error("no pending write with id #{id}")
    end
  end

  defp review_cmd(_) do
    case Pepe.Approval.list() do
      [] ->
        info(dim("no writes waiting for review."))
        info(dim("(the queue only fills when review is on: mix pepe config set review_writes true)"))

      entries ->
        info(bold("Autonomous writes awaiting review:") <> dim(" approve/reject with `mix pepe review approve|reject ID`\n"))

        Enum.each(entries, fn e ->
          args = get_in(e, ["tool_call", "function", "arguments"]) || ""
          info("#{green(e["id"])}  #{bold(e["tool"])} by #{e["agent"]}")
          info(dim("   " <> String.slice(to_string(args), 0, 160)))
        end)
    end
  end

  # `pepe version` - what is running, and on what. The build target is printed alongside
  # the number because it is the other half of a useful bug report: an "it won't start" is
  # a different problem on pepe_linux_arm than on pepe_macos_x86.
  defp version_cmd do
    info("pepe #{Pepe.Update.current()}")

    if Pepe.Update.running_from_source?() do
      info(dim("running from a source checkout"))
    else
      info(dim(Pepe.Update.target() || "unknown build target"))
    end
  end

  # `mix pepe update` - self-update the packaged binary to the latest release.
  defp update_cmd do
    info(dim("checking for a newer release..."))

    case Pepe.Update.run() do
      {:ok, :updated, v} ->
        ok("updated to v#{v}  (previous binary kept as pepe.old) - restart pepe to run it")
        # An update only ever swaps the binary - it never touches an agent's own persona/
        # config, but the scaffolding Pepe itself wraps around every agent's prompt (see
        # Pepe.Agent.Workspace.system_prompt/1) is baked into the code, so a real release can
        # still change what every agent is actually told, for every agent, the moment it runs.
        # Named here instead of left silent: read CHANGELOG.md for what changed, and
        # `mix pepe agent prompt NAME` shows exactly what any one agent's prompt looks like now.
        info(dim("see CHANGELOG.md for what changed - `mix pepe agent prompt NAME` shows any agent's assembled prompt as it stands now"))

      {:ok, :up_to_date, v} ->
        ok("already on the latest version (v#{v})")

      {:error, :from_source} ->
        info(yellow("you're running from a source checkout, not the binary - update with `git pull`"))

      {:error, :unsupported_platform} ->
        error("no prebuilt binary for this platform - build from source or use `mix pepe`")

      {:error, reason} ->
        error("update failed: #{describe(reason)}")
    end
  end

  # `mix pepe doctor [--offline]` - health-check the setup (live probes by default).
  defp doctor_cmd(rest) do
    live? = "--offline" not in rest
    info(bold("✦ Pepe doctor") <> dim(if live?, do: " (live probes)", else: " (offline)"))

    # `checks/1` always returns at least the ones that need no config, so there is no
    # empty case to write a branch for: it would be dead code, and Dialyzer says so.
    checks = Pepe.Doctor.checks(live: live?)

    Enum.each(checks, fn
      {area, subject, :ok} -> info("#{green("✓")} [#{area}] #{subject}")
      {area, subject, {:warn, msg}} -> info("#{dim("⚠")} [#{area}] #{subject} - #{msg}")
      {area, subject, {:error, msg}} -> error("[#{area}] #{subject} - #{msg}")
    end)

    if Pepe.Doctor.healthy?(checks) do
      ok("healthy")
    else
      error("issues found - fix the ✗ items above")
    end
  end

  defp help do
    puts(@moduledoc |> String.replace(~r/^## /m, ""))
  end

  ###
  ### output helpers
  ###

  # The escript/release entry point (Pepe.CLI) sets this - there's no `mix`
  # there, so usage/help text (written once, for `mix pepe ...`) should read
  # as `pepe ...` instead. Every stdout call in this module goes through
  # `puts/1` so this applies uniformly, not just to the top-level help text.
  defp cli_text(msg) do
    if Process.get(:pepe_cli_standalone, false), do: String.replace(msg, "mix pepe", "pepe"), else: msg
  end

  defp puts(msg), do: IO.puts(cli_text(msg))

  defp ok(msg), do: puts(green("✓ ") <> msg)
  defp info(msg), do: puts(msg)
  defp error(msg), do: IO.puts(:stderr, red("✗ ") <> cli_text(msg))

  defp green(s), do: IO.ANSI.green() <> s <> IO.ANSI.reset()
  defp red(s), do: IO.ANSI.red() <> s <> IO.ANSI.reset()
  defp yellow(s), do: IO.ANSI.yellow() <> s <> IO.ANSI.reset()
  defp bold(s), do: IO.ANSI.bright() <> s <> IO.ANSI.reset()
  defp dim(s), do: IO.ANSI.faint() <> s <> IO.ANSI.reset()
end
