defmodule Pepe.Cron do
  @moduledoc """
  Runs a single scheduled task and delivers its result.

  A cron fires in a **fresh, stateless run** (`Pepe.Agent.oneshot/3`) - it carries
  no chat history, which is why the stored `prompt` must be self-contained. The
  result is delivered to the cron's `deliver` target (a Telegram chat, or the log).

  Schedule matching and next-run computation go through `crontab`; timezones through
  the configured `tz` database, so `"America/Sao_Paulo"`, `"Europe/Berlin"`, etc. all
  resolve without anything being hard-coded.
  """

  require Logger

  alias Pepe.Config
  alias Pepe.Config.Cron
  alias Crontab.CronExpression.Parser
  alias Crontab.DateChecker
  alias Crontab.Scheduler

  @doc "Parse a cron expression string, e.g. `\"0 8 * * *\"`."
  @spec parse(String.t()) :: {:ok, Crontab.CronExpression.t()} | {:error, term()}
  def parse(schedule) when is_binary(schedule), do: Parser.parse(schedule)

  @doc "Is `cron` due at `naive_dt` (a NaiveDateTime already in the cron's timezone)?"
  @spec due?(Cron.t(), NaiveDateTime.t()) :: boolean()
  def due?(%Cron{schedule: schedule}, %NaiveDateTime{} = naive_dt) do
    case parse(schedule) do
      {:ok, expr} -> DateChecker.matches_date?(expr, naive_dt)
      {:error, _} -> false
    end
  end

  # Past this many runs a day, an agent turn on every run is a bill, not a convenience.
  @frequent_runs_per_day 24

  @doc "How many times a day `schedule` fires, counted over the next 24 hours (capped at 1500)."
  @spec runs_per_day(String.t()) :: non_neg_integer()
  def runs_per_day(schedule) when is_binary(schedule) do
    now = NaiveDateTime.utc_now()
    horizon = NaiveDateTime.add(now, 86_400)

    with {:ok, expr} <- parse(schedule),
         {:ok, dates} <- safe_next_dates(expr, now) do
      Enum.count(dates, &(NaiveDateTime.compare(&1, horizon) != :gt))
    else
      _ -> 0
    end
  end

  defp safe_next_dates(expr, now) do
    {:ok, Scheduler.get_next_run_dates(expr, now) |> Enum.take(1500) |> Enum.to_list()}
  rescue
    _ -> :error
  end

  @doc """
  Does this cron call the model on every run, and often enough to matter? Only the "prompt"
  kind does that on a schedule: a script spends nothing until it wakes the agent.
  """
  @spec frequent_ai?(Cron.t()) :: boolean()
  def frequent_ai?(%Cron{kind: "prompt", schedule: schedule}), do: runs_per_day(schedule) > @frequent_runs_per_day
  def frequent_ai?(_), do: false

  @doc "The most a person should be asked to confirm: the fastest a model-per-run job may go unasked."
  def frequent_runs_per_day, do: @frequent_runs_per_day

  @doc """
  Next fire time as a `DateTime` in the cron's own timezone (for display), or nil
  when the schedule can't be parsed.
  """
  @spec next_run(Cron.t()) :: DateTime.t() | nil
  def next_run(%Cron{schedule: schedule, timezone: tz}) do
    with {:ok, expr} <- parse(schedule),
         {:ok, now} <- DateTime.now(tz),
         {:ok, naive} <- Scheduler.get_next_run_date(expr, DateTime.to_naive(now)) do
      case DateTime.from_naive(naive, tz) do
        {:ok, dt} -> dt
        # Skip forward through a DST gap / pick the later side of an overlap.
        {:ambiguous, _first, later} -> later
        {:gap, _just_before, just_after} -> just_after
        _ -> nil
      end
    else
      _ -> nil
    end
  end

  @doc """
  Catch-up: did this cron **miss** a firing (server was down/asleep at the scheduled
  time)? True when the most recent scheduled time passed without a run and we're
  still inside the grace window - half the job's period, clamped to 2min-2h. Used by
  the scheduler to fire a missed job ONCE on recovery, anchored to `last_run`.
  Returns `{true, missed_time_iso}` or `false`.
  """
  @spec missed?(Cron.t()) :: {true, String.t()} | false
  def missed?(%Cron{schedule: schedule, timezone: tz, last_run: last_run}) do
    with {:ok, expr} <- parse(schedule),
         {:ok, now} <- DateTime.now(tz),
         naive = DateTime.to_naive(now),
         {:ok, prev} <- Crontab.Scheduler.get_previous_run_date(expr, naive),
         {:ok, next} <- Scheduler.get_next_run_date(expr, naive),
         {:ok, prev_dt} <- from_naive(prev, tz) do
      period = NaiveDateTime.diff(next, prev)
      grace = period |> div(2) |> max(120) |> min(7200)
      overdue = DateTime.diff(now, prev_dt)
      prev_unix = DateTime.to_unix(prev_dt)

      # Never ran, or last run predates the missed slot - and we're within grace.
      if (last_run || 0) < prev_unix and overdue > 0 and overdue <= grace do
        {true, NaiveDateTime.to_iso8601(prev)}
      else
        false
      end
    else
      _ -> false
    end
  end

  defp from_naive(naive, tz) do
    case DateTime.from_naive(naive, tz) do
      {:ok, dt} -> {:ok, dt}
      {:ambiguous, _first, later} -> {:ok, later}
      {:gap, _before, just_after} -> {:ok, just_after}
      other -> other
    end
  end

  @doc """
  Run a cron now: execute the agent on the stored prompt in a fresh session, record
  the outcome (both `last_result` and the append-only run log), and deliver it.

  `source` is `:scheduler` (fired by the timer), `:manual` (forced from the CLI or
  dashboard) or `:agent` (forced from a chat). Returns `{:ok, output}` or
  `{:error, reason}`.
  """
  @spec run(Cron.t(), atom()) :: {:ok, String.t()} | {:error, term()}
  def run(cron, source \\ :manual)

  def run(%Cron{} = cron, source) do
    Config.put_locale()
    notify({:cron_run, :started, cron.id})

    result =
      case run_job(cron) do
        # A script with nothing to say: no delivery, no history line (it would be one every
        # few minutes of "nothing"), only the moment it last looked.
        {:ok, "", _messages} when cron.kind == "script" ->
          Config.put_cron(%{cron | last_run: System.system_time(:second), last_result: "(nothing to report)"})
          {:ok, ""}

        # The follow-up step acted on the agent's answer and had nothing to print: the run is
        # recorded (the model was paid) and there is nothing left to deliver.
        {:handled, reply} ->
          record(cron, source, true, reply, true)
          {:ok, reply}

        {:ok, output, _messages} ->
          record(cron, source, true, output, cron.kind == "script" and cron.wake)
          deliver(cron.deliver, format(cron, output))
          {:ok, output}

        {:error, reason} ->
          Logger.warning("cron #{cron.id} failed: #{inspect(reason)}")
          record(cron, source, false, "⚠️ error: #{inspect(reason)}")
          {:error, reason}
      end

    notify({:cron_run, :finished, cron.id})
    result
  end

  @doc """
  Record that a due run did not happen, because the previous one was still going.

  It goes in the same run log as a real run, and counts as a failure, because that is what it
  is: the job did not do the thing it was scheduled to do. A skip that only whispered into a
  log file nobody opens would let a job quietly stop happening on schedule, and the first sign
  of it would be that whatever it was supposed to do had stopped being done.
  """
  @spec skipped(Cron.t()) :: :ok
  def skipped(%Cron{} = cron) do
    # Written down before it is announced, and in that order on purpose: a listener told the
    # skip happened will go and read the log, and it should find it there.
    record(
      cron,
      :scheduler,
      false,
      "⏭️ skipped: the previous run was still going. This job takes longer than its own " <>
        "schedule allows. Give it a longer interval, make it do less, or set `overlap: true` " <>
        "if running it on top of itself is genuinely what you want."
    )

    notify({:cron_run, :skipped, cron.id})
    :ok
  end

  @doc "PubSub topic that carries `{:cron_run, :started | :finished | :skipped, id}` for every run."
  def runs_topic, do: "crons:runs"

  # Announce a run's lifecycle so any live surface can show it as running, from any source
  # (dashboard button or the scheduler firing on its own). Best-effort: never break a run.
  defp notify(message) do
    Phoenix.PubSub.broadcast(Pepe.PubSub, runs_topic(), message)
  rescue
    _ -> :ok
  end

  # A "consolidate" cron runs the restricted memory-housekeeping pass; a "flow" cron
  # replays a promoted Pepe.Flow, no model call at all; a normal cron runs the agent on
  # its stored prompt.
  defp run_job(%Cron{kind: "consolidate"} = cron), do: Pepe.Agent.consolidate(cron.agent)

  defp run_job(%Cron{kind: "script"} = cron), do: run_script(cron)

  defp run_job(%Cron{kind: "flow", agent: agent, flow: flow_name} = _cron) do
    case Pepe.Flow.get(agent, flow_name) do
      nil ->
        {:error, {:unknown_flow, flow_name}}

      flow ->
        case Pepe.Flow.run(flow) do
          {:ok, results} -> {:ok, "flow #{flow_name} completed (#{length(results)} step(s))", []}
          {:error, reason} -> {:error, reason}
        end
    end
  end

  defp run_job(%Cron{kind: "graph", agent: agent, graph: graph_name} = _cron) do
    case Pepe.Graph.run(agent, graph_name, nil, source: "cron") do
      {:ok, %{"status" => "waiting_human"} = run} ->
        {:ok, "graph #{graph_name} paused at #{run["current_node"]} (run #{run["id"]}) - waiting on a human", []}

      {:ok, %{"status" => "done"} = run} ->
        {:ok, "graph #{graph_name} completed (run #{run["id"]})", []}

      {:ok, %{"status" => "failed", "error" => error}} ->
        {:error, error}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp run_job(%Cron{} = cron) do
    opts = [source: "cron"] ++ if(cron.model, do: [model: Config.get_model(cron.model)], else: [])
    Pepe.Agent.oneshot(cron.agent, cron.prompt, opts)
  end

  @script_timeout 120_000

  # Run the command the way the agent's own `bash` tool would (same workspace, same sandbox, same
  # refusals), then decide from what it printed: nothing, deliver it, or wake the agent with it.
  defp run_script(%Cron{command: command} = cron) when is_binary(command) do
    with %{} = agent <- Config.get_agent(cron.agent) || {:error, {:unknown_agent, cron.agent}},
         :ok <- guard_command(command),
         {:ok, output} <- exec(command, agent) do
      script_result(cron, String.trim(output))
    end
  end

  defp run_script(_cron), do: {:error, :script_has_no_command}

  defp guard_command(command) do
    case Pepe.Sandbox.guard(command) do
      :ok -> :ok
      {:block, why} -> {:error, {:refused, why}}
    end
  end

  defp exec(command, agent, input \\ nil) do
    cwd = Pepe.Agent.Workspace.cwd_in_ctx(%{agent: agent})
    {argv, env, cleanup} = prepare(command, input)

    task =
      Task.async(fn ->
        Pepe.Sandbox.cmd("sh", argv, [cd: cwd, env: env, stderr_to_stdout: true], agent)
      end)

    try do
      case Task.yield(task, @script_timeout) || Task.shutdown(task, :brutal_kill) do
        {:ok, {output, 0}} -> {:ok, output}
        {:ok, {output, status}} -> {:error, {:script_exit, status, clip(output)}}
        nil -> {:error, {:script_timeout, @script_timeout}}
      end
    after
      cleanup.()
    end
  end

  # Input for a command (what the check printed and what the agent answered) goes in a private
  # temp file, handed to the command on stdin and by path in PEPE_CRON_INPUT, then removed.
  defp prepare(command, nil), do: {["-c", command], [], fn -> :ok end}

  defp prepare(command, input) do
    path = Path.join(System.tmp_dir!(), "pepe_cron_#{System.unique_integer([:positive])}.json")
    File.write!(path, input)
    File.chmod!(path, 0o600)
    quoted = "'" <> String.replace(path, "'", "'\\''") <> "'"
    {["-c", "{\n" <> command <> "\n} < " <> quoted], [{"PEPE_CRON_INPUT", path}], fn -> File.rm(path) end}
  end

  defp script_result(_cron, ""), do: {:ok, "", []}
  defp script_result(%Cron{wake: false}, output), do: {:ok, output, []}

  defp script_result(%Cron{wake: true} = cron, output) do
    # What the script printed may carry text somebody else wrote (a customer's message, say), so
    # it goes in as quoted data with the same boundary every other outside source gets.
    printed = Pepe.Security.ExternalContent.mark_untrusted("cron script #{cron.id}", Pepe.Security.ExternalContent.sanitize(output))
    prompt = "#{cron.prompt}\n\nThe check script printed:\n#{printed}"

    opts = [source: "cron"] ++ if(cron.model, do: [model: Config.get_model(cron.model)], else: [])

    case Pepe.Agent.oneshot(cron.wake_agent || cron.agent, prompt, opts) do
      {:ok, reply, _messages} = answered -> follow_up(cron, output, reply, answered)
      other -> other
    end
  end

  # The step after the agent's answer: a command, run as the task's own agent, that is handed what
  # the check printed and what the agent said. Without one, the answer is the result.
  defp follow_up(%Cron{then: nil}, _printed, _reply, answered), do: answered

  defp follow_up(%Cron{then: command} = cron, printed, reply, _answered) do
    input = Jason.encode!(%{"printed" => printed, "reply" => reply})

    with %{} = agent <- Config.get_agent(cron.agent) || {:error, {:unknown_agent, cron.agent}},
         :ok <- guard_command(command),
         {:ok, out} <- exec(command, agent, input) do
      case String.trim(out) do
        "" -> {:handled, reply}
        text -> {:ok, text, []}
      end
    end
  end

  @doc """
  Deliver `text` to a target string: `"telegram:<chat_id>"` sends to that chat,
  `"none"` sends nowhere (the run is still recorded in the history), anything else
  goes to the app log.
  """
  def deliver("telegram:" <> chat_id, text) do
    Pepe.Gateways.Telegram.deliver(chat_id, text)
  end

  def deliver("none", _text), do: :ok

  # A conversation, by its session key: the customer's own chat on Slack, WhatsApp or any plugin
  # channel, or a Telegram chat. What is sent there is the reply alone, with no task header
  # (see `format/2`), because the person on the other end never asked for a scheduled task.
  def deliver("conversation:telegram:" <> chat, text), do: Pepe.Gateways.Telegram.deliver(chat, text)

  def deliver("conversation:" <> key, text) do
    case Pepe.Webhooks.deliver_to_session(key, text) do
      :ok -> :ok
      {:error, reason} -> Logger.warning("[cron] could not deliver to conversation #{key}: #{inspect(reason)}")
    end
  end

  def deliver(_log_or_unknown, text) do
    Logger.info("[cron] #{text}")
    :ok
  end

  # Prefix delivered output with the task name so a chat receiving several crons
  # can tell them apart. Not for a conversation: that is someone else's chat.
  defp format(%Cron{deliver: "conversation:" <> _}, output), do: output

  defp format(%Cron{name: name}, output) when is_binary(name) and name != "",
    do: "🕒 #{name}\n\n#{output}"

  defp format(_cron, output), do: output

  # `woke?` marks a script run that went on to call the agent, so the history can tell "the
  # script ran and delivered" from "the script found something and the model was paid for".
  defp record(%Cron{} = cron, source, ok?, output, woke? \\ false) do
    Config.put_cron(%{cron | last_run: System.system_time(:second), last_result: clip(output)})
    Pepe.Cron.Log.append(cron.id, source, ok?, output, woke?)
  end

  # Keep last_result small in the config file.
  defp clip(text) when is_binary(text) do
    if String.length(text) > 2000, do: String.slice(text, 0, 2000) <> "...", else: text
  end

  defp clip(text), do: to_string(text)
end
