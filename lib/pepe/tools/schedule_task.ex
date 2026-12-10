defmodule Pepe.Tools.ScheduleTask do
  @moduledoc """
  Create and manage the agent's own **scheduled tasks** (crons) from a conversation.

  A scheduled task runs a self-contained prompt on a recurring schedule, in a fresh
  session with no chat history - so when the agent creates one it must bake the full
  context into `prompt` (what to do, which data, the window), exactly the way the
  user described it in chat.

  An agent has this capability only when the tool is in its allowlist; it's a risky
  tool, so each call still goes through the permission gate (the human authorizes it)
  unless pre-approved.

  A task may instead run a shell `command` with no AI: silent when it prints nothing, and
  waking the agent only when it prints something (`wake`). See `Pepe.Cron`.

  Actions: `create`, `list`, `remove`, `enable`, `disable`, `run` (force it now to
  preview), `history` (recent runs). Schedule is a standard 5-field cron expression
  in a named timezone; if the task doesn't name a timezone the config default is used.
  """

  @behaviour Pepe.Tools.Tool

  import Pepe.Tools.Tool, only: [function: 3]

  alias Pepe.Config
  alias Pepe.Config.Cron
  alias Pepe.Cron.Log

  @impl true
  def name, do: "schedule_task"

  @impl true
  def spec do
    function(
      "schedule_task",
      """
      Create and manage your own scheduled tasks (recurring jobs). A task runs on a \
      cron schedule in a FRESH session with no memory of this chat, so when you \
      `create` one you must write a self-contained `prompt` that includes everything \
      needed to do the job (context, what to check, the window). Confirm the details \
      with the user first (what, when, timezone, where to report).

      COST: a task with a `prompt` and no `command` calls the AI on EVERY run, so one \
      that fires more than hourly is refused unless the user has confirmed the cost \
      (`confirm_cost`). For "check something often, act only when it matters", pass a \
      `command` instead: a shell script run with no AI at all. If it prints nothing, \
      nothing happens and nothing is spent. If it prints something, that is delivered as \
      it is, or, with `wake: true`, handed to you as data together with `prompt` so you \
      can judge it. One script can cover every conversation; do not make one task per \
      contact. The script keeps its own record of what it already handled, so a repeat \
      run does not repeat the work.

      WHO ANSWERS: with `wake: true` the script runs as you, but it can wake ANOTHER \
      agent instead (`wake_agent`, one you are allowed to message). That agent reads what \
      the script printed and writes the reply, and needs no shell, no secret and no \
      admin access of its own. Use it when a customer-facing agent should be the one \
      deciding and speaking while you, the agent with the shell, do the checking. To put \
      that reply in a customer's own chat on Slack, WhatsApp or another channel, set \
      `deliver` to "conversation:<session key>" (the key of that conversation, for \
      instance "slack:support:C123"); it is sent as that agent's plain message, with no \
      task title on it. Never ask the user for a credential to do this: this is the way.

      CLOSING THE LOOP: when the answer must be checked again before it is acted on (the \
      conversation may have moved on, a person may have taken over, it must go out only \
      once), pass `then`: a second script that runs after the agent answered, as you, with \
      the first script's output and the agent's reply as JSON on stdin (also in the file \
      named by $PEPE_CRON_INPUT). The destination must come from what the first script \
      selected, never from the agent's words. It re-checks, sends, and records that it \
      sent. What it prints is delivered like any output; print nothing if it sent already.

      actions:
      - create: needs `name`, `schedule` (5-field cron, e.g. "0 8 * * *" \
        = 08:00 daily) and either `prompt` (the AI runs it) or `command` (a script, \
        see COST; needs the shell tool, and `prompt` too when `wake` is true); \
        optional `timezone` (IANA, e.g. "America/Sao_Paulo", \
        "Europe/Berlin" - omit to use the default), `model` (a configured model to \
        run it with), `then` (with `wake`: the script that acts on the answer), `wake_agent` (with `wake`: the agent to wake instead of you), \
        `deliver` ("telegram:<chat_id>" to report to a chat, "conversation:<session key>" \
        to answer inside a conversation on a channel, "none" to report nowhere; omit to \
        report back to THIS chat).
      - list: show all scheduled tasks.
      - run: force a task now to preview it - needs `id`.
      - enable / disable / remove: needs `id`.
      - history: recent runs of a task - needs `id`.
      """,
      %{
        "type" => "object",
        "properties" => %{
          "action" => %{
            "type" => "string",
            "enum" => ~w(create list run enable disable remove history),
            "description" => "What to do."
          },
          "id" => %{
            "type" => "string",
            "description" => "Task id (for run/enable/disable/remove/history)."
          },
          "name" => %{"type" => "string", "description" => "Human label for the task."},
          "prompt" => %{
            "type" => "string",
            "description" => "Self-contained instructions the task runs each time (no chat memory)."
          },
          "schedule" => %{
            "type" => "string",
            "description" => "5-field cron expression, e.g. \"0 8 * * *\" for 08:00 every day."
          },
          "timezone" => %{
            "type" => "string",
            "description" => "IANA timezone, e.g. \"America/Sao_Paulo\". Omit for the configured default."
          },
          "command" => %{
            "type" => "string",
            "description" => "Shell script to run each time instead of the AI. Prints nothing = nothing happens. Needs the shell tool."
          },
          "wake" => %{
            "type" => "boolean",
            "description" => "With `command`: when it prints something, run the AI on `prompt` plus that output."
          },
          "wake_agent" => %{
            "type" => "string",
            "description" =>
              "With `wake`: wake this agent instead of yourself, one you are allowed to message. It decides and answers; the script still runs as you."
          },
          "then" => %{
            "type" => "string",
            "description" =>
              "With `wake`: a second shell script that runs AFTER the woken agent answered, as you. It receives what the first script printed and the agent's reply as JSON on stdin. Put the final re-check and the actual sending here."
          },
          "confirm_cost" => %{
            "type" => "boolean",
            "description" => "Only after the user has agreed to the AI running on every run of a task that fires more than hourly."
          },
          "model" => %{
            "type" => "string",
            "description" => "Configured model to run the task with (optional)."
          },
          "deliver" => %{
            "type" => "string",
            "description" =>
              "\"telegram:<chat_id>\", \"conversation:<session key>\" (a conversation on a channel such as slack:support:C123), or \"none\". Omit to report back to this chat."
          }
        },
        "required" => ["action"]
      }
    )
  end

  @impl true
  def run(%{"action" => action} = args, ctx) do
    if ctx[:agent], do: dispatch(action, args, ctx), else: {:error, "no calling agent in context"}
  end

  def run(_args, _ctx), do: {:error, "schedule_task needs an `action`"}

  defp dispatch("create", args, ctx), do: create(args, ctx)
  defp dispatch("list", _args, _ctx), do: {:ok, render_list(Config.crons())}
  defp dispatch("run", %{"id" => id}, _ctx), do: force_run(id)
  defp dispatch("enable", %{"id" => id}, _ctx), do: toggle(id, true)
  defp dispatch("disable", %{"id" => id}, _ctx), do: toggle(id, false)
  defp dispatch("remove", %{"id" => id}, _ctx), do: remove(id)
  defp dispatch("history", %{"id" => id}, _ctx), do: history(id)
  defp dispatch(action, _args, _ctx), do: {:error, "unknown or incomplete action: #{action}"}

  defp create(args, ctx) do
    with {:ok, name} <- fetch(args, "name"),
         {:ok, schedule} <- fetch(args, "schedule"),
         :ok <- validate_schedule(schedule),
         {:ok, job} <- job(args, ctx),
         cron = build(args, ctx, name, schedule, job),
         :ok <- check_cost(cron, args) do
      Config.put_cron(cron)
      {:ok, "Scheduled task created.\n\n" <> describe(cron)}
    end
  end

  # What the task does: a script (no AI), a script that wakes the agent, or the agent itself.
  defp job(args, ctx) do
    case blank_to_nil(args["command"]) do
      nil -> with {:ok, prompt} <- fetch(args, "prompt"), do: {:ok, %{kind: "prompt", prompt: prompt}}
      command -> script_job(command, args, ctx)
    end
  end

  defp script_job(command, args, ctx) do
    wake? = args["wake"] == true

    with :ok <- require_shell(ctx[:agent]),
         :ok <- guard(command),
         {:ok, prompt} <- if(wake?, do: fetch(args, "prompt"), else: {:ok, blank_to_nil(args["prompt"])}),
         {:ok, wake_agent} <- wake_agent(args, ctx[:agent], wake?),
         {:ok, then_command} <- then_command(args, wake?) do
      {:ok, %{kind: "script", command: command, wake: wake?, prompt: prompt, wake_agent: wake_agent, then: then_command}}
    end
  end

  # The step after the agent answers is shell too, so it gets the same refusals as the first one.
  defp then_command(args, wake?) do
    case blank_to_nil(args["then"]) do
      nil -> {:ok, nil}
      _ when not wake? -> {:error, "`then` only makes sense with `wake: true`"}
      command -> with :ok <- guard(command), do: {:ok, command}
    end
  end

  # Waking someone else uses the same directed allowlist as messaging them (`can_message`), so a
  # scheduled task is not a way round it.
  defp wake_agent(args, agent, wake?) do
    case blank_to_nil(args["wake_agent"]) do
      nil -> {:ok, nil}
      _ when not wake? -> {:error, "`wake_agent` only makes sense with `wake: true`"}
      name when name == agent.name -> {:ok, nil}
      name -> peer_to_wake(name, agent)
    end
  end

  defp peer_to_wake(name, agent) do
    cond do
      name not in (agent.can_message || []) -> {:error, "Agent #{name} isn't available to you."}
      is_nil(Config.get_agent(name)) -> {:error, "Unknown agent: #{name}"}
      true -> {:ok, name}
    end
  end

  # A script is shell on a timer with nobody watching, so an agent with no shell of its own
  # does not get one through here.
  defp require_shell(%{tools: tools}) when is_list(tools) do
    if "bash" in tools, do: :ok, else: {:error, "this agent has no shell tool, so it cannot schedule a script"}
  end

  defp require_shell(_), do: {:error, "this agent has no shell tool, so it cannot schedule a script"}

  defp guard(command) do
    case Pepe.Sandbox.guard(command) do
      :ok -> :ok
      {:block, why} -> {:error, "refused: #{why}"}
    end
  end

  defp build(args, ctx, name, schedule, job) do
    %Cron{
      id: unique_id(name),
      name: name,
      agent: ctx[:agent].name,
      prompt: job.prompt,
      kind: job.kind,
      command: job[:command],
      wake: job[:wake] || false,
      wake_agent: job[:wake_agent],
      then: job[:then],
      schedule: schedule,
      timezone: args["timezone"] || Config.default_timezone(),
      model: blank_to_nil(args["model"]),
      # An empty string is "omitted", not a real target - fall back to this chat.
      # (In Elixir `"" || x` keeps the "", so normalize blanks to nil first.)
      deliver: blank_to_nil(args["deliver"]) || default_deliver(ctx),
      enabled: true
    }
  end

  # An AI call on every run of a frequent schedule adds up without anyone seeing it, so it needs a
  # yes from the person, not only from the agent. Scripts never reach this: they spend nothing
  # until they find something.
  defp check_cost(cron, args) do
    if Pepe.Cron.frequent_ai?(cron) and args["confirm_cost"] != true do
      runs = Pepe.Cron.runs_per_day(cron.schedule)

      {:error,
       "not created: this runs the AI on every run, about #{runs} times a day, and each one is a paid call even when there is nothing to do. " <>
         "If a cheap check can tell when the AI is needed, create it with a `command` (a script that prints nothing when there is nothing to do) " <>
         "and `wake: true`. If the user really wants the AI on every run, tell them the number and, once they agree, repeat the call with `confirm_cost: true`."}
    else
      :ok
    end
  end

  defp force_run(id) do
    case Config.get_cron(id) do
      nil ->
        {:error, "no scheduled task with id #{id}"}

      cron ->
        case Pepe.Cron.run(cron, :agent) do
          {:ok, output} -> {:ok, "Ran #{id} now:\n\n#{output}"}
          {:error, reason} -> {:error, "task #{id} failed: #{inspect(reason)}"}
        end
    end
  end

  defp toggle(id, enabled?) do
    case Config.get_cron(id) do
      nil ->
        {:error, "no scheduled task with id #{id}"}

      cron ->
        Config.put_cron(%{cron | enabled: enabled?})
        {:ok, "Task #{id} #{if enabled?, do: "enabled", else: "disabled"}."}
    end
  end

  defp remove(id) do
    case Config.get_cron(id) do
      nil ->
        {:error, "no scheduled task with id #{id}"}

      _cron ->
        Config.delete_cron(id)
        Log.delete(id)
        {:ok, "Task #{id} removed."}
    end
  end

  defp history(id) do
    case Log.tail(id, 10) do
      [] ->
        {:ok, "No runs recorded yet for #{id}."}

      entries ->
        {:ok, "Recent runs of #{id}:\n\n" <> Enum.map_join(entries, "\n", &format_entry/1)}
    end
  end

  ###
  ### helpers
  ###

  defp render_list([]), do: "No scheduled tasks."

  defp render_list(crons) do
    Enum.map_join(crons, "\n\n", &describe/1)
  end

  defp cost_line(%Cron{kind: "script", wake: true}), do: "  cost: no AI until the script prints something"
  defp cost_line(%Cron{kind: "script"}), do: "  cost: no AI"
  defp cost_line(%Cron{kind: "prompt"} = c), do: "  cost: an AI call on every run (about #{Pepe.Cron.runs_per_day(c.schedule)} a day)"
  defp cost_line(_), do: nil

  defp describe(%Cron{} = c) do
    next = Pepe.Cron.next_run(c)

    [
      "• #{c.id} - #{c.name}#{if c.enabled, do: "", else: " (disabled)"}",
      "  when: #{c.schedule} (#{c.timezone})",
      next && "  next: #{Calendar.strftime(next, "%Y-%m-%d %H:%M %Z")}",
      "  deliver: #{c.deliver}",
      c.kind == "script" && "  script: #{c.command}",
      cost_line(c),
      c.model && "  model: #{c.model}"
    ]
    |> Enum.reject(&(&1 in [nil, false]))
    |> Enum.join("\n")
  end

  defp format_entry(%{"at" => at, "ok" => ok?, "source" => src, "output" => out}) do
    "#{if ok?, do: "✅", else: "⚠️"} #{local_time(at)} (#{src})\n#{String.slice(to_string(out), 0, 300)}"
  end

  defp format_entry(entry), do: inspect(entry)

  # A run's timestamp in the configured timezone (not UTC).
  defp local_time(at) do
    with {:ok, utc} <- DateTime.from_unix(at),
         {:ok, dt} <- DateTime.shift_zone(utc, Config.default_timezone()) do
      Calendar.strftime(dt, "%Y-%m-%d %H:%M %Z")
    else
      _ -> to_string(at)
    end
  end

  # Report back to the originating chat by default, else nowhere.
  defp default_deliver(ctx) do
    case ctx[:session_key] do
      "telegram:" <> _ = key -> key
      key -> channel_conversation(key)
    end
  end

  # A conversation on a webhook channel (`<provider>:<owner>:<from>`) can be answered into later;
  # the dashboard's own chat and anything else cannot, so those report nowhere.
  defp channel_conversation(key) when is_binary(key) do
    case String.split(key, ":", parts: 3) do
      [provider, _owner, _from] -> if Pepe.Webhooks.provider(provider), do: "conversation:" <> key, else: "none"
      _ -> "none"
    end
  end

  defp channel_conversation(_key), do: "none"

  defp validate_schedule(schedule) do
    case Pepe.Cron.parse(schedule) do
      {:ok, _} -> :ok
      {:error, msg} -> {:error, "invalid cron expression #{inspect(schedule)}: #{msg}"}
    end
  end

  defp fetch(args, key) do
    case blank_to_nil(args[key]) do
      nil -> {:error, "create needs `#{key}`"}
      value -> {:ok, value}
    end
  end

  defp blank_to_nil(v) when is_binary(v), do: if(String.trim(v) == "", do: nil, else: v)
  defp blank_to_nil(v), do: v

  # A readable, unique id derived from the name (append -2, -3, ... on collision).
  defp unique_id(name) do
    base =
      name
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/u, "-")
      |> String.trim("-")
      |> then(fn s -> if s == "", do: "task", else: s end)

    taken = Enum.map(Config.crons(), & &1.id)

    if base in taken do
      Stream.iterate(2, &(&1 + 1))
      |> Enum.find_value(&suffixed_id(base, &1, taken))
    else
      base
    end
  end

  defp suffixed_id(base, n, taken) do
    candidate = "#{base}-#{n}"
    if candidate not in taken, do: candidate
  end
end
